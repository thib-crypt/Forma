import Foundation

// What the image tools share: the loop over their inputs (one result and one history entry per input), and their
// hooks in the shared `ToolStore` (blocker, options, summary).

enum PerInputRun {
    /// Runs `body` on every input in turn, with its share of the progress (0…1 inside `body`).
    ///
    /// - A `ToolSkip` leaves the input without a result and goes on (the context remembers why).
    /// - Another error stops a single-input run (the window's case: one row at a time). In a batch (CLI), the input is
    ///   marked failed and the others go on; the run fails only if nothing at all was written.
    /// - A stop ends the run; what is written stays.
    static func each(_ inputs: [URL], _ ctx: ToolContext,
                     _ body: (URL, @escaping @Sendable (Double) -> Void) async throws -> [URL]) async throws -> [URL] {
        guard !inputs.isEmpty else { throw ToolError("Aucun fichier.") }
        var written: [URL] = []
        var firstError: Error?
        let share = 1 / Double(inputs.count)
        for (n, input) in inputs.enumerated() {
            try ctx.checkCancelled()
            do {
                written += try await body(input) { p in ctx.progress((Double(n) + min(1, max(0, p))) * share) }
            } catch let skip as ToolSkip {
                ctx.skip(input, skip.reason)
            } catch {
                if error is CancellationError || ctx.isCancelled { throw CancellationError() }
                if inputs.count == 1 { throw error }
                ctx.fail(input, error.localizedDescription)
                if firstError == nil { firstError = error }
            }
        }
        if written.isEmpty, let firstError, !ctx.issues.contains(where: \.skipped) { throw firstError }
        ctx.progress(1)
        return written
    }
}

extension ToolID {
    /// Tools that hold one file at a time: a new one replaces it (Icônes d'app).
    var takesOneFile: Bool { self == .appIcons }

    /// "12 PDF créés", "12 images créées"… for the summary of a run that made several files.
    func createdSummary(_ n: Int) -> String {
        switch self {
        case .crop: "\(n) fichiers rognés"
        case .removeBackground: "\(n) images détourées"
        case .vectorize: "\(n) SVG créés"
        case .appIcons: "\(n) jeux d'icônes créés"
        default: "\(n) PDF créés"
        }
    }
}

@MainActor
extension ToolStore {
    private var toolPrefs: ToolPreferences { PreferencesStore.shared.prefs.tools }

    /// Why an image tool cannot run now (after the shared checks), or nil.
    var imageToolBlocker: String? {
        switch tool {
        case .crop:
            if let p = toolPrefs.crop.problem { return p }
            if !items.contains(where: { $0.status == .pending || $0.status == .cancelled }) { return "Tout est déjà rogné" }
        case .removeBackground:
            if !items.contains(where: { $0.status == .pending || $0.status == .cancelled }) { return "Tout est déjà détouré" }
        case .vectorize:
            if !Vectorizer.isAvailable { return Vectorizer.unavailableMessage }
            if !items.contains(where: { $0.status == .pending || $0.status == .cancelled }) { return "Tout est déjà vectorisé" }
        case .appIcons:
            if !toolPrefs.appIcons.hasTarget { return "Choisissez au moins un format d'icône" }
            if items.first?.pixelSize == nil { return "Lecture de l'image…" }
        default: break
        }
        return nil
    }

    /// Options of the next run of an image tool (JSON for its runner).
    func imageToolOptions() -> Data? {
        let enc = JSONEncoder()
        switch tool {
        case .crop: return try? enc.encode(toolPrefs.crop)
        case .removeBackground: return try? enc.encode(toolPrefs.removeBackground)
        case .appIcons: return try? enc.encode(toolPrefs.appIcons)
        case .vectorize:
            var o = toolPrefs.vectorize
            o.styles = Dictionary(items.compactMap { item in
                item.choice.flatMap(VectorizeStyle.init(rawValue:)).map { (item.url.path, $0) }
            }, uniquingKeysWith: { a, _ in a })
            return try? enc.encode(o)
        default: return nil
        }
    }
}
