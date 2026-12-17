import Foundation
import AppKit

// `RequestAction.tool`: a sidebar tool run outside its window. The Finder, the Share extension, the Services,
// `forma://tool/…`, `forma request`, the Shortcuts and the watched folders all go through `ToolJobs.plan` (which files,
// in which order, with which options) and `ToolJobRun` (the tool's runner, its history entries, its stop).
// `JobCenter` adds the queue and the progress panel.

/// A tool request resolved against the preferences.
struct ToolJobPlan: Sendable {
    var tool: ToolID
    /// What one call of the runner gets: one file each for the per-file tools, the whole list for the tools that
    /// assemble (in order).
    var units: [[URL]]
    /// JSON of the tool's options: the request's, over the tool's saved options (its window's popover).
    var options: Data?
    var origin: HistoryOrigin
    var title: String
    var ignored: Int
    /// Folder for the results; nil = next to the (first) input, the rule of every tool.
    var outputFolder: URL?
    var reveal: Bool
    var copyToClipboard: Bool
    /// Send every result to Drop once written, then copy the link(s) (nil = don't).
    var drop: DropOptions?

    var inputs: [URL] { units.flatMap { $0 } }
}

enum ToolJobs {
    enum PlanError: LocalizedError {
        case missingTool
        case unavailable(ToolID)
        case pipelineTool(ToolID)
        case untrustedLinks(ToolID)
        var errorDescription: String? {
            switch self {
            case .untrustedLinks(let t): "Un lien forma:// ne peut pas lancer « \(t.label) » : ajoutez les liens dans Forma."
            case .missingTool: "Cette version de Forma ne connaît pas l'outil demandé."
            case .unavailable(let t): "« \(t.label) » n'est pas encore disponible dans cette version de Forma."
            case .pipelineTool(let t): "« \(t.label) » se lance comme un traitement ordinaire."
            }
        }
    }

    /// Sources without a visible list to order: their files run in Finder name order.
    static let unorderedSources: Set<RequestSource> = [.finder, .share, .service, .menuBar]

    /// Option keys that only make sense for one run of the window (a typed file name, a password): never taken from
    /// the saved options of a background job.
    static let perRunKeys: Set<String> = ["outputName", "password", "intoOutputFolder"]

    /// Expands folders (disk I/O: call off the main thread for big folders).
    static func plan(_ r: ExternalRequest, prefs: Preferences, trusted: Bool = true) throws -> ToolJobPlan {
        guard let tool = r.tool else { throw PlanError.missingTool }
        guard tool.processMode == nil else { throw PlanError.pipelineTool(tool) }
        guard tool.engine == .runner else { throw PlanError.unavailable(tool) }
        // Any web page can open a forma:// link: it never starts a download by itself.
        if !trusted, tool.shape == .links { throw PlanError.untrustedLinks(tool) }

        // Files: given ones keep their order, a folder's files come in Finder name order.
        var inputs: [URL] = []
        var ignored = 0
        if tool.shape == .links {
            inputs = r.paths.compactMap { URL(string: $0) }.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
            ignored = r.paths.count - inputs.count
        } else {
            var seen = Set<String>()
            for url in r.paths.map({ URL(fileURLWithPath: $0) }) {
                let files = url.isDirectory ? FinderOrder.sorted(Pipeline.expand([url], recursive: r.recursive ?? true)) : [url]
                for f in files where seen.insert(f.standardizedFileURL.path).inserted {
                    if tool.takes(f), r.kinds.map({ k in FileDetection.classify(f).mediaKind.map(k.contains) ?? false }) ?? true {
                        inputs.append(f)
                    } else {
                        ignored += 1
                    }
                }
            }
            if unorderedSources.contains(r.source) { inputs = FinderOrder.sorted(inputs) }
        }

        // Options: the request's over the saved ones (the runner then fills the rest with its defaults).
        let given = trusted ? (r.toolOptions ?? [:]) : ToolRequestTrust.untrustedOptions(r.toolOptions ?? [:])
        let options = savedOptions(tool, prefs: prefs).merging(given) { _, given in given }

        // Destination
        let external: Set<RequestSource> = [.finder, .share, .service, .url, .cli]
        let destination = r.destination ?? (external.contains(r.source) ? prefs.finder.destination : .standard)
        var folder: URL?
        if trusted, case .folder(let p) = destination {
            folder = URL(fileURLWithPath: (p as NSString).expandingTildeInPath, isDirectory: true)
        }
        // Copies staged by the Share extension are deleted after the job: never write next to them.
        if let staged = r.stagedDirectory.map({ URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path + "/" }),
           inputs.contains(where: { $0.standardizedFileURL.path.hasPrefix(staged) }) {
            folder = folder ?? prefs.finder.sharesFolderURL
        }

        // Drop after the tool, like after a conversion. Public `forma://` links never reach Drop.
        let drop = trusted ? r.drop : nil
        if drop != nil, !DropServer.isConfigured(prefs.drop) { throw RequestPlanner.PlanError.dropUnavailable }
        let linkReplacesFiles = drop.map { $0.copyLink ?? prefs.drop.copyLink } ?? false

        return makePlan(tool: tool, inputs: inputs, options: options, origin: RequestPlanner.origin(of: r.source),
                        outputFolder: folder, ignored: ignored,
                        reveal: r.reveal ?? (external.contains(r.source) ? prefs.finder.revealWhenDone : prefs.processing.output.revealWhenDone),
                        copyToClipboard: destination == .clipboard && !linkReplacesFiles, drop: drop)
    }

    /// A plan from files already chosen (watched folders, the window).
    static func makePlan(tool: ToolID, inputs: [URL], options: [String: JSONValue], origin: HistoryOrigin, outputFolder: URL? = nil,
                         ignored: Int = 0, reveal: Bool = false, copyToClipboard: Bool = false, drop: DropOptions? = nil) -> ToolJobPlan {
        let units: [[URL]] = inputs.isEmpty ? [] : tool.shape == .assemble ? [inputs] : inputs.map { [$0] }
        return ToolJobPlan(tool: tool, units: units, options: options.isEmpty ? nil : options.jsonData, origin: origin,
                           title: drop == nil ? tool.label : tool.label + " → Drop", ignored: ignored, outputFolder: outputFolder,
                           reveal: reveal, copyToClipboard: copyToClipboard, drop: drop)
    }

    /// The tool's options as its window left them (`Preferences.tools.<tool id>`), without the per-run fields.
    /// Works for any tool whose options are stored under its id in `ToolPreferences`.
    static func savedOptions(_ tool: ToolID, prefs: Preferences) -> [String: JSONValue] {
        guard let data = try? JSONEncoder().encode(prefs.tools),
              let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mine = all[tool.rawValue] as? [String: Any] else { return [:] }
        return mine.filter { !perRunKeys.contains($0.key) }.mapValues(JSONValue.init(any:))
    }

    /// Runs a plan in this task and returns every file written. Throws the first failure when nothing was written
    /// (Shortcuts, `forma request --here`).
    static func runCollecting(_ plan: ToolJobPlan, batch: UUID = UUID()) async throws -> [URL] {
        let run = ToolJobRun(plan: plan, batch: batch)
        let box = ResultsBox()
        await withTaskCancellationHandler {
            await run.run { event in
                if case .finished(_, let result, _) = event { box.add(result) }
            }
        } onCancel: { run.stop() }
        if let error = box.firstError, box.outputs.isEmpty { throw error }
        try Task.checkCancellation()
        return box.outputs
    }

    private final class ResultsBox: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [URL] = []
        private var error: Error?
        func add(_ r: Result<[URL], Error>) {
            lock.withLock {
                switch r {
                case .success(let out): made += out
                case .failure(let e): if error == nil { error = e }
                }
            }
        }
        var outputs: [URL] { lock.withLock { made } }
        var firstError: Error? { lock.withLock { error } }
    }
}

/// One run of a plan: the runner unit after unit, in one batch (so the history groups it and undo takes it back whole).
/// A stop keeps what is done.
final class ToolJobRun: @unchecked Sendable {
    enum Event: Sendable {
        case started(Int)
        case finished(Int, Result<[URL], Error>, entries: [UUID])
    }

    let plan: ToolJobPlan
    let context: ToolContext
    private let current: UnitBox

    /// `namePrefix`/`nameSuffix` frame every result's name; `trashInputs` moves the inputs of each successful unit to
    /// the Trash (watched folders). `progress` gets the unit and its fraction.
    init(plan: ToolJobPlan, batch: UUID, namePrefix: String = "", nameSuffix: String = "", trashInputs: Bool = false,
         progress: @escaping @Sendable (Int, Double) -> Void = { _, _ in }) {
        self.plan = plan
        let unit = UnitBox()
        current = unit
        context = ToolContext(tool: plan.tool, origin: plan.origin, batch: batch, outputOverride: plan.outputFolder,
                              namePrefix: namePrefix, nameSuffix: nameSuffix, trashInputs: trashInputs) { p in
            progress(unit.value, p)
        }
    }

    func run(_ event: @escaping @Sendable (Event) async -> Void) async {
        guard let runner = ToolRunners.runner(for: plan.tool) else {
            for i in plan.units.indices { await event(.finished(i, .failure(ToolJobs.PlanError.unavailable(plan.tool)), entries: [])) }
            return
        }
        let ctx = context
        await ctx.cancellable {
            for (i, inputs) in plan.units.enumerated() {
                if ctx.isCancelled { break }
                current.value = i
                await event(.started(i))
                let before = ctx.entries.count
                do {
                    let out = try await runner.run(inputs, options: plan.options, context: ctx)
                    // A unit that made nothing because its file was skipped (no subject, nothing to trim…) says why,
                    // like Transcrire: the Finder's panel, the watched folders and Shortcuts show the reason.
                    if out.isEmpty, let issue = inputs.lazy.compactMap({ ctx.issue(for: $0) }).first {
                        let why: Error = issue.skipped ? ToolSkipped(issue.message) : ToolError(issue.message)
                        await event(.finished(i, .failure(why), entries: Array(ctx.entries.dropFirst(before))))
                        continue
                    }
                    await event(.finished(i, .success(out), entries: Array(ctx.entries.dropFirst(before))))
                } catch {
                    if ctx.isCancelled || error is CancellationError { break }
                    await event(.finished(i, .failure(error), entries: []))
                }
            }
        }
    }

    func stop() { context.stop() }

    private final class UnitBox: @unchecked Sendable {
        private let lock = NSLock()
        private var v = 0
        var value: Int {
            get { lock.withLock { v } }
            set { lock.withLock { v = newValue } }
        }
    }
}

// MARK: - Background jobs

extension JobCenter {
    /// `.tool` requests: planned off the main thread, then the runner unit by unit, with the HUD's progress.
    func executeTool(_ job: BackgroundJob, prefs: Preferences, trusted: Bool) async {
        let request = job.request
        let planned = await Task.detached(priority: .userInitiated) {
            Result { try ToolJobs.plan(request, prefs: prefs, trusted: trusted) }
        }.value
        let plan: ToolJobPlan
        switch planned {
        case .success(let p): plan = p
        case .failure(let e):
            job.failures.append(JobFailure(url: URL(fileURLWithPath: request.paths.first ?? "/"), message: e.localizedDescription))
            return
        }
        job.title = plan.title
        job.ignored = plan.ignored
        job.total = plan.units.count
        job.dropOptions = plan.drop
        job.state = .running
        guard !plan.units.isEmpty else {
            job.failures.append(JobFailure(url: URL(fileURLWithPath: request.paths.first ?? "/"),
                                           message: "Aucun fichier que « \(plan.tool.label) » accepte dans la sélection"))
            return
        }
        guard !Task.isCancelled else { return }
        let keys = plan.units.map { $0.first ?? URL(fileURLWithPath: "/") }
        let run = ToolJobRun(plan: plan, batch: job.batch) { unit, p in
            Task { @MainActor in if job.running[keys[unit]] != nil { job.running[keys[unit]] = max(0.02, p) } }
        }
        await withTaskCancellationHandler {
            await run.run { event in
                await MainActor.run {
                    switch event {
                    case .started(let i): job.running[keys[i]] = 0.02
                    case .finished(let i, let result, let entries):
                        job.running[keys[i]] = nil
                        switch result {
                        case .success(let out):
                            job.completed += 1
                            job.outputs += out
                            job.historyIDs += entries
                            job.bytesOut += out.reduce(Int64(0)) { $0 + $1.fileSize }
                            // Each result goes to Drop as soon as it is written; the next units keep running.
                            if job.sendsToDrop { for o in out { self.startUpload(o, job: job, entry: entries.first) } }
                        case .failure(let e):
                            job.failures.append(JobFailure(url: keys[i], message: e.localizedDescription))
                        }
                    }
                }
            }
        } onCancel: { run.stop() }
        await finishUploads(job)
        if Task.isCancelled { return }
        if plan.copyToClipboard, !job.outputs.isEmpty {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects(job.outputs as [NSURL])
        }
        if plan.reveal, !job.outputs.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(job.outputs) }
    }
}

extension BackgroundJob {
    /// Symbol of the progress panel: the tool's, or the mode's.
    var symbol: String { tool?.symbol ?? mode.symbol }

    /// Summary of a `.tool` job (nil for the others).
    var toolSummary: String? {
        guard let tool else { return nil }
        if state == .cancelled {
            return "Annulé · \(outputs.count) fichier\(outputs.count > 1 ? "s" : "") créé\(outputs.count > 1 ? "s" : "")"
        }
        if total == 0 { return failures.first?.message ?? "Aucun fichier pour « \(tool.label) »" }
        var s = outputs.count == 1 ? "« \(outputs[0].lastPathComponent) » créé"
            : outputs.isEmpty ? "Aucun fichier créé" : "\(outputs.count) fichiers créés"
        if bytesOut > 0 { s += " · \(bytesOut.formattedBytes)" }
        if sendsToDrop, !uploads.isEmpty { s += uploads.count == 1 ? " · lien Drop prêt" : " · \(uploads.count) liens Drop" }
        if !failures.isEmpty { s += " · \(failures.count) échec\(failures.count > 1 ? "s" : "")" }
        return s
    }
}
