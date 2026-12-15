import Foundation
import AppKit

// Recipes made of tool steps (Shared/RecipeSteps.swift): « Story 9:16 » = rogner en 9:16, compresser pour le web, Drop.
//
// Each step works in a work folder: its outputs are the inputs of the next step, and the work folder is deleted at the
// end. Only the last step's files are kept, next to the original (or in the recipe's folder), under a free name: a
// chain never touches an original and never overwrites a file. The steps write nothing in the history (`HistoryMute`);
// the chain records one entry per result set, whose undo puts the final files in the Trash.
//
// The app (`JobCenter.executeChain`), `forma run`, `forma request … --here` and Shortcuts all go through `plan` and
// `RecipeChainRun`.

/// A step resolved against the preferences.
struct ChainStep: Sendable {
    var tool: ToolID
    var title: String
    /// Convertir, Compresser, Agrandir: the mode, its settings and its format (nil = each file's default target).
    var mode: ProcessMode?
    var snapshot: ProcessingSnapshot?
    var target: FormatDescriptor?
    /// Other tools: JSON of the options (the step's over the tool's saved ones; the runner adds its defaults).
    var options: Data?

    /// Whether this step takes a file (made by the previous step, or an original for the first one).
    func takes(_ url: URL) -> Bool {
        guard tool.takes(url) else { return false }
        let kind = FileDetection.classify(url).mediaKind
        switch mode {
        case .upscale?: return kind == .image
        case .convert?: return target.map { f in kind.map { FormatCatalog.canConvert($0, to: f) } ?? false } ?? true
        default: return true
        }
    }
}

/// A recipe chain resolved against a request and the preferences: steps, files, destination, Drop.
struct RecipeChainPlan: Sendable {
    var recipeName: String
    var steps: [ChainStep]
    /// Originals that end up as one result set: one file each, or all of them when a step assembles.
    var items: [[URL]]
    var ignored: Int
    var origin: HistoryOrigin
    var title: String
    /// "Rogner → Compresser · Optimisé web → Drop"
    var summary: String
    /// Folder for the results; nil = next to each set's first original.
    var outputFolder: URL?
    var reveal: Bool
    var copyToClipboard: Bool
    var drop: DropOptions?

    var inputs: [URL] { items.flatMap { $0 } }
}

enum RecipeChains {
    /// The chain recipe a request applies, or nil (not a recipe request, or a classic recipe).
    static func recipe(for r: ExternalRequest, prefs: Preferences) -> Recipe? {
        guard r.action == .recipe, let id = r.recipe, let found = prefs.recipes.first(where: { $0.id == id }), found.isChain else { return nil }
        return found
    }

    /// Expands folders (disk I/O: call off the main thread for big folders). `trusted` is false for public `forma://`
    /// links: no Drop, no chosen folder.
    static func plan(_ r: ExternalRequest, recipe: Recipe, prefs: Preferences, trusted: Bool = true) throws -> RecipeChainPlan {
        let given = recipe.steps ?? []
        if let problem = RecipeChainRules.problem(given) { throw ToolError(problem) }
        let steps = try given.map { try resolve($0, prefs: prefs) }

        // Files: what the first step takes; the others are ignored, like the kinds a classic recipe has no format for.
        var inputs: [URL] = []
        var ignored = 0
        var seen = Set<String>()
        for f in Pipeline.expand(r.paths.map { URL(fileURLWithPath: $0) }, recursive: r.recursive ?? true)
        where seen.insert(f.standardizedFileURL.path).inserted {
            let kindOK = r.kinds.map { ks in FileDetection.classify(f).mediaKind.map(ks.contains) ?? false } ?? true
            if kindOK, steps[0].takes(f) { inputs.append(f) } else { ignored += 1 }
        }
        if ToolJobs.unorderedSources.contains(r.source) { inputs = FinderOrder.sorted(inputs) }
        let items: [[URL]] = inputs.isEmpty ? [] : RecipeChainRules.assembles(given) ? [inputs] : inputs.map { [$0] }

        // Destination: the request's, the recipe's, then the Finder settings for anything started outside the window.
        let external: Set<RequestSource> = [.finder, .share, .service, .url, .cli]
        let destination = r.destination ?? (recipe.destination != .standard ? recipe.destination : nil)
            ?? (external.contains(r.source) ? prefs.finder.destination : .standard)
        var folder: URL?
        if trusted, case .folder(let p) = destination {
            folder = URL(fileURLWithPath: (p as NSString).expandingTildeInPath, isDirectory: true)
        }
        // Copies staged by the Share extension are deleted after the job: never write next to them.
        if let staged = r.stagedDirectory.map({ URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path + "/" }),
           inputs.contains(where: { $0.standardizedFileURL.path.hasPrefix(staged) }) {
            folder = folder ?? prefs.finder.sharesFolderURL
        }

        // Drop: the request's, else the recipe's (its last step). Public links never reach Drop.
        let drop = trusted ? (r.drop ?? recipe.drop) : nil
        if drop != nil, !DropServer.isConfigured(prefs.drop) { throw RequestPlanner.PlanError.dropUnavailable }
        let linkReplacesFiles = drop.map { $0.copyLink ?? prefs.drop.copyLink } ?? false

        return RecipeChainPlan(
            recipeName: recipe.name, steps: steps, items: items, ignored: ignored, origin: RequestPlanner.origin(of: r.source),
            title: "Recette « \(recipe.name) »" + (drop == nil ? "" : " → Drop"),
            summary: RecipeChainRules.summary(given, drop: drop != nil), outputFolder: folder,
            reveal: r.reveal ?? (external.contains(r.source) ? prefs.finder.revealWhenDone : prefs.processing.output.revealWhenDone),
            copyToClipboard: destination == .clipboard && !linkReplacesFiles, drop: drop)
    }

    static func resolve(_ step: RecipeStep, prefs: Preferences) throws -> ChainStep {
        guard let tool = step.tool else { throw ToolError("Étape inconnue de cette version de Forma.") }
        if let mode = tool.processMode {
            var snap = prefs.processing
            RequestPlanner.apply(step.overrides, to: &snap, mode: mode)
            // A step writes into the work folder: it never replaces nor trashes an original, never skips a file.
            snap.output.replaceOriginals = false
            snap.output.deleteOriginals = false
            snap.output.conflict = .rename
            var target: FormatDescriptor?
            if let t = step.target {
                guard let f = FormatCatalog.format(t) ?? FormatCatalog.resolve(t) else { throw RequestPlanner.PlanError.unknownFormat(t) }
                target = f
            }
            return ChainStep(tool: tool, title: step.title, mode: mode, snapshot: snap, target: target)
        }
        let options = ToolJobs.savedOptions(tool, prefs: prefs).merging(step.options) { _, mine in mine }
        return ChainStep(tool: tool, title: step.title, options: options.isEmpty ? nil : options.jsonData)
    }

    /// Runs a plan in this task and returns every final file, after sending them to Drop if the plan asks (Shortcuts).
    /// Throws the first failure when nothing was made.
    static func runCollecting(_ plan: RecipeChainPlan, prefs: Preferences, batch: UUID = UUID()) async throws -> [URL] {
        let run = RecipeChainRun(plan: plan, batch: batch)
        let box = ChainResults()
        await run.run { event in
            guard case .finished(_, let result, let entry) = event else { return }
            box.add(result)
            if case .success(let out) = result, let d = plan.drop {
                for o in out {
                    _ = try? await DropUploader.upload(o, options: d, prefs: prefs.drop, origin: plan.origin, batch: batch, entry: entry)
                }
            }
        }
        if let error = box.firstError, box.outputs.isEmpty { throw error }
        try Task.checkCancellation()
        return box.outputs
    }

    private final class ChainResults: @unchecked Sendable {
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

/// One run of a chain plan: the result sets one after the other, each through every step. Stopping keeps the sets
/// already finished; the work folder is always deleted.
final class RecipeChainRun: @unchecked Sendable {
    enum Event: Sendable {
        case started(Int)
        /// The final files of a set (empty when every step left the files unchanged) and its history entry.
        case finished(Int, Result<[URL], Error>, entry: UUID?)
    }

    let plan: RecipeChainPlan
    let batch: UUID
    private let progress: @Sendable (Int, Double) -> Void
    private let lock = NSLock()
    private var stopped = false
    private var current: ToolContext?
    private var reserved = Set<String>()

    /// `progress` gets the set and its fraction (all its steps).
    init(plan: RecipeChainPlan, batch: UUID, progress: @escaping @Sendable (Int, Double) -> Void = { _, _ in }) {
        self.plan = plan
        self.batch = batch
        self.progress = progress
    }

    func stop() {
        let ctx: ToolContext? = lock.withLock { stopped = true; return current }
        ctx?.stop()
    }

    private var isStopped: Bool { lock.withLock { stopped } || Task.isCancelled }

    private func check() throws { if isStopped { throw CancellationError() } }

    func run(_ event: @escaping @Sendable (Event) async -> Void) async {
        guard !plan.items.isEmpty, !plan.steps.isEmpty else { return }
        // The steps' own history entries are not written: the chain records the final files itself.
        let stepBatch = UUID()
        HistoryMute.insert(stepBatch)
        defer { HistoryMute.remove(stepBatch) }
        let fm = FileManager.default
        let work = (try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: plan.inputs[0], create: true))
            ?? fm.temporaryDirectory.appendingPathComponent("Forma-recette-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        await withTaskCancellationHandler {
            for (i, item) in plan.items.enumerated() {
                if isStopped { break }
                await event(.started(i))
                do {
                    let dir = work.appendingPathComponent("\(i + 1)", isDirectory: true)
                    let (outputs, entry) = try await runItem(i, item, work: dir, stepBatch: stepBatch)
                    await event(.finished(i, .success(outputs), entry: entry))
                } catch {
                    if isStopped || error is CancellationError { break }
                    await event(.finished(i, .failure(error), entry: nil))
                }
            }
        } onCancel: { self.stop() }
    }

    /// One set through every step, then its final files placed and recorded.
    private func runItem(_ index: Int, _ originals: [URL], work: URL, stepBatch: UUID) async throws -> ([URL], UUID?) {
        let started = Date()
        let fm = FileManager.default
        let count = Double(plan.steps.count)
        var files = originals
        for (s, step) in plan.steps.enumerated() {
            try check()
            let dir = work.appendingPathComponent("etape-\(s + 1)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let report: @Sendable (Double) -> Void = { [progress] p in progress(index, (Double(s) + min(1, max(0, p))) / count) }
            if let refused = files.first(where: { !step.takes($0) }) {
                throw ToolError("Étape \(s + 1) : « \(step.title) » ne prend pas « \(refused.lastPathComponent) ».")
            }
            var next: [URL] = []
            if step.mode == nil, step.tool.shape == .assemble {
                next = try await runRunner(step, files, dir: dir, stepBatch: stepBatch, progress: report)
            } else {
                let n = Double(files.count)
                for (k, file) in files.enumerated() {
                    try check()
                    let sub: @Sendable (Double) -> Void = { p in report((Double(k) + p) / n) }
                    if let mode = step.mode, let snapshot = step.snapshot {
                        let res = try await Pipeline.run(input: file, mode: mode, snapshot: snapshot, index: k + 1, targetOverride: step.target,
                                                         outputFolder: dir, origin: plan.origin, batch: stepBatch, progress: sub)
                        // Already optimal: the file goes on unchanged.
                        next += res.outputs.isEmpty ? [file] : res.outputs
                    } else {
                        next += try await runRunner(step, [file], dir: dir, stepBatch: stepBatch, progress: sub)
                    }
                }
            }
            guard !next.isEmpty else { throw ToolError("Étape \(s + 1) : « \(step.title) » n'a rien produit.") }
            files = next
            report(1)
        }
        // The results are the files written by the steps; an original that went through unchanged is not one.
        let made = files.filter { $0.standardizedFileURL.path.hasPrefix(work.standardizedFileURL.path + "/") }
        guard !made.isEmpty else { return ([], nil) }
        try check()
        let placed = try place(made, originals: originals)
        return (placed, record(originals: originals, outputs: placed, started: started))
    }

    private func runRunner(_ step: ChainStep, _ inputs: [URL], dir: URL, stepBatch: UUID,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        guard let runner = ToolRunners.runner(for: step.tool) else { throw ToolJobs.PlanError.unavailable(step.tool) }
        let ctx = ToolContext(tool: step.tool, origin: plan.origin, batch: stepBatch, outputOverride: dir, progress: progress)
        lock.withLock { current = ctx }
        defer { lock.withLock { current = nil } }
        if isStopped { ctx.stop() }
        return try await ctx.cancellable { try await runner.run(inputs, options: step.options, context: ctx) }
    }

    /// Moves the final files out of the work folder: next to the first original, or into the plan's folder, under a
    /// free name (`nom 2.jpg` when `nom.jpg` exists). Nothing is ever overwritten.
    private func place(_ made: [URL], originals: [URL]) throws -> [URL] {
        let fm = FileManager.default
        let folder = plan.outputFolder ?? originals[0].deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var placed: [URL] = []
        for file in made {
            let name: String = lock.withLock {
                let n = ToolNaming.unique(file.deletingPathExtension().lastPathComponent, ext: file.pathExtension, reserved: reserved) {
                    fm.fileExists(atPath: folder.appendingPathComponent($0).path)
                }
                reserved.insert(n.lowercased())
                return n
            }
            let dest = folder.appendingPathComponent(name)
            try fm.moveItem(at: file, to: dest)
            placed.append(dest)
        }
        return placed
    }

    /// One history entry for a set: its originals, its final files (undo puts them in the Trash), the last step's tool.
    private func record(originals: [URL], outputs: [URL], started: Date) -> UUID? {
        guard let last = plan.steps.last, let first = originals.first else { return nil }
        let entry = HistoryEntry(
            id: UUID(), date: Date(), tool: last.tool, origin: plan.origin, batch: batch, input: first,
            inputs: originals.count > 1 ? originals : [],
            inputSize: originals.reduce(Int64(0)) { $0 + $1.fileSize },
            outputs: outputs.map { HistoryOutput(path: $0.path, size: $0.fileSize) },
            formatName: FileDetection.sameFormat(for: outputs[0])?.name ?? outputs[0].pathExtension.uppercased(),
            trashed: [], note: "Recette « \(plan.recipeName) » · \(plan.summary)", duration: Date().timeIntervalSince(started))
        HistoryStore.shared.record(entry)
        return HistoryStore.shared.enabled ? entry.id : nil
    }
}

/// Batches whose history entries are not written: the steps of a recipe chain, whose files are deleted (the chain
/// records the final files itself). Checked by `HistoryStore.record`; thread-safe.
enum HistoryMute {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var batches = Set<UUID>()

    static func insert(_ batch: UUID) { lock.withLock { _ = batches.insert(batch) } }
    static func remove(_ batch: UUID) { lock.withLock { _ = batches.remove(batch) } }
    static func contains(_ batch: UUID?) -> Bool {
        guard let batch else { return false }
        return lock.withLock { batches.contains(batch) }
    }
}

// MARK: - Background jobs

extension JobCenter {
    /// Recipe requests whose recipe chains tool steps: planned off the main thread, then set by set with the HUD's
    /// progress; each final file goes to Drop as soon as it is placed when the recipe ends with Drop.
    func executeChain(_ job: BackgroundJob, recipe: Recipe, prefs: Preferences, trusted: Bool) async {
        let request = job.request
        let planned = await Task.detached(priority: .userInitiated) {
            Result { try RecipeChains.plan(request, recipe: recipe, prefs: prefs, trusted: trusted) }
        }.value
        let plan: RecipeChainPlan
        switch planned {
        case .success(let p): plan = p
        case .failure(let e):
            job.title = "Recette « \(recipe.name) »"
            job.failures.append(JobFailure(url: URL(fileURLWithPath: request.paths.first ?? "/"), message: e.localizedDescription))
            return
        }
        job.title = plan.title
        job.ignored = plan.ignored
        job.total = plan.items.count
        job.dropOptions = plan.drop
        job.state = .running
        guard !plan.items.isEmpty else {
            job.failures.append(JobFailure(url: URL(fileURLWithPath: request.paths.first ?? "/"),
                                           message: "Aucun fichier que la recette « \(recipe.name) » accepte dans la sélection"))
            return
        }
        guard !Task.isCancelled else { return }
        let keys = plan.items.map { $0.first ?? URL(fileURLWithPath: "/") }
        let run = RecipeChainRun(plan: plan, batch: job.batch) { item, p in
            Task { @MainActor in if job.running[keys[item]] != nil { job.running[keys[item]] = max(0.02, p) } }
        }
        await withTaskCancellationHandler {
            await run.run { event in
                await MainActor.run {
                    switch event {
                    case .started(let i): job.running[keys[i]] = 0.02
                    case .finished(let i, let result, let entry):
                        job.running[keys[i]] = nil
                        switch result {
                        case .success(let out):
                            if out.isEmpty { job.unchanged += 1; return }
                            job.completed += 1
                            job.outputs += out
                            if let entry { job.historyIDs.append(entry) }
                            job.bytesOut += out.reduce(Int64(0)) { $0 + $1.fileSize }
                            if job.sendsToDrop { for o in out { self.startUpload(o, job: job, entry: entry) } }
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
