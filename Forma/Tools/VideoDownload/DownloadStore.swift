import Foundation
import AppKit
import Observation

/// A link in « Télécharger une vidéo ».
@MainActor
@Observable
final class DownloadItem: Identifiable {
    enum Status: Equatable {
        /// yt-dlp reads the link (title, formats).
        case reading
        case ready
        case working(VideoDownloader.Progress)
        case done
        case failed(String)
        case cancelled
    }

    let id = UUID()
    let link: String
    let site: String?
    var probe: VideoProbe?
    var quality: DownloadQuality
    var status: Status = .reading
    var file: URL?
    var transcript: URL?
    /// Something to know about a link that worked (no transcript…).
    var warning: String?
    /// The link failed because yt-dlp is too old for it: the banner offers the update.
    var needsNewerTool = false
    var historyID: UUID?

    init(link: String, quality: DownloadQuality) {
        self.link = link
        self.site = DownloadLinks.site(link)
        self.quality = quality
    }

    var title: String { probe?.title ?? link }
    var isWorking: Bool { if case .working = status { true } else { false } }
    var canDownload: Bool { status == .ready || status == .cancelled || status == .reading }

    /// Qualities offered for this link: those its formats reach, best and sound only.
    var qualities: [DownloadQuality] {
        guard let max = probe?.maxHeight else { return DownloadQuality.allCases }
        return DownloadQuality.allCases.filter { q in q.height.map { $0 <= max } ?? true }
    }
}

/// The list of « Télécharger une vidéo », kept while Forma runs: links, their reading (3 at a time), their downloads
/// (one after the other), and the yt-dlp Forma uses.
@MainActor
@Observable
final class DownloadStore {
    static let shared = DownloadStore()

    enum ToolState: Equatable {
        case unknown, checking, missing
        case ready(YtDlpBinary)
        case installing(Double)
        case failed(String)
    }

    var items: [DownloadItem] = []
    var selection = Set<DownloadItem.ID>()
    var showAddLinks = false
    var isRunning = false
    var summary: String?
    var failed = false
    var lastOutputs: [URL] = []

    var tool: ToolState = .unknown
    /// Result of the last install or update ("yt-dlp mis à jour : …"), or why it failed.
    var toolMessage: String?
    var toolMessageIsError = false
    /// Forma's own copy, when installed. It may not be the one in use: a newer Homebrew or PATH copy wins.
    var managed: YtDlpBinary?
    /// True while an update replaces a yt-dlp that worked.
    var isUpdatingTool = false
    var jsRuntime: String?

    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var context: ToolContext?
    @ObservationIgnored private var reading: [DownloadItem.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var batch: [DownloadItem] = []

    private init() {}

    private var prefs: Preferences { PreferencesStore.shared.prefs }
    var binary: YtDlpBinary? { if case .ready(let b) = tool { b } else { nil } }

    // MARK: yt-dlp

    /// Looks for yt-dlp (and a JavaScript engine) once, or again when asked (« Rechercher yt-dlp à nouveau »).
    func checkTool(force: Bool = false) {
        guard force || tool == .unknown else { return }
        if case .installing = tool { return }
        let previous = binary
        tool = .checking
        jsRuntime = YtDlp.jsRuntime()?.name
        Task {
            let all = await YtDlp.survey()
            if case .installing = tool { return }
            managed = all.first { $0.source == .managed }
            tool = YtDlp.best(of: all).map(ToolState.ready) ?? .missing
            retryAfterToolChange(from: previous)
            readPending()
        }
    }

    /// The bar's yt-dlp menu can install or update Forma's copy (not while links download).
    var canUpdateTool: Bool {
        if case .ready = tool { return !isRunning }
        return false
    }

    /// Installs Forma's copy of yt-dlp, or updates it. The newest yt-dlp of the Mac is then used: Forma's fresh copy,
    /// unless Homebrew or the PATH has a newer one. When an update fails, the yt-dlp that worked stays in use.
    func installTool() {
        if case .installing = tool { return }
        guard !isRunning else { return }
        let previous = binary
        isUpdatingTool = previous != nil
        tool = .installing(0)
        toolMessage = nil
        toolMessageIsError = false
        Task {
            do {
                let result = try await YtDlp.installOrUpdate { p in
                    Task { @MainActor in if case .installing = DownloadStore.shared.tool { DownloadStore.shared.tool = .installing(p) } }
                }
                let all = await YtDlp.survey()
                managed = all.first { $0.source == .managed }
                let used = YtDlp.best(of: all)
                var message = result.message
                if let used, used.source != .managed {
                    message += " Forma garde \(used.source.owner) (\(used.version?.description ?? "?")), plus récent."
                }
                toolMessage = message
                tool = used.map(ToolState.ready) ?? .missing
            } catch {
                if let previous {
                    tool = .ready(previous)
                    toolMessage = "Mise à jour de yt-dlp impossible : \(error.localizedDescription)"
                    toolMessageIsError = true
                } else {
                    tool = .failed(error.localizedDescription)
                }
            }
            isUpdatingTool = false
            retryAfterToolChange(from: previous)
            readPending()
        }
    }

    /// Links an old yt-dlp could not handle are tried again by themselves once another one is in use.
    private func retryAfterToolChange(from previous: YtDlpBinary?) {
        guard let binary, binary != previous else { return }
        items.filter(\.needsNewerTool).forEach(reset)
    }

    /// Offered above the list: an old yt-dlp failed on a link, and Forma's copy would be newer.
    var suggestsToolUpdate: Bool {
        guard let version = binary?.version, version.isOutdated() else { return false }
        return items.contains(where: \.needsNewerTool)
    }

    // MARK: List

    /// Adds the web links found in `text` (one per line, or mixed with other text). Returns how many were added.
    @discardableResult
    func add(text: String) -> Int {
        let known = Set(items.map(\.link))
        let links = DownloadLinks.extract(text).filter { !known.contains($0) }
        guard !links.isEmpty else { return 0 }
        let quality = prefs.tools.videoDownload.quality
        items += links.map { DownloadItem(link: $0, quality: quality) }
        summary = nil
        failed = false
        checkTool()
        readPending()
        return links.count
    }

    func remove(_ ids: Set<DownloadItem.ID>) {
        for item in items where ids.contains(item.id) && !item.isWorking {
            reading[item.id]?.cancel()
            reading[item.id] = nil
        }
        items.removeAll { ids.contains($0.id) && !$0.isWorking }
        selection.subtract(ids)
    }

    /// Empties the list (the files downloaded stay).
    func clear() {
        guard !isRunning else { return }
        reading.values.forEach { $0.cancel() }
        reading.removeAll()
        items.removeAll()
        selection.removeAll()
        summary = nil
        failed = false
        lastOutputs = []
    }

    /// The bar's quality changed: links not downloaded yet follow it.
    func applyQuality(_ q: DownloadQuality) {
        for item in items where item.status != .done && !item.isWorking {
            item.quality = item.qualities.contains(q) ? q : .best
        }
    }

    func retry(_ item: DownloadItem) {
        reset(item)
        readPending()
    }

    private func reset(_ item: DownloadItem) {
        guard !item.isWorking else { return }
        item.warning = nil
        item.needsNewerTool = false
        item.status = item.probe == nil ? .reading : .ready
    }

    private func fail(_ item: DownloadItem, _ error: Error) {
        item.needsNewerTool = (error as? DownloadError)?.failure == .outdatedTool
        item.status = .failed(error.localizedDescription)
    }

    /// Reads the links waiting (title, qualities, size), 3 at a time.
    private func readPending() {
        guard let binary else { return }
        for item in items where item.status == .reading && item.probe == nil && reading[item.id] == nil {
            guard reading.count < 3 else { return }
            reading[item.id] = Task {
                do {
                    let probe = try await VideoDownloader.probe(item.link, binary: binary)
                    item.probe = probe
                    if !item.qualities.contains(item.quality) { item.quality = .best }
                    if item.status == .reading { item.status = .ready }
                } catch is CancellationError {
                } catch {
                    if item.status == .reading { fail(item, error) }
                }
                reading[item.id] = nil
                readPending()
            }
        }
    }

    // MARK: Downloading

    var downloadable: [DownloadItem] { items.filter(\.canDownload) }
    var canRun: Bool { !isRunning && binary != nil && !downloadable.isEmpty }

    var blocker: String? {
        if items.isEmpty { return "Ajoutez des liens" }
        switch tool {
        case .missing, .failed: return "Installez d'abord yt-dlp"
        case .checking, .unknown, .installing: return "Recherche de yt-dlp…"
        case .ready: break
        }
        if downloadable.isEmpty {
            let failures = items.filter { if case .failed = $0.status { true } else { false } }.count
            guard failures > 0 else { return "Tout est déjà téléchargé" }
            return "\(failures) échec\(failures > 1 ? "s" : "") · clic droit sur la ligne pour réessayer"
        }
        return nil
    }

    /// Downloads every link waiting, one after the other, into the bar's folder.
    func downloadAll() {
        guard canRun, let binary else { return }
        let options = prefs.tools.videoDownload
        let transcript: TranscribeOptions? = options.includeTranscript ? prefs.tools.transcribe : nil
        let folder = options.destination
        let todo = downloadable
        isRunning = true
        summary = nil
        failed = false
        lastOutputs = []
        batch = todo
        let ctx = ToolContext(tool: .videoDownload, origin: .app)
        context = ctx
        for item in todo {
            item.status = .working(.init(stage: .downloading, fraction: nil, label: "En attente"))
            item.warning = nil
            reading[item.id]?.cancel()
            reading[item.id] = nil
        }
        let started = Date()
        runTask = Task {
            var made: [URL] = []
            var stopped = false
            for item in todo {
                if ctx.isCancelled { item.status = .cancelled; stopped = true; continue }
                do {
                    let r = try await DownloadJob.run(link: item.link, probe: item.probe, quality: item.quality, folder: folder,
                                                      transcript: transcript, binary: binary, ctx: ctx) { p in
                        Task { @MainActor in if item.isWorking { item.status = .working(p) } }
                    }
                    item.file = r.file
                    item.transcript = r.transcript
                    item.warning = r.warning
                    item.historyID = r.historyID
                    item.status = .done
                    made.append(r.file)
                    if let t = r.transcript { made.append(t) }
                } catch is CancellationError {
                    item.status = .cancelled
                    stopped = true
                } catch {
                    if ctx.isCancelled { item.status = .cancelled; stopped = true } else { fail(item, error) }
                }
            }
            finish(made: made, stopped: stopped, elapsed: Date().timeIntervalSince(started))
        }
    }

    /// Stops the download in progress; its part is kept, and « Tout télécharger » resumes it.
    func stop() {
        context?.stop()
        runTask?.cancel()
    }

    private func finish(made: [URL], stopped: Bool, elapsed: TimeInterval) {
        isRunning = false
        runTask = nil
        context = nil
        batch = []
        lastOutputs = made
        let failures = items.filter { if case .failed = $0.status { true } else { false } }.count
        let videos = items.filter { $0.status == .done && made.contains($0.file ?? URL(fileURLWithPath: "/")) }.count
        if made.isEmpty {
            failed = failures > 0
            summary = stopped ? "Arrêté : le téléchargement reprendra où il s'est arrêté" : failures > 0 ? "\(failures) échec\(failures > 1 ? "s" : "")" : nil
        } else {
            failed = false
            var parts = [videos == 1 ? "1 vidéo téléchargée" : "\(videos) vidéos téléchargées",
                         made.reduce(Int64(0)) { $0 + $1.fileSize }.formattedBytes, AppModel.format(elapsed)]
            if failures > 0 { parts.append("\(failures) échec\(failures > 1 ? "s" : "")") }
            if stopped { parts.append("arrêté") }
            summary = parts.joined(separator: " · ")
        }
        guard !made.isEmpty else { return }
        if prefs.processing.output.revealWhenDone { NSWorkspace.shared.activateFileViewerSelecting(made) }
        if prefs.notifyWhenDone, !NSApp.isActive { Notifier.post(title: ToolID.videoDownload.label, body: summary ?? "") }
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// Progress of the current run, over its links.
    var progress: Double {
        guard isRunning, !batch.isEmpty else { return 0 }
        let sum = batch.reduce(0.0) { acc, item in
            switch item.status {
            case .done, .failed, .cancelled: acc + 1
            case .working(let p): acc + (p.stage == .downloading ? (p.fraction ?? 0) * 0.9 : 0.95)
            default: acc
            }
        }
        return sum / Double(batch.count)
    }

    /// For the sidebar row.
    var activity: (count: Int, working: Bool, progress: Double, paused: Bool) { (items.count, isRunning, progress, false) }

    /// Estimated size of what is left to download.
    var estimatedTotal: Int64 {
        items.filter(\.canDownload).compactMap { $0.probe?.estimatedSize($0.quality, av1: YtDlp.av1Playable) }.reduce(0, +)
    }
}
