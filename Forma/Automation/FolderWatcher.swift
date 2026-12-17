import Foundation
import AppKit
import CoreServices

// Watched folders: each new file in a watched folder is compressed, converted or upscaled (the pipeline), or handed to
// a tool (Images en PDF, Combiner des PDF… any tool with a runner). The pure rules (options, filters, batches, what was
// already handled) are in Shared/WatchRules.swift.

/// What a watched folder does.
enum WatchAction: Hashable, Sendable, Identifiable {
    case process(ProcessMode)
    case tool(ToolID)

    var id: String {
        switch self {
        case .process(let m): "mode." + m.rawValue
        case .tool(let t): "tool." + t.rawValue
        }
    }
    var label: String {
        switch self {
        case .process(let m): m.label
        case .tool(let t): t.label
        }
    }
    var symbol: String {
        switch self {
        case .process(let m): m.symbol
        case .tool(let t): t.symbol
        }
    }
    /// Kinds of files the action takes.
    var takes: Set<MediaKind> {
        switch self {
        case .process(.upscale): [.image]
        case .process: Set(MediaKind.allCases)
        case .tool(let t): t.accepts
        }
    }
    /// The tool, for the actions that are not pipeline modes.
    var tool: ToolID? { if case .tool(let t) = self { t } else { nil } }

    /// The choices of the folder editor: the three modes, then every tool a folder can run.
    static var choices: [WatchAction] {
        ProcessMode.allCases.map(WatchAction.process) + ToolID.allCases.filter(\.isWatchable).map(WatchAction.tool)
    }
}

extension WatchedFolder {
    /// The options, with the 1.x behaviour for folders saved before Forma 2.0.
    var settings: WatchedFolderOptions {
        get { options ?? WatchedFolderOptions() }
        set { options = newValue }
    }

    var action: WatchAction {
        get {
            if let t = settings.tool, t.isWatchable { return .tool(t) }
            return .process(mode)
        }
        set {
            switch newValue {
            case .process(let m): mode = m; settings.tool = nil
            case .tool(let t): settings.tool = t
            }
        }
    }

    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var name: String { url.lastPathComponent }

    /// Where results go; nil = next to each file.
    var outputFolder: URL? {
        switch settings.destination {
        case .sameFolder: return nil
        case .custom:
            if let p = settings.customFolder, !p.isEmpty { return URL(fileURLWithPath: (p as NSString).expandingTildeInPath, isDirectory: true) }
            fallthrough
        case .subfolder:
            let name = outputSubfolder.trimmingCharacters(in: .whitespaces)
            return url.appendingPathComponent(name.isEmpty ? "Forma" : name, isDirectory: true)
        }
    }

    /// A path inside the folder where this folder writes (never watched).
    func isOutput(_ path: String) -> Bool {
        if path.contains("/.forma-") { return true }
        guard let out = outputFolder?.standardizedFileURL.path else { return false }
        return path.hasPrefix(out + "/")
    }

    /// One line for the list.
    var summary: String {
        var parts = [action.label]
        switch action {
        case .process(.convert): parts.append("\(imageTarget)/\(videoTarget)/\(audioTarget)")
        case .process(.upscale): parts.append("×2")
        case .tool(let t) where t.shape == .assemble: parts.append("par lots de \(Int(settings.batchWindow)) s")
        case .tool(let t): parts += WatchToolOptions.summary(for: t, settings.toolOptions)
        default: break
        }
        switch settings.destination {
        case .subfolder: parts.append("→ \(outputSubfolder.isEmpty ? "Forma" : outputSubfolder)/")
        case .sameFolder: parts.append("→ même dossier")
        case .custom: parts.append("→ \(settings.customFolder.map { ($0 as NSString).lastPathComponent } ?? "?")")
        }
        if settings.deleteOriginals { parts.append("originaux à la Corbeille") }
        parts.append("\(processedCount) traité\(processedCount > 1 ? "s" : "")")
        return parts.joined(separator: " · ")
    }

    /// The pipeline settings of this folder: the app's settings with the folder's formats, presets, resizing,
    /// metadata, names and originals on top. Never replaces originals in place, never overwrites a file.
    func snapshot(base p: Preferences) -> ProcessingSnapshot {
        var snap = p.processing
        snap.imageTarget = imageTarget
        snap.videoTarget = videoTarget
        snap.audioTarget = audioTarget
        if let t = officeTarget { snap.officeTarget = t }
        snap.output.replaceOriginals = false
        snap.output.destination = .alongside
        // Results next to the files they come from must never replace one of them.
        if settings.destination == .sameFolder, snap.output.conflict == .overwrite { snap.output.conflict = .rename }
        let o = settings

        if let id = o.imagePreset {
            if let user = Self.userPreset(id, in: p.imagePresets) { snap.image = user }
            else if let preset = CompressionPreset(rawValue: id) { snap.image.preset = preset }
        }
        if let id = o.videoPreset {
            if let user = Self.userPreset(id, in: p.videoPresets) { snap.video = user }
            else if let preset = VideoPreset(rawValue: id) { snap.video.preset = preset }
        }
        if let id = o.audioPreset {
            if let user = Self.userPreset(id, in: p.audioPresets) { snap.audio = user }
            else if let preset = AudioPreset(rawValue: id) { snap.audio.preset = preset }
        }
        if o.removeMetadata { snap.image.metadata = .stripAll }
        if o.compressAfterConvert { snap.compressWhileConverting = true }

        if o.resize.mode != WatchResize.appSettings, let mode = ResizeMode(rawValue: o.resize.mode) {
            snap.image.resizeMode = mode
            snap.image.width = max(1, o.resize.width)
            snap.image.height = max(1, o.resize.height)
            snap.image.percent = min(max(1, o.resize.percent), 400)
            snap.image.upscale = false
        }
        if let k = o.resize.targetSizeKB, k > 0 { snap.image.targetFileSizeKB = k }

        let prefix = Self.clean(o.prefix), suffix = Self.clean(o.suffix)
        if !prefix.isEmpty || !suffix.isEmpty {
            let convert = snap.output.convertPattern.isEmpty ? "{original}" : snap.output.convertPattern
            let compress = snap.output.samePatternForCompress ? convert : snap.output.compressPattern
            let upscale = snap.output.upscalePattern.isEmpty ? "{original}@2x" : snap.output.upscalePattern
            snap.output.convertPattern = prefix + convert + suffix
            snap.output.compressPattern = prefix + compress + suffix
            snap.output.upscalePattern = prefix + upscale + suffix
            snap.output.samePatternForCompress = false
        }
        snap.output.deleteOriginals = o.deleteOriginals
        return snap
    }

    /// A prefix or suffix without folders in it.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }

    static func userPreset<T>(_ id: String, in list: [NamedPreset<T>]) -> T? {
        guard id.hasPrefix("user:"), let u = UUID(uuidString: String(id.dropFirst(5))) else { return nil }
        return list.first { $0.id == u }?.value
    }
}

/// One file (or batch) a watched folder handled, for the settings.
struct WatchResult: Identifiable, Sendable {
    let id = UUID()
    var folder: UUID
    var date = Date()
    var inputs: [String]
    var outputs: [URL]
    var message: String?
    var ok: Bool { message == nil }
}

@MainActor
@Observable
final class FolderWatcher {
    static let shared = FolderWatcher()
    /// Posted (Darwin notification) by `forma watch add|remove`: the app rereads its watched folders.
    nonisolated static let changedNotification = "com.thibault.forma.watched-folders-changed"

    /// Last results, newest first.
    private(set) var recent: [WatchResult] = []
    private(set) var activeCount = 0

    @ObservationIgnored private var stream: FSEventStreamRef?
    @ObservationIgnored private var pending: [String: Date] = [:]
    @ObservationIgnored private var inFlight = Set<String>()
    @ObservationIgnored private var debounce: Timer?
    @ObservationIgnored private let limiter = AsyncLimiter(2)
    @ObservationIgnored private var batches: [UUID: [(url: URL, date: Date)]] = [:]
    @ObservationIgnored private var batchTimers: [UUID: Timer] = [:]
    @ObservationIgnored private var ledger = WatchLedgerFile.load()
    @ObservationIgnored private var observing = false
    /// Runs in progress per folder. When results go into the watched folder itself, a new file waits for them, so a
    /// result is in the ledger before it is looked at (and never taken for a new file).
    @ObservationIgnored private var running: [UUID: Int] = [:]

    private var folders: [WatchedFolder] { PreferencesStore.shared.prefs.watchedFolders }

    func reload() {
        observeExternalChanges()
        stop()
        ledger.prune(keeping: Set(folders.map(\.id)))
        WatchLedgerFile.save(ledger)
        let active = folders.filter { $0.enabled && FileManager.default.fileExists(atPath: $0.path) }
        guard !active.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let me = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let arr = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as! [String]
            let fl = Array(UnsafeBufferPointer(start: flags, count: count))
            MainActor.assumeIsolated { me.handle(zip(arr, fl).map { ($0, $1) }) }
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(nil, cb, &ctx, active.map(\.path) as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
        // « Traiter les fichiers déjà présents »: once, when the folder is added (a folder that already ran, from
        // Forma 1.x, was scanned then).
        for f in active where f.processExisting && f.lastRun == nil && !ledger.scanned.contains(f.id.uuidString) { scanExisting(f) }
    }

    func stop() {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
        stream = nil
    }

    /// Queues the files already in the folder that were not handled yet.
    func processExistingNow(_ folder: WatchedFolder) { scanExisting(folder) }

    /// « Tout retraiter »: forgets what the folder already handled, then queues every file in it.
    func reprocessAll(_ folder: WatchedFolder) {
        ledger.forget(folder.id)
        WatchLedgerFile.save(ledger)
        scanExisting(folder)
    }

    /// Files this folder handled so far (for the settings).
    func handledCount(_ folder: WatchedFolder) -> Int { ledger.count(folder.id) }

    var isBusy: Bool { activeCount > 0 || !inFlight.isEmpty || !pending.isEmpty }

    // MARK: Events

    private func scanExisting(_ folder: WatchedFolder) {
        ledger.scanned.insert(folder.id.uuidString)
        WatchLedgerFile.save(ledger)
        let now = Date()
        for u in Pipeline.expand([folder.url], recursive: folder.includeSubfolders) where !folder.isOutput(u.path) {
            pending[u.path] = pending[u.path] ?? now
        }
        schedule()
    }

    private func handle(_ events: [(String, FSEventStreamEventFlags)]) {
        for (path, flag) in events {
            let isFile = flag & UInt32(kFSEventStreamEventFlagItemIsFile) != 0
            let changed = flag & UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified) != 0
            guard isFile, changed, FileManager.default.fileExists(atPath: path), folder(for: path) != nil else { continue }
            if (path as NSString).lastPathComponent.hasPrefix(".") || inFlight.contains(path) { continue }
            pending[path] = pending[path] ?? Date()
        }
        schedule()
    }

    private func schedule() {
        debounce?.invalidate()
        debounce = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { _ in
            MainActor.assumeIsolated { FolderWatcher.shared.flush() }
        }
    }

    /// The enabled watched folder that covers this path (not its output folder, not its subfolders unless asked).
    private func folder(for path: String) -> WatchedFolder? {
        folders.first { f in
            guard f.enabled, path.hasPrefix(f.path + "/"), !f.isOutput(path) else { return false }
            return f.includeSubfolders || !path.dropFirst(f.path.count + 1).contains("/")
        }
    }

    private func flush() {
        let ready = pending.sorted { $0.value < $1.value }
        pending.removeAll()
        for (path, arrived) in ready where !inFlight.contains(path) {
            guard let f = folder(for: path) else { continue }
            inFlight.insert(path)
            Task { await self.admit(URL(fileURLWithPath: path), folder: f, arrived: arrived) }
        }
    }

    // MARK: Processing

    private struct FileStamp { var size: Int64; var modified: Date }

    private static func stamp(_ url: URL) -> FileStamp? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return FileStamp(size: (a[.size] as? NSNumber)?.int64Value ?? 0, modified: a[.modificationDate] as? Date ?? Date())
    }

    /// Waits until the file is whole, then checks it against the ledger and the filters, then runs it or adds it to
    /// its folder's batch.
    private func admit(_ url: URL, folder f: WatchedFolder, arrived: Date) async {
        var last: Int64 = -1
        for _ in 0..<30 {
            let s = url.fileSize
            if s == last && s > 0 { break }
            last = s
            try? await Task.sleep(for: .seconds(1))
        }
        while f.settings.destination == .sameFolder, running[f.id, default: 0] > 0 { try? await Task.sleep(for: .milliseconds(500)) }
        guard let stamp = Self.stamp(url), stamp.size > 0 else { inFlight.remove(url.path); return }
        if ledger.contains(f.id, path: url.path, size: stamp.size, modified: stamp.modified) { inFlight.remove(url.path); return }
        // The folder may have changed while the file was being written.
        guard let folder = folders.first(where: { $0.id == f.id && $0.enabled }) else { inFlight.remove(url.path); return }
        let action = folder.action
        let verdict = WatchFilter.check(kind: FileDetection.classify(url).mediaKind, bytes: stamp.size, allowed: action.takes,
                                        options: folder.settings)
        guard verdict == .accept, action.tool?.takes(url) ?? true else { inFlight.remove(url.path); return }

        switch action {
        case .tool(let tool) where tool.shape == .assemble:
            batches[folder.id, default: []].append((url, arrived))
            batchTimers[folder.id]?.invalidate()
            let id = folder.id
            batchTimers[id] = Timer.scheduledTimer(withTimeInterval: folder.settings.batchWindow, repeats: false) { _ in
                MainActor.assumeIsolated { FolderWatcher.shared.flushBatch(id) }
            }
        case .tool(let tool):
            await run(tool, on: [url], folder: folder)
        case .process(let mode):
            await process(url, mode: mode, folder: folder)
        }
    }

    /// A batch whose window closed: one run of the tool on its files, in Finder name order.
    private func flushBatch(_ id: UUID) {
        batchTimers[id] = nil
        guard let files = batches.removeValue(forKey: id), !files.isEmpty else { return }
        guard let folder = folders.first(where: { $0.id == id }), case .tool(let tool) = folder.action else {
            files.forEach { inFlight.remove($0.url.path) }
            return
        }
        let ordered = WatchBatching.batches(files, window: .infinity).first ?? []
        Task { await self.run(tool, on: ordered, folder: folder) }
    }

    private func run(_ tool: ToolID, on inputs: [URL], folder: WatchedFolder) async {
        defer { inputs.forEach { inFlight.remove($0.path) } }
        let stamps = inputs.map(Self.stamp)
        if tool == .combinePDFs, inputs.count < 2 {
            for (u, s) in zip(inputs, stamps) { if let s { ledger.mark(folder.id, path: u.path, size: s.size, modified: s.modified) } }
            WatchLedgerFile.save(ledger)
            report(WatchResult(folder: folder.id, inputs: inputs.map(\.path), outputs: [], message: "Un seul PDF arrivé : rien à combiner"), folder: folder)
            return
        }
        let prefs = PreferencesStore.shared.prefs
        let o = folder.settings
        let options = ToolJobs.savedOptions(tool, prefs: prefs).merging(o.toolOptions ?? [:]) { _, own in own }
        let plan = ToolJobs.makePlan(tool: tool, inputs: inputs, options: options, origin: .watch, outputFolder: folder.outputFolder)
        let run = ToolJobRun(plan: plan, batch: UUID(), namePrefix: WatchedFolder.clean(o.prefix),
                             nameSuffix: WatchedFolder.clean(o.suffix), trashInputs: o.deleteOriginals)
        let collected = WatchCollector()
        begin(folder)
        await limiter.run {
            await run.run { event in
                if case .finished(let i, let result, _) = event { collected.add(i, result) }
            }
        }
        for (i, unit) in plan.units.enumerated() {
            let result = collected.result(i)
            for u in unit {
                if let s = stamps[inputs.firstIndex(of: u) ?? 0] { ledger.mark(folder.id, path: u.path, size: s.size, modified: s.modified) }
            }
            switch result {
            case .success(let outs)?:
                markOutputs(outs, folder: folder)
                report(WatchResult(folder: folder.id, inputs: unit.map(\.path), outputs: outs), folder: folder)
            case .failure(let e)?:
                report(WatchResult(folder: folder.id, inputs: unit.map(\.path), outputs: [], message: e.localizedDescription), folder: folder)
            case nil: break
            }
        }
        WatchLedgerFile.save(ledger)
        end(folder)
    }

    private func begin(_ folder: WatchedFolder) { activeCount += 1; running[folder.id, default: 0] += 1 }
    private func end(_ folder: WatchedFolder) {
        activeCount -= 1
        running[folder.id, default: 1] -= 1
        if running[folder.id] == 0 { running[folder.id] = nil }
    }

    private func process(_ url: URL, mode: ProcessMode, folder: WatchedFolder) async {
        defer { inFlight.remove(url.path) }
        let stamp = Self.stamp(url)
        let snapshot = folder.snapshot(base: PreferencesStore.shared.prefs)
        let out = folder.outputFolder
        begin(folder)
        let result: Result<PipelineResult, Error> = await limiter.run {
            do { return .success(try await Pipeline.run(input: url, mode: mode, snapshot: snapshot, index: 1, outputFolder: out, origin: .watch) { _ in }) }
            catch { return .failure(error) }
        }
        if let stamp { ledger.mark(folder.id, path: url.path, size: stamp.size, modified: stamp.modified) }
        switch result {
        case .success(let r):
            markOutputs(r.outputs, folder: folder)
            report(WatchResult(folder: folder.id, inputs: [url.path], outputs: r.outputs, message: r.outputs.isEmpty ? (r.note ?? "inchangé") : nil),
                   folder: folder, counts: !r.outputs.isEmpty)
        case .failure(let e):
            NSLog("Forma watched folder: \(url.path): \(e.localizedDescription)")
            report(WatchResult(folder: folder.id, inputs: [url.path], outputs: [], message: e.localizedDescription), folder: folder)
        }
        WatchLedgerFile.save(ledger)
        end(folder)
    }

    /// Results written inside a watched folder are never taken for new files. A result that is a folder (the icons of
    /// Icônes d'app) has its files marked too: « Tout retraiter » with subfolders would otherwise make icons of them.
    private func markOutputs(_ outputs: [URL], folder: WatchedFolder) {
        for o in WatchOutputs.files(outputs) {
            guard let s = Self.stamp(o) else { continue }
            for f in folders where o.path.hasPrefix(f.path + "/") {
                ledger.mark(f.id, path: o.path, size: s.size, modified: s.modified, output: true)
            }
        }
    }

    private func report(_ r: WatchResult, folder: WatchedFolder, counts: Bool? = nil) {
        recent.insert(r, at: 0)
        if recent.count > 60 { recent.removeLast(recent.count - 60) }
        let prefs = PreferencesStore.shared
        if counts ?? r.ok, let i = prefs.prefs.watchedFolders.firstIndex(where: { $0.id == folder.id }) {
            prefs.prefs.watchedFolders[i].processedCount += max(1, r.inputs.count)
            prefs.prefs.watchedFolders[i].lastRun = Date()
        }
        if !r.outputs.isEmpty, prefs.prefs.notifyWhenDone, let app = NSApp, !app.isActive {
            let total = r.outputs.reduce(Int64(0)) { $0 + $1.fileSize }
            let what = r.inputs.count > 1 ? "\(r.inputs.count) fichiers" : URL(fileURLWithPath: r.inputs[0]).lastPathComponent
            Notifier.post(title: "Dossier surveillé · \(folder.name)",
                          body: "\(what) → \(r.outputs.count > 1 ? "\(r.outputs.count) fichiers" : r.outputs[0].lastPathComponent) (\(total.formattedBytes))")
        }
    }

    // MARK: Changes made by the CLI

    private func observeExternalChanges() {
        guard !observing else { return }
        observing = true
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { FolderWatcher.shared.externalChange() } }
        }, Self.changedNotification as CFString, nil, .deliverImmediately)
    }

    private func externalChange() {
        CFPreferencesAppSynchronize("com.thibault.forma" as CFString)
        let fresh = PreferencesStore.loadSnapshot().watchedFolders
        guard fresh != folders else { return }
        PreferencesStore.shared.prefs.watchedFolders = fresh
        reload()
    }
}

/// Results of a run, by unit, filled from the runner's callbacks.
private final class WatchCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Int: Result<[URL], Error>] = [:]
    func add(_ i: Int, _ r: Result<[URL], Error>) { lock.withLock { results[i] = r } }
    func result(_ i: Int) -> Result<[URL], Error>? { lock.withLock { results[i] } }
}

/// The ledger on disk: ~/Library/Application Support/Forma/WatchedFolders.json.
enum WatchLedgerFile {
    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Forma", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("WatchedFolders.json")
    }

    static func load() -> WatchLedger {
        guard let data = try? Data(contentsOf: url), let l = try? JSONDecoder().decode(WatchLedger.self, from: data) else { return WatchLedger() }
        return l
    }

    static func save(_ ledger: WatchLedger) {
        guard let data = try? JSONEncoder().encode(ledger) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
