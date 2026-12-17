import Foundation
import AppKit
import PDFKit
import QuickLookThumbnailing

/// A file in a tool's list.
@MainActor
@Observable
final class ToolItem: Identifiable {
    let id = UUID()
    let url: URL
    let size: Int64
    var status: ItemStatus = .pending
    var thumbnail: NSImage?
    /// PDF: number of pages once read.
    var pageCount: Int?
    /// Image: size in pixels (upright) once read.
    var pixelSize: CGSize?
    /// Audio or video: length in seconds once read.
    var duration: Double?
    /// Why the tool will refuse this file (locked PDF, unreadable image…). The run waits until it is removed.
    var problem: String?
    /// Audio and video: what ffprobe read (streams, length, chapters) once read.
    var media: MediaInfo?
    /// Diaporama: the part of a video to show (nil = all of it).
    var trim: MediaTrim?
    var outputs: [URL] = []
    var historyID: UUID?
    /// A per-row choice of the tool (Vectoriser: the row's style), nil = the tool's default.
    var choice: String?

    init(url: URL) {
        self.url = url
        size = url.fileSize
    }

    var name: String { url.lastPathComponent }
}

/// A page of the PDF open in « Organiser les pages »: which page of the source, and how far it is turned.
struct PageItem: Identifiable, Hashable {
    let id = UUID()
    let index: Int
    var rotation = 0
}

/// The state of one tool's window page: its ordered list, its run (progress, stop), and what it made.
///
/// - `perFile` tools (Diviser) run file by file: a stop keeps what is done, the rest stays to do.
/// - `assemble` tools (Combiner, Images en PDF) make one file from the whole list, in list order.
/// - `pages` (Organiser) holds one PDF and its pages.
@MainActor
@Observable
final class ToolStore {
    let tool: ToolID
    var items: [ToolItem] = []
    var selection = Set<ToolItem.ID>()

    // Organiser les pages
    var pages: [PageItem] = []
    var pageSelection = Set<PageItem.ID>()
    @ObservationIgnored let renderer = PageRenderer()

    var isRunning = false
    var progress: Double = 0
    /// One line about the last run ("« x.pdf » créé · 12 pages · 0,4 s"), or why it failed.
    var summary: String?
    var failed = false
    var lastOutputs: [URL] = []
    var lastHistoryIDs: [UUID] = []
    /// « Images en PDF »: needed to open the PDF. Kept for this session only, never saved.
    var password = ""

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var context: ToolContext?

    init(tool: ToolID) {
        self.tool = tool
    }

    private var prefs: Preferences { PreferencesStore.shared.prefs }

    // MARK: List

    var isEmpty: Bool { items.isEmpty }

    /// Adds the files the tool takes (folders are expanded). Returns how many were added.
    @discardableResult
    func add(_ urls: [URL]) -> Int {
        // A folder's files come in Finder name order (the order matters for the tools that assemble).
        let files = urls.flatMap { url in
            url.isDirectory
                ? Pipeline.expand([url]).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                : Pipeline.expand([url])
        }.filter(tool.takes)
        guard !files.isEmpty else { return 0 }
        if tool.shape == .pages {
            // One PDF at a time: a new one replaces the current one (unless it is being saved).
            guard !isRunning, let url = files.first else { return 0 }
            openForPages(url)
            return 1
        }
        if tool.takesOneFile {
            // One image at a time (Icônes d'app): a new one replaces the current one.
            guard !isRunning, let url = files.first else { return 0 }
            clear()
            let item = ToolItem(url: url)
            items = [item]
            inspect(item)
            return 1
        }
        let known = Set(items.map(\.url))
        let new = files.filter { !known.contains($0) }.map(ToolItem.init)
        guard !new.isEmpty else { return 0 }
        items += new
        summary = nil
        failed = false
        for item in new { inspect(item) }
        return new.count
    }

    func remove(_ ids: Set<ToolItem.ID>) {
        items.removeAll { ids.contains($0.id) && !$0.status.isProcessing }
        selection.subtract(ids)
        if items.isEmpty { clear() }
    }

    func clear() {
        guard !isRunning else { return }
        items.removeAll()
        pages.removeAll()
        selection.removeAll()
        pageSelection.removeAll()
        renderer.close()
        summary = nil
        failed = false
        lastOutputs = []
        progress = 0
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !isRunning else { return }
        items.move(fromOffsets: source, toOffset: destination)
    }

    /// Reads what the rows show (thumbnail, pages or pixel size) and what would make the tool refuse the file.
    private func inspect(_ item: ToolItem) {
        loadThumbnail(item)
        if MediaTools.handles(tool) { MediaTools.inspect(item, tool: tool); return }
        if tool == .transcribe { inspectSound(item); return }
        let url = item.url, isPDF = tool.takesPDFOnly || FileDetection.classify(item.url) == .pdf
        Task.detached(priority: .userInitiated) {
            if isPDF {
                let probe = PDFTools.probe(url)
                await MainActor.run {
                    switch probe {
                    case .pages(let n):
                        item.pageCount = n
                        if n == 0 { item.problem = "Aucune page" }
                    case .locked: item.problem = "Protégé par un mot de passe"
                    case .unreadable: item.problem = "PDF illisible"
                    }
                }
            } else {
                let size = PDFTools.imagePixelSize(url)
                await MainActor.run {
                    item.pixelSize = size
                    if size == nil { item.problem = "Image illisible" }
                }
            }
        }
    }

    /// Audio or video: its length, and a problem when it has no sound to work on.
    private func inspectSound(_ item: ToolItem) {
        let url = item.url
        Task.detached(priority: .userInitiated) {
            var duration: Double?, problem: String?
            do { duration = try await AudioPCMReader.audioDuration(url) }    // MKV and WebM through ffprobe
            catch TranscriptionError.noAudio { problem = "Aucune piste audio" }
            catch { problem = "Son illisible" }
            let found = duration, refusal = problem
            await MainActor.run {
                item.duration = found
                if let refusal { item.problem = refusal }
            }
        }
    }

    private func loadThumbnail(_ item: ToolItem) {
        let req = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 80, height: 80),
                                               scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: [.thumbnail, .icon])
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            guard let img = rep?.nsImage else { return }
            Task { @MainActor in item.thumbnail = img }
        }
    }

    // MARK: Organiser les pages

    var source: ToolItem? { items.first }

    private func openForPages(_ url: URL) {
        clear()
        let item = ToolItem(url: url)
        items = [item]
        loadThumbnail(item)
        Task {
            switch await renderer.open(url) {
            case .pages(let n):
                guard items.first === item else { return }
                item.pageCount = n
                pages = (0..<n).map { PageItem(index: $0) }
                if n == 0 { item.problem = "Ce PDF n'a aucune page." }
            case .locked:
                item.problem = "« \(url.lastPathComponent) » est protégé par un mot de passe. Déverrouillez-le d'abord."
            case .unreadable:
                item.problem = "« \(url.lastPathComponent) » n'est pas un PDF lisible."
            }
        }
    }

    func rotate(_ ids: Set<PageItem.ID>, by degrees: Int) {
        for i in pages.indices where ids.contains(pages[i].id) {
            pages[i].rotation = ((pages[i].rotation + degrees) % 360 + 360) % 360
        }
    }

    func deletePages(_ ids: Set<PageItem.ID>) {
        guard pages.count - pages.filter({ ids.contains($0.id) }).count >= 1 else { return }
        pages.removeAll { ids.contains($0.id) }
        pageSelection.subtract(ids)
    }

    func movePages(fromOffsets source: IndexSet, toOffset destination: Int) {
        pages.move(fromOffsets: source, toOffset: destination)
    }

    /// Back to the document as it is on disk.
    func resetPages() {
        guard let n = source?.pageCount else { return }
        pages = (0..<n).map { PageItem(index: $0) }
        pageSelection.removeAll()
    }

    var pagesEdited: Bool {
        pages.map(\.index) != Array(0..<(source?.pageCount ?? 0)) || pages.contains { $0.rotation % 360 != 0 }
    }

    // MARK: Running

    /// Why the tool cannot run now, or nil when it can.
    var blocker: String? {
        if items.isEmpty { return tool.shape == .pages ? "Ajoutez un PDF" : "Ajoutez des fichiers" }
        if let bad = items.first(where: { $0.problem != nil }) {
            return tool.shape == .pages ? bad.problem : "Retirez « \(bad.name) » : \(bad.problem!.lowercased())"
        }
        switch tool {
        case .combinePDFs where items.count < 2: return "Ajoutez au moins deux PDF à combiner"
        case .splitPDF:
            if !PageRanges.isValidSyntax(prefs.tools.splitPDF.pageRange) { return "Plage de pages invalide" }
            if !items.contains(where: { $0.status == .pending || $0.status == .cancelled }) { return "Tout est déjà divisé" }
        case .transcribe:
            if prefs.tools.transcribe.model == .highQuality && !TranscriptionModels.shared.isReady { return "Installez d'abord le modèle « Haute qualité »" }
            if !items.contains(where: { $0.status == .pending || $0.status == .cancelled }) { return "Tout est déjà transcrit" }
        case .organizePages:
            if source?.pageCount == nil { return "Lecture du PDF…" }
            if pages.isEmpty { return "Gardez au moins une page" }
        case .combineVideos, .slideshow, .mergeAudio, .splitChapters: return MediaTools.blocker(self)
        case .crop, .removeBackground, .vectorize, .appIcons:
            if let b = imageToolBlocker { return b }
        default: break
        }
        return nil
    }

    var canRun: Bool { !isRunning && blocker == nil }

    func run(origin: HistoryOrigin = .app) {
        guard canRun, let runner = ToolRunners.runner(for: tool) else { return }
        isRunning = true
        progress = 0
        summary = nil
        failed = false
        lastOutputs = []
        lastHistoryIDs = []
        let started = Date()
        let tool = tool
        let ctx = ToolContext(tool: tool, origin: origin) { [weak self] p in
            Task { @MainActor in self?.progressChanged(p) }
        }
        context = ctx
        let options = currentOptions()
        let perFile = tool.shape == .perFile
        let batch = perFile ? items.filter { $0.status == .pending || $0.status == .cancelled } : items
        for item in batch { item.status = .processing(0.02); item.outputs = []; item.historyID = nil }

        task = Task { [weak self] in
            var made: [URL] = []
            var failure: String?
            var stopped = false
            if perFile {
                for (n, item) in batch.enumerated() {
                    if ctx.isCancelled { item.status = .cancelled; stopped = true; continue }
                    self?.current = (n, batch.count, item)
                    do {
                        let before = ctx.entries.count
                        let out = try await runner.run([item.url], options: options, context: ctx)
                        item.outputs = out
                        item.historyID = ctx.entries.count > before ? ctx.entries.last : nil
                        if out.isEmpty, let issue = ctx.issue(for: item.url) {
                            item.status = issue.skipped ? .skipped(issue.message) : .failed(issue.message)
                        } else {
                            item.status = .done
                        }
                        made += out
                    } catch is CancellationError {
                        item.status = .cancelled
                        stopped = true
                    } catch let skip as ToolSkipped {
                        item.status = .skipped(skip.reason)
                    } catch {
                        item.status = ctx.isCancelled ? .cancelled : .failed(error.localizedDescription)
                        if ctx.isCancelled { stopped = true }
                    }
                }
            } else {
                self?.current = nil
                do {
                    made = try await runner.run(batch.map(\.url), options: options, context: ctx)
                    for item in batch { item.status = .done; item.outputs = made; item.historyID = ctx.entries.last }
                } catch is CancellationError {
                    stopped = true
                    for item in batch { item.status = .pending }
                } catch {
                    if ctx.isCancelled { stopped = true } else { failure = error.localizedDescription }
                    for item in batch { item.status = .pending }
                }
            }
            self?.finish(made: made, entries: ctx.entries, failure: failure, stopped: stopped, elapsed: Date().timeIntervalSince(started))
        }
    }

    /// Stops the run. Files already written stay (and stay in the history).
    func stop() {
        context?.stop()
        task?.cancel()
    }

    @ObservationIgnored private var current: (index: Int, count: Int, item: ToolItem)?

    private func progressChanged(_ p: Double) {
        guard isRunning else { return }
        if let c = current {
            if case .processing = c.item.status { c.item.status = .processing(max(0.02, p)) }
            progress = (Double(c.index) + p) / Double(max(1, c.count))
        } else {
            progress = p
            for item in items where item.status.isProcessing { item.status = .processing(max(0.02, p)) }
        }
    }

    private func finish(made: [URL], entries: [UUID], failure: String?, stopped: Bool, elapsed: TimeInterval) {
        isRunning = false
        task = nil
        context = nil
        current = nil
        progress = 0
        lastOutputs = made
        lastHistoryIDs = entries
        let failures = items.filter { if case .failed = $0.status { true } else { false } }.count
        let skipped = items.filter { if case .skipped = $0.status { true } else { false } }.count
        if let failure {
            failed = true
            summary = failure
        } else if made.isEmpty {
            failed = failures > 0
            summary = stopped ? (entries.isEmpty ? "Arrêté : rien n'a été écrit" : "Arrêté : ce qui était fini est dans l'Historique")
                : failures > 0 ? "\(failures) échec\(failures > 1 ? "s" : "")"
                : skipped > 0 ? "Rien n'a été écrit : \(skipped) fichier\(skipped > 1 ? "s" : "") ignoré\(skipped > 1 ? "s" : "")" : nil
        } else {
            failed = false
            let total = made.reduce(Int64(0)) { $0 + $1.totalSize }
            // "3 PDF créés", "3 SRT créés": the kind of the results, or "fichiers" when they differ.
            let kinds = Set(made.map { $0.pathExtension.uppercased() })
            let noun = kinds.count == 1 && !kinds.first!.isEmpty ? kinds.first! : "fichiers"
            var parts = [made.count == 1 ? "« \(made[0].lastPathComponent) » créé"
                         : tool.createdSummary(made.count) ?? "\(made.count) \(noun) créés",
                         total.formattedBytes, AppModel.format(elapsed)]
            if failures > 0 { parts.append("\(failures) échec\(failures > 1 ? "s" : "")") }
            if skipped > 0 { parts.append("\(skipped) ignoré\(skipped > 1 ? "s" : "")") }
            let left = items.filter { $0.status == .cancelled }.count
            if stopped { parts.append(left > 0 ? "arrêté, \(left) restant\(left > 1 ? "s" : "")" : "arrêté") }
            summary = parts.joined(separator: " · ")
        }
        guard !made.isEmpty else { return }
        if prefs.autoCopyResult {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(made as [NSURL])
        }
        if prefs.processing.output.revealWhenDone { NSWorkspace.shared.activateFileViewerSelecting(made) }
        if prefs.notifyWhenDone, !NSApp.isActive { Notifier.post(title: tool.label, body: summary ?? "") }
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// The options of the next run: the saved ones, plus what only lives in the window (pages, password).
    private func currentOptions() -> Data? {
        let t = prefs.tools
        let enc = JSONEncoder()
        switch tool {
        case .combinePDFs: return try? enc.encode(t.combinePDFs)
        case .splitPDF: return try? enc.encode(t.splitPDF)
        case .organizePages:
            var o = t.organizePages
            o.pages = pages.map { PDFPageSpec(index: $0.index, rotation: $0.rotation) }
            return try? enc.encode(o)
        case .imagesToPDF:
            var o = t.imagesToPDF
            o.password = password
            return try? enc.encode(o)
        case .combineVideos, .slideshow, .mergeAudio, .splitChapters: return MediaTools.options(for: self)
        case .crop, .removeBackground, .vectorize, .appIcons: return imageToolOptions()
        case .transcribe: return try? enc.encode(t.transcribe)
        default: return nil
        }
    }

    // MARK: After undo

    /// History entries were undone: rows whose result went to the Trash can run again.
    func didUndo(_ ids: Set<UUID>) {
        var touched = false
        for item in items where item.historyID.map(ids.contains) == true {
            item.status = .pending
            item.outputs = []
            item.historyID = nil
            touched = true
        }
        if touched || !ids.isDisjoint(with: lastHistoryIDs) {
            lastOutputs = []
            summary = nil
        }
    }

    /// Runs again from the start (all rows back to "to do").
    func resetAll() {
        guard !isRunning else { return }
        for item in items { item.status = .pending; item.outputs = []; item.historyID = nil }
        summary = nil
        failed = false
    }

    var pendingCount: Int { items.filter { $0.status == .pending || $0.status == .cancelled }.count }
}

/// Renders the pages of the PDF open in « Organiser les pages », off the main thread, with its own copy of the
/// document (a PDFDocument is not shared between threads).
final class PageRenderer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.thibault.forma.pages", qos: .userInitiated)
    private var doc: PDFDocument?
    private var generation = 0

    func open(_ url: URL) async -> PDFTools.Probe {
        await withCheckedContinuation { cont in
            queue.async {
                self.generation += 1
                let probe = PDFTools.probe(url)
                self.doc = probe == .unreadable || probe == .locked ? nil : PDFDocument(url: url)
                cont.resume(returning: probe)
            }
        }
    }

    func close() { queue.async { self.doc = nil; self.generation += 1 } }

    /// The page at `index`, `maxSide` points on its long side, with its own rotation applied.
    func image(index: Int, maxSide: CGFloat) async -> NSImage? {
        await withCheckedContinuation { cont in
            queue.async {
                guard let page = self.doc?.page(at: index) else { return cont.resume(returning: nil) }
                let b = page.bounds(for: .cropBox)
                let turned = page.rotation % 180 != 0
                let w = turned ? b.height : b.width, h = turned ? b.width : b.height
                let s = maxSide / max(w, h, 1)
                cont.resume(returning: page.thumbnail(of: CGSize(width: w * s, height: h * s), for: .cropBox))
            }
        }
    }
}
