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
                ctx.fail(input, error.localizedDescription, error: error)
                if firstError == nil { firstError = error }
            }
        }
        if written.isEmpty, let firstError, !ctx.issues.contains(where: \.skipped) { throw firstError }
        ctx.progress(1)
        return written
    }

    /// Same as `each`, with up to `width` inputs at a time (a batch of the CLI; the window passes one file per run).
    /// Results come back in the order of the inputs.
    static func eachConcurrently(_ inputs: [URL], _ ctx: ToolContext, width: Int,
                                 _ body: @escaping @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> [URL])
        async throws -> [URL] {
        guard inputs.count > 1, width > 1 else { return try await each(inputs, ctx, body) }
        let shares = ProgressShares(count: inputs.count)
        var results = [[URL]](repeating: [], count: inputs.count)
        var firstError: Error?
        try await withThrowingTaskGroup(of: (Int, Result<[URL], Error>).self) { group in
            var next = 0, running = 0
            while next < inputs.count || running > 0 {
                while running < width, next < inputs.count, !ctx.isCancelled {
                    let n = next, input = inputs[n]
                    group.addTask {
                        do { return (n, .success(try await body(input) { p in ctx.progress(shares.set(n, p)) })) }
                        catch { return (n, .failure(error)) }
                    }
                    next += 1; running += 1
                }
                guard let (n, result) = try await group.next() else { break }
                running -= 1
                switch result {
                case .success(let urls): results[n] = urls
                case .failure(let skip as ToolSkip): ctx.skip(inputs[n], skip.reason)
                case .failure(let error):
                    if error is CancellationError || ctx.isCancelled { group.cancelAll(); throw CancellationError() }
                    ctx.fail(inputs[n], error.localizedDescription, error: error)
                    if firstError == nil { firstError = error }
                }
            }
        }
        try ctx.checkCancelled()
        let written = results.flatMap { $0 }
        if written.isEmpty, let firstError, !ctx.issues.contains(where: \.skipped) { throw firstError }
        ctx.progress(1)
        return written
    }
}

/// Progress of inputs that run side by side: each one's share, summed.
private final class ProgressShares: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double]
    init(count: Int) { values = Array(repeating: 0, count: count) }

    /// Records the progress of input `n` and returns the overall progress.
    func set(_ n: Int, _ p: Double) -> Double {
        lock.withLock {
            values[n] = min(1, max(0, p))
            return values.reduce(0, +) / Double(values.count)
        }
    }
}

extension ToolID {
    /// Tools that hold one file at a time: a new one replaces it (Icônes d'app).
    var takesOneFile: Bool { self == .appIcons }

    /// "12 PDF créés", "12 images créées"… for the summary of a run that made several files.
    /// Nil: the caller names the results by their kind ("3 PDF créés", "3 SRT créés").
    func createdSummary(_ n: Int) -> String? {
        switch self {
        case .crop: "\(n) fichiers rognés"
        case .removeBackground: "\(n) images détourées"
        case .vectorize: "\(n) SVG créés"
        case .appIcons: "\(n) jeux d'icônes créés"
        default: nil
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
