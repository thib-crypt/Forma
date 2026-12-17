import Foundation
import AppKit
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

enum ItemStatus: Equatable {
    case pending
    case processing(Double)
    case done
    case failed(String)
    case skipped(String)
    case cancelled

    var isFinished: Bool {
        switch self { case .done, .failed, .skipped, .cancelled: true; default: false }
    }
}

@MainActor
@Observable
final class FileItem: Identifiable {
    let id = UUID()
    let url: URL
    let inputClass: InputClass
    let kind: MediaKind
    let size: Int64
    var status: ItemStatus = .pending
    var outputs: [URL] = []
    var outputSize: Int64 = 0
    var note: String?
    var resolutionBadge: String?       // upscale mode: "3000 × 2000" instead of a size delta
    var targetOverride: String?        // per-file output format
    var presetOverride: String?        // per-file preset (`RowPreset`), raw value of the kind's preset
    var thumbnail: NSImage?
    var startedAt: Date?
    var finishedAt: Date?
    var historyID: UUID?               // history entry of the last successful run (for undo)
    var dropLinks: [String] = []       // links on Drop (sent after processing, or by hand)
    var isSendingToDrop = false
    var subtitle: SubtitleAttachment?  // Convertir, videos: subtitles of this file (RowSubtitleActions)
    var subtitleJob: SubtitleJob?      // « Transcrire et incruster » under way, or the message it left

    init(url: URL) {
        self.url = url
        inputClass = FileDetection.classify(url)
        kind = inputClass.mediaKind ?? .image
        size = url.fileSize
    }

    var name: String { url.lastPathComponent }
    var inputExt: String { url.pathExtension.uppercased() }
    /// The per-file format, « Garder » resolved to the input format.
    var overrideFormat: FormatDescriptor? { targetOverride.flatMap { ProcessingSnapshot.format(forOverride: $0, url: url) } }
    var savings: Double? {
        guard status == .done, size > 0, outputSize > 0 else { return nil }
        return 1 - Double(outputSize) / Double(size)
    }
    var progress: Double {
        switch status {
        case .processing(let p): p
        case .done, .failed, .skipped, .cancelled: 1
        case .pending: 0
        }
    }
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    /// Pipeline mode of the list shown. Kept in step with `tool` both ways, so the code that predates the sidebar
    /// (menu bar, preview, requests) can keep setting the mode.
    var mode: ProcessMode {
        didSet {
            guard mode != oldValue else { return }
            PreferencesStore.shared.prefs.lastMode = mode
            if tool.processMode != mode { tool = ToolID(mode) }
        }
    }
    /// Tool selected in the sidebar (remembered across launches).
    var tool: ToolID {
        didSet {
            guard tool != oldValue else { return }
            PreferencesStore.shared.prefs.lastTool = tool
            if let m = tool.processMode, m != mode { mode = m }
        }
    }
    /// ⌘K « Aller à l'outil… » palette.
    var showPalette = false
    /// Shown above the list when dropped files did not fit the tool.
    var suggestion: ToolSuggestion?
    var convertItems: [FileItem] = []
    var compressItems: [FileItem] = []
    var upscaleItems: [FileItem] = []
    /// Lists of the tools that are not pipeline modes (PDF tools…), one store per tool, kept when switching tools.
    let toolStores: [ToolID: ToolStore] = Dictionary(uniqueKeysWithValues: ToolID.allCases
        .filter { $0.engine == .runner }.map { ($0, ToolStore(tool: $0)) })
    var isRunning = false
    var isPaused = false
    var runningMode: ProcessMode?
    var selection = Set<FileItem.ID>()
    var lastBatchSummary: String?
    var lastBatchID: UUID?

    private var runTask: Task<Void, Never>?
    private var pauseContinuations: [CheckedContinuation<Void, Never>] = []

    private init() {
        ToolRunners.checkRegistry()
        let prefs = PreferencesStore.shared.prefs
        let saved = prefs.lastTool ?? ToolID(prefs.lastMode)
        let opened = saved.isAvailable ? saved : .convert
        tool = opened
        mode = opened.processMode ?? prefs.lastMode
    }

    var prefs: Preferences {
        get { PreferencesStore.shared.prefs }
        set { PreferencesStore.shared.prefs = newValue }
    }

    func items(for mode: ProcessMode) -> [FileItem] {
        switch mode {
        case .convert: convertItems
        case .compress: compressItems
        case .upscale: upscaleItems
        }
    }
    var items: [FileItem] { items(for: mode) }

    private func setItems(_ list: [FileItem], for mode: ProcessMode) {
        switch mode {
        case .convert: convertItems = list
        case .compress: compressItems = list
        case .upscale: upscaleItems = list
        }
    }

    // MARK: Adding

    @discardableResult
    func add(_ urls: [URL], mode: ProcessMode? = nil, autoStart: Bool? = nil) -> Int {
        let m = mode ?? self.mode
        if let mode { self.mode = mode }
        let existing = Set(items(for: m).map(\.url))
        let files = Pipeline.expand(urls).filter {
            !existing.contains($0) && (m != .upscale || FileDetection.classify($0).mediaKind == .image)
        }
        guard !files.isEmpty else { return 0 }
        let new = files.map(FileItem.init)
        if m == .convert { new.forEach(applyInitialFormat) }
        setItems(items(for: m) + new, for: m)
        new.forEach(loadThumbnail)
        let shouldStart = autoStart ?? (m != .convert && prefs.autoStartOnDrop)
        if shouldStart { start(mode: m) }
        return new.count
    }

    /// Shows the main window on a tool (⌘1…⌘9, palette, menu bar), and the ⌘K palette if asked.
    func open(_ tool: ToolID?, palette: Bool = false) {
        if let tool, tool.isAvailable { self.tool = tool }
        WindowRouter.shared.show(.main)
        if palette { showPalette = true }
    }

    /// Files dropped on a tool (its sidebar row, or its own window area): opens the tool, adds what it takes, and offers
    /// another tool for the rest. Returns how many files were added.
    @discardableResult
    func drop(_ urls: [URL], on tool: ToolID, autoStart: Bool? = nil) -> Int {
        guard tool.isAvailable else { return 0 }
        self.tool = tool
        let files = Pipeline.expand(urls)
        let refused = files.filter { !tool.takes($0) }
        let taken = files.filter { !refused.contains($0) }
        let added: Int
        if let m = tool.processMode {
            added = add(taken, mode: m, autoStart: autoStart)
        } else {
            added = store(for: tool)?.add(taken) ?? 0
        }
        suggestion = refused.isEmpty ? nil : ToolSuggestion(files: refused, refusedBy: tool, added: added)
        return added
    }

    /// The list of a tool that is not a pipeline mode.
    func store(for tool: ToolID) -> ToolStore? { toolStores[tool] }

    /// A tool of the sidebar (not Convertir / Compresser) is working, or a download.
    var toolsAreWorking: Bool {
        toolStores.values.contains(where: \.isRunning) || DownloadStore.shared.isRunning || RowSubtitleActions.shared.isBusy
    }

    /// Stops every tool of the sidebar and the downloads (quitting).
    func stopTools() {
        for s in toolStores.values where s.isRunning { s.stop() }
        if DownloadStore.shared.isRunning { DownloadStore.shared.stop() }
        RowSubtitleActions.shared.stopAll()
    }

    /// What the sidebar shows for a tool: its activity while it works, its number of files otherwise.
    func activity(for tool: ToolID) -> (count: Int, working: Bool, progress: Double, paused: Bool) {
        if let m = tool.processMode {
            let working = isRunning && runningMode == m
            return (items(for: m).count, working, working ? overallProgress : 0, isPaused)
        }
        if tool == .videoDownload { return DownloadStore.shared.activity }
        guard let s = store(for: tool) else { return (0, false, 0, false) }
        return (s.items.count, s.isRunning, s.progress, false)
    }

    /// Runs the suggested tool on the files the previous one refused.
    func acceptSuggestion() {
        guard let s = suggestion, let alternative = s.alternative else { return }
        suggestion = nil
        drop(s.files, on: alternative)
    }

    /// Drag-to-reorder in the current list (processing follows the list order).
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var list = items
        list.move(fromOffsets: source, toOffset: destination)
        setItems(list, for: mode)
    }

    /// The format a file dropped in Convertir starts with (Settings › Sortie › Format par défaut).
    private func applyInitialFormat(_ item: FileItem) {
        let p = prefs
        item.targetOverride = FormatRules.initialOverride(
            ext: item.url.pathExtension, isImage: item.kind == .image || item.kind == .document,
            rules: p.processing.mappings.map { ($0.input, $0.output) },
            droppedImageTarget: p.droppedImageTarget, lastUsed: p.lastOutputFormats)
    }

    /// Remembers the format chosen for a file's extension: the next file of that extension starts with it.
    func rememberFormat(_ id: String?, for items: [FileItem]) {
        guard let id, !id.isEmpty else { return }
        var memory = prefs.lastOutputFormats
        for item in items { memory[item.url.pathExtension.lowercased()] = id }
        if memory != prefs.lastOutputFormats { prefs.lastOutputFormats = memory }
    }

    private func loadThumbnail(_ item: FileItem) {
        let req = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 64, height: 64),
                                               scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: [.thumbnail, .icon])
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            guard let img = rep?.nsImage else { return }
            Task { @MainActor in item.thumbnail = img }
        }
    }

    // MARK: Queue control

    func start(mode: ProcessMode? = nil, snapshot: ProcessingSnapshot? = nil, origin: HistoryOrigin = .app) {
        let m = mode ?? self.mode
        guard !isRunning else { return }
        let pending = items(for: m).filter { $0.status == .pending || $0.status == .cancelled }
        guard !pending.isEmpty else { return }
        pending.forEach { $0.status = .pending }
        isRunning = true
        isPaused = false
        runningMode = m
        lastBatchSummary = nil
        // Agrandir in the window uses the tool's factor (×4 by default); recipes and scheduled jobs bring their own
        // snapshot, whose factor stays ×2 unless it says otherwise.
        let snap: ProcessingSnapshot = {
            var s = snapshot ?? prefs.processing
            if snapshot == nil, m == .upscale { s.upscaleFactor = prefs.tools.upscaleFactor }
            return s
        }()
        let batch = UUID()
        // {index} / {sequence}: the position in the list, whatever lane the file goes through.
        let positions = Dictionary(uniqueKeysWithValues: pending.enumerated().map { ($1.id, $0 + 1) })
        lastBatchID = batch
        // Upscaling is bound by the Neural Engine (one tile at a time): 2 lanes overlap decode/encode with inference.
        let imageWidth = m == .upscale ? 2 : SystemInfo.imageParallelism(requested: prefs.maxParallelImages)
        let mediaWidth = max(1, prefs.maxParallelVideos)

        runTask = Task { [weak self] in
            guard let self else { return }
            let started = Date()
            let images = pending.filter { $0.kind == .image || $0.kind == .document || $0.kind == .office }
            let media = pending.filter { $0.kind == .video || $0.kind == .audio }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.lane(images, width: imageWidth, mode: m, snapshot: snap, origin: origin, batch: batch, positions: positions) }
                group.addTask { await self.lane(media, width: mediaWidth, mode: m, snapshot: snap, origin: origin, batch: batch, positions: positions) }
            }
            for t in self.dropTasks { await t.value }
            self.dropTasks.removeAll()
            self.finishBatch(pending, mode: m, elapsed: Date().timeIntervalSince(started))
        }
    }

    private func lane(_ items: [FileItem], width: Int, mode: ProcessMode, snapshot: ProcessingSnapshot,
                      origin: HistoryOrigin, batch: UUID, positions: [FileItem.ID: Int]) async {
        guard !items.isEmpty else { return }
        var iterator = items.enumerated().makeIterator()
        await withTaskGroup(of: Void.self) { group in
            func enqueueNext() async -> Bool {
                await self.waitIfPaused()
                guard !Task.isCancelled, let (i, item) = iterator.next() else { return false }
                let index = positions[item.id] ?? i + 1
                group.addTask { await self.process(item, index: index, mode: mode, snapshot: snapshot, origin: origin, batch: batch) }
                return true
            }
            for _ in 0..<width { if !(await enqueueNext()) { break } }
            while await group.next() != nil {
                _ = await enqueueNext()
            }
        }
    }

    private func process(_ item: FileItem, index: Int, mode: ProcessMode, snapshot: ProcessingSnapshot,
                         origin: HistoryOrigin, batch: UUID) async {
        if Task.isCancelled { item.status = .cancelled; return }
        item.status = .processing(0.02)
        item.startedAt = Date()
        // « Transcrire et incruster » still working on this video: its subtitles come first.
        if item.subtitleJob?.isActive == true {
            await RowSubtitleActions.shared.waitUntilDone(item)
            if Task.isCancelled { item.status = .cancelled; item.finishedAt = Date(); return }
            if case .message(let message, isError: true)? = item.subtitleJob {
                item.status = .failed("Sous-titres non créés : \(message)")
                item.finishedAt = Date()
                return
            }
        }
        var snapshot = snapshot
        RowPreset.apply(item.presetOverride, kind: item.kind, mode: mode, to: &snapshot)
        let url = item.url
        let override = item.overrideFormat
        let subtitle = item.kind == .video ? item.subtitle : nil
        let throttle = ProgressThrottle()
        do {
            // Shared slots with JobCenter: a Finder job and this batch never double the load.
            let result = try await WorkLimits.run(item.kind) {
                try await Pipeline.run(input: url, mode: mode, snapshot: snapshot, index: index, targetOverride: override,
                                       origin: origin, batch: batch, subtitle: subtitle) { p in
                    guard throttle.shouldEmit(p) else { return }
                    Task { @MainActor in if case .processing = item.status { item.status = .processing(max(0.02, p)) } }
                }
            }.get()
            item.outputs = result.outputs
            item.outputSize = result.outputSize
            item.note = result.note
            item.historyID = result.historyID
            if mode == .upscale, let out = result.outputs.first { item.resolutionBadge = Self.pixelSize(of: out) }
            item.status = result.skipped ? .skipped(result.note ?? "Ignoré") : .done
            if prefs.drop.afterProcessing, !result.outputs.isEmpty, DropServer.isConfigured(prefs.drop) {
                dropTasks.append(Task { await self.sendToDrop(item, urls: result.outputs, origin: origin, batch: batch, entry: result.historyID) })
            }
        } catch is CancellationError {
            item.status = .cancelled
        } catch {
            item.status = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
        }
        item.finishedAt = Date()
    }

    // MARK: Drop

    @ObservationIgnored private var dropTasks: [Task<Void, Never>] = []

    /// Sends files to Drop and attaches the links to the row. The link is copied by the caller (batch end or single send).
    @discardableResult
    func sendToDrop(_ item: FileItem, urls: [URL], origin: HistoryOrigin = .app, batch: UUID? = nil, entry: UUID? = nil,
                    copyWhenDone: Bool = false) async -> [String] {
        let drop = prefs.drop
        item.isSendingToDrop = true
        defer { item.isSendingToDrop = false }
        var links: [String] = []
        for url in urls {
            do {
                let up = try await WorkLimits.uploads.run { () async -> Result<DropUpload, Error> in
                    do { return .success(try await DropUploader.upload(url, prefs: drop, origin: origin, batch: batch, entry: entry)) }
                    catch { return .failure(error) }
                }.get()
                links.append(up.url)
            } catch {
                Toast.show("Drop : \(error.localizedDescription)", symbol: "exclamationmark.triangle")
            }
        }
        item.dropLinks += links
        if copyWhenDone, !links.isEmpty {
            DropUploader.copy(links)
            Toast.show(links.count == 1 ? "Lien Drop copié" : "\(links.count) liens Drop copiés", symbol: "link")
        }
        return links
    }

    private func finishBatch(_ batch: [FileItem], mode: ProcessMode, elapsed: TimeInterval) {
        isRunning = false
        isPaused = false
        runningMode = nil
        runTask = nil
        let done = batch.filter { $0.status == .done }
        let failed = batch.filter { if case .failed = $0.status { true } else { false } }
        let before = done.reduce(Int64(0)) { $0 + $1.size }
        let after = done.reduce(Int64(0)) { $0 + ($1.outputs.isEmpty ? $1.size : $1.outputSize) }
        var summary = "\(done.count) fichier\(done.count > 1 ? "s" : "") traité\(done.count > 1 ? "s" : "") en \(Self.format(elapsed))"
        if before > after { summary += " · \((before - after).formattedBytes) économisés" }
        if !failed.isEmpty { summary += " · \(failed.count) échec\(failed.count > 1 ? "s" : "")" }
        let stopped = batch.filter { $0.status == .cancelled }.count
        if stopped > 0 { summary += " · arrêté, \(stopped) restant\(stopped > 1 ? "s" : "")" }
        lastBatchSummary = summary
        guard !done.isEmpty || !failed.isEmpty else { return }

        let outputs = done.flatMap(\.outputs)
        let links = done.flatMap(\.dropLinks)
        if !links.isEmpty {
            summary += " · \(links.count) lien\(links.count > 1 ? "s" : "") Drop"
            lastBatchSummary = summary
            if prefs.drop.copyLink { DropUploader.copy(links) }
        }
        if prefs.autoCopyResult, !outputs.isEmpty, links.isEmpty || !prefs.drop.copyLink {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects(outputs as [NSURL])
        }
        if prefs.processing.output.revealWhenDone, !outputs.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(outputs)
        }
        if prefs.notifyWhenDone, !NSApp.isActive {
            Notifier.post(title: mode.doneLabel, body: summary)
        }
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    nonisolated static func pixelSize(of url: URL) -> String? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return "\(w) × \(h)"
    }

    static func format(_ t: TimeInterval) -> String {
        t < 60 ? String(format: "%.1f s", t) : String(format: "%d min %02d s", Int(t) / 60, Int(t) % 60)
    }

    func pause() { isPaused = true }

    func resume() {
        isPaused = false
        let c = pauseContinuations
        pauseContinuations.removeAll()
        c.forEach { $0.resume() }
    }

    private func waitIfPaused() async {
        guard isPaused else { return }
        await withCheckedContinuation { pauseContinuations.append($0) }
    }

    func cancel() {
        runTask?.cancel()
        resume()
    }

    // MARK: List management

    func remove(_ ids: Set<FileItem.ID>) {
        let removed = items.filter { ids.contains($0.id) && !$0.status.isProcessing }
        setItems(items.filter { !ids.contains($0.id) || $0.status.isProcessing }, for: mode)
        selection.subtract(ids)
        RowSubtitleActions.shared.discard(removed)
    }

    func clearFinished() {
        let removed = items.filter(\.status.isFinished)
        setItems(items.filter { !$0.status.isFinished }, for: mode)
        RowSubtitleActions.shared.discard(removed)
    }

    func removeAll() {
        guard !isRunning || runningMode != mode else { return }
        let removed = items
        setItems([], for: mode)
        selection.removeAll()
        RowSubtitleActions.shared.discard(removed)
    }

    func reset(_ item: FileItem) {
        item.status = .pending
        item.outputs = []
        item.outputSize = 0
        item.note = nil
        item.resolutionBadge = nil
        item.historyID = nil
        item.dropLinks = []
    }

    /// Called after history entries were undone: matching rows go back to "pending" so they can be re-tuned and rerun.
    func didUndo(_ ids: Set<UUID>) {
        for list in [convertItems, compressItems, upscaleItems] {
            for item in list where item.historyID.map(ids.contains) == true { reset(item) }
        }
        for store in toolStores.values { store.didUndo(ids) }
        lastBatchSummary = nil
    }

    func retryFailed() {
        for i in items where { if case .failed = i.status { true } else { false } }() { reset(i) }
        start()
    }

    func resetAndRun() {
        items.forEach(reset)
        start()
    }

    var pendingCount: Int { items.filter { $0.status == .pending }.count }
    var doneCount: Int { items.filter { $0.status.isFinished }.count }
    var overallProgress: Double {
        let list = runningMode.map(items(for:)) ?? items
        guard !list.isEmpty else { return 0 }
        return list.reduce(0) { $0 + $1.progress } / Double(list.count)
    }
    var totalSaved: Int64 {
        items.filter { $0.status == .done && !$0.outputs.isEmpty }.reduce(Int64(0)) { $0 + max(0, $1.size - $1.outputSize) }
    }
}

extension ItemStatus {
    var isProcessing: Bool { if case .processing = self { true } else { false } }
}

/// Files a tool refused when they were dropped on it, and the available tool that takes them.
struct ToolSuggestion: Equatable {
    let files: [URL]
    let refusedBy: ToolID
    let added: Int

    /// First available tool, in sidebar order, that takes every refused file.
    var alternative: ToolID? {
        ToolID.available.first { tool in tool != refusedBy && files.allSatisfy(tool.takes) }
    }

    var message: String {
        let n = files.count
        let what = n == 1 ? "1 fichier ignoré" : "\(n) fichiers ignorés"
        // Images in a format the tool does not read (SVG, formats only ImageMagick reads): Convertir makes them PNG.
        if refusedBy.accepts.contains(.image), files.allSatisfy({ FileDetection.classify($0).mediaKind == .image }) {
            return "\(what) : \(refusedBy.label) ne lit pas ce format d'image. Convertissez-\(n == 1 ? "le" : "les") d'abord en PNG."
        }
        let takes: String = switch refusedBy.accepts {
        case [.image]: "ne prend que des images"
        case [.audio]: "ne prend que de l'audio"
        case [.video]: "ne prend que des vidéos"
        case [.document]: "ne prend que des PDF"
        default: "ne prend pas ces fichiers"
        }
        return "\(what) : \(refusedBy.label) \(takes)."
    }
}

/// Limits progress callbacks to ~15/s per file so a 4K encode never floods the main thread.
final class ProgressThrottle: @unchecked Sendable {
    private var last = Date.distantPast
    private var lastValue = -1.0
    private let lock = NSLock()
    func shouldEmit(_ v: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        guard now.timeIntervalSince(last) > 0.066 || v >= 0.99 || abs(v - lastValue) > 0.1 else { return false }
        last = now; lastValue = v
        return true
    }
}
