import Foundation
import CoreMedia
import VideoToolbox
import os

// « Télécharger une vidéo » runs yt-dlp. Forma keeps its own copy (the official « folder » build, which starts in
// 0.2 s instead of 3–4 s for the one-file build) in ~/Library/Application Support/Forma/Tools/yt-dlp, checked against
// the release's SHA2-256SUMS, installed and updated in one click. A yt-dlp from Homebrew or the PATH is used instead
// when it is newer. Protected (DRM) content is refused, never worked around.

/// A yt-dlp that can run, and where it comes from.
struct YtDlpBinary: Equatable, Sendable {
    enum Source: String, Sendable {
        case managed, homebrew, path
        var label: String {
            switch self {
            case .managed: "copie gérée par Forma"
            case .homebrew: "Homebrew"
            case .path: "PATH"
            }
        }
        /// For sentences: « Forma garde celui de Homebrew ».
        var owner: String {
            switch self {
            case .managed: "la copie de Forma"
            case .homebrew: "celui de Homebrew"
            case .path: "celui du PATH"
            }
        }
    }
    var path: String
    var version: YtDlpVersion?
    var source: Source
}

enum YtDlpUpdate: Equatable, Sendable {
    case installed(YtDlpVersion?)
    case updated(from: YtDlpVersion?, to: YtDlpVersion?)
    case alreadyCurrent(YtDlpVersion?)

    var message: String {
        switch self {
        case .installed(let v): "yt-dlp \(v?.description ?? "") installé."
        case .updated(let a, let b): "yt-dlp mis à jour : \(a?.description ?? "?") → \(b?.description ?? "?")."
        case .alreadyCurrent(let v): "yt-dlp \(v?.description ?? "") est déjà à jour."
        }
    }
}

enum YtDlp {
    static let archiveName = "yt-dlp_macos.zip"
    static let executableName = "yt-dlp_macos"

    static var supportFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Forma", isDirectory: true)
    }
    static var managedFolder: URL { supportFolder.appendingPathComponent("Tools/yt-dlp", isDirectory: true) }
    static var managedExecutable: URL { managedFolder.appendingPathComponent(executableName) }
    private static var installRecord: URL { managedFolder.appendingPathComponent(".forma-install.json") }

    /// Where releases come from: the latest official release on GitHub, or a folder / URL given in
    /// `FORMA_YTDLP_SOURCE` (tests) that holds `yt-dlp_macos.zip` and `SHA2-256SUMS`.
    static var releaseBase: URL {
        if let s = ProcessInfo.processInfo.environment["FORMA_YTDLP_SOURCE"], !s.isEmpty {
            if s.hasPrefix("/") { return URL(fileURLWithPath: s, isDirectory: true) }
            if let u = URL(string: s.hasSuffix("/") ? s : s + "/") { return u }
        }
        return URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/")!
    }

    // MARK: Finding

    private static func candidates() -> [(String, YtDlpBinary.Source)] {
        var list: [(String, YtDlpBinary.Source)] = [(managedExecutable.path, .managed)]
        list += ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp"].map { ($0, .homebrew) }
        for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            list.append(((String(dir) as NSString).appendingPathComponent("yt-dlp"), .path))
        }
        var seen = Set<String>()
        return list.filter { FileManager.default.isExecutableFile(atPath: $0.0) && seen.insert($0.0).inserted }
    }

    static func version(at path: String) async -> YtDlpVersion? {
        guard let r = try? await ProcessRunner.run(path, ["--version"], timeout: 60), r.status == 0 else { return nil }
        return YtDlpVersion(String(decoding: r.stdout, as: UTF8.self))
    }

    /// Every yt-dlp on this Mac that answers `--version`, Forma's copy first (listed even when it does not answer).
    static func survey() async -> [YtDlpBinary] {
        var found: [YtDlpBinary] = []
        for (path, source) in candidates() {
            let v = await version(at: path)
            guard v != nil || source == .managed else { continue }
            found.append(YtDlpBinary(path: path, version: v, source: source))
        }
        return found
    }

    /// The one to use: the newest (Forma's copy wins a tie; a copy that gave no version loses to one that did).
    static func best(of binaries: [YtDlpBinary]) -> YtDlpBinary? {
        YtDlpVersion.newest(binaries.map(\.version)).map { binaries[$0] }
    }

    /// The newest yt-dlp on this Mac (Forma's copy wins a tie). nil when there is none.
    static func locate() async -> YtDlpBinary? { best(of: await survey()) }

    /// Forma's copy, if installed.
    static func managed() async -> YtDlpBinary? {
        guard FileManager.default.isExecutableFile(atPath: managedExecutable.path) else { return nil }
        return YtDlpBinary(path: managedExecutable.path, version: await version(at: managedExecutable.path), source: .managed)
    }

    // MARK: Installing

    /// Installs or updates Forma's copy from the latest release: SHA2-256SUMS first, then the archive (skipped when
    /// the installed one has the same checksum), checked, unpacked beside the old copy and swapped in.
    static func installOrUpdate(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> YtDlpUpdate {
        let fm = FileManager.default
        let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Forma/yt-dlp", isDirectory: true)
        try? fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let sumsFile = cache.appendingPathComponent("SHA2-256SUMS")
        try? fm.removeItem(at: sumsFile)
        try await FileDownloader.fetch(releaseBase.appendingPathComponent("SHA2-256SUMS"), to: sumsFile)
        let sums = (try? String(contentsOf: sumsFile, encoding: .utf8)) ?? ""
        guard let sha = Checksums.sha256(for: archiveName, in: sums) else {
            throw FetchError.cannotSave("la liste SHA2-256SUMS ne mentionne pas \(archiveName)")
        }
        let before = await managed()
        if before != nil, let record = try? Data(contentsOf: installRecord),
           let info = try? JSONDecoder().decode([String: String].self, from: record), info["sha256"] == sha {
            progress(1)
            return .alreadyCurrent(before?.version)
        }

        let archive = cache.appendingPathComponent(archiveName)
        try await FileDownloader.fetch(releaseBase.appendingPathComponent(archiveName), to: archive, sha256: sha) { w, t in
            if let t, t > 0 { progress(min(0.9, Double(w) / Double(t) * 0.9)) }
        }
        let staging = supportFolder.appendingPathComponent("Tools/yt-dlp.new", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let unzip = try await ProcessRunner.run("/usr/bin/ditto", ["-x", "-k", archive.path, staging.path], timeout: 600)
        guard unzip.status == 0, fm.isExecutableFile(atPath: staging.appendingPathComponent(executableName).path) else {
            try? fm.removeItem(at: staging)
            throw FetchError.cannotSave("archive de yt-dlp illisible")
        }
        progress(0.95)
        // First launch: macOS checks the new binaries once (≈ 3 s), which also proves the copy runs.
        guard let newVersion = await version(at: staging.appendingPathComponent(executableName).path) else {
            try? fm.removeItem(at: staging)
            throw FetchError.cannotSave("la nouvelle copie de yt-dlp ne démarre pas")
        }
        let old = supportFolder.appendingPathComponent("Tools/yt-dlp.old", isDirectory: true)
        try? fm.removeItem(at: old)
        if fm.fileExists(atPath: managedFolder.path) { try fm.moveItem(at: managedFolder, to: old) }
        try fm.moveItem(at: staging, to: managedFolder)
        try? fm.removeItem(at: old)
        try? fm.removeItem(at: archive)
        let record = ["sha256": sha, "version": newVersion.description, "date": ISO8601DateFormatter().string(from: Date())]
        try? JSONEncoder().encode(record).write(to: installRecord)
        progress(1)
        return before == nil ? .installed(newVersion) : .updated(from: before?.version, to: newVersion)
    }

    /// Removes Forma's copy.
    static func removeManaged() throws {
        if FileManager.default.fileExists(atPath: managedFolder.path) { try FileManager.default.removeItem(at: managedFolder) }
    }

    // MARK: Helpers

    /// A JavaScript engine for yt-dlp (YouTube hides formats from clients that cannot run its scripts): deno, node or
    /// bun, in that order.
    static func jsRuntime() -> (name: String, path: String)? {
        let home = NSHomeDirectory()
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.deno/bin", "\(home)/.bun/bin", "/opt/local/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for name in ["deno", "node", "bun"] {
            for dir in dirs {
                let p = (dir as NSString).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: p) { return (name, p) }
            }
        }
        return nil
    }

    /// The JavaScript engine to hand to `binary`, if it takes one. `--js-runtimes` only exists in recent versions: an
    /// older yt-dlp (an old Homebrew or PATH copy) stops at an unknown option, so the engine goes only to a yt-dlp
    /// whose help lists the option.
    static func jsRuntime(for binary: YtDlpBinary) async -> (name: String, path: String)? {
        guard let js = jsRuntime() else { return nil }
        return await acceptsJSRuntimes(binary) ? js : nil
    }

    private static let jsSupport = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])

    /// Whether `binary` knows `--js-runtimes`, read once per binary and version from its help.
    static func acceptsJSRuntimes(_ binary: YtDlpBinary) async -> Bool {
        let key = binary.path + "|" + (binary.version?.description ?? "")
        if let known = jsSupport.withLock({ $0[key] }) { return known }
        let r = try? await ProcessRunner.run(binary.path, ["--help"], timeout: 60)
        let ok = r.map { $0.status == 0 && YtDlpArguments.helpListsJSRuntimes(String(decoding: $0.stdout, as: UTF8.self)) } ?? false
        jsSupport.withLock { $0[key] = ok }
        return ok
    }

    /// AV1 only when the Mac decodes it in hardware (M3 and later): otherwise QuickTime would stutter or refuse it.
    static var av1Playable: Bool { VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) }

    static var ffmpeg: String? { Tool.ffmpeg.path }

    /// yt-dlp's own cache (scripts of the sites), in Forma's cache folder.
    static var cacheFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Forma/yt-dlp-cache", isDirectory: true)
    }
}

// MARK: - Downloading

struct DownloadError: LocalizedError, Equatable {
    let failure: DownloadFailure
    let detail: String

    var errorDescription: String? {
        failure == .other ? (detail.isEmpty ? failure.message : "Le téléchargement a échoué : \(detail)") : failure.message
    }

    /// `reading`: yt-dlp only read the link (see `DownloadFailure.classify`).
    static func from(stderr: String, binary: YtDlpBinary, reading: Bool) -> DownloadError {
        DownloadError(failure: DownloadFailure.classify(stderr, reading: reading, outdated: binary.version?.isOutdated() ?? false),
                      detail: DownloadFailure.detail(stderr))
    }
}

enum VideoDownloader {
    /// What the window shows while a link downloads.
    struct Progress: Sendable, Equatable {
        enum Stage: Sendable, Equatable { case downloading, converting, transcribing }
        var stage: Stage
        var fraction: Double?
        var speed: Double?
        var eta: Int?
        var label: String
    }

    /// Title, formats and subtitles of a link (yt-dlp -J). Playlists, protected videos and lives are refused here.
    static func probe(_ link: String, binary: YtDlpBinary) async throws -> VideoProbe {
        let args = YtDlpArguments.probe(link, jsRuntime: await YtDlp.jsRuntime(for: binary), ffmpeg: YtDlp.ffmpeg, cacheDir: YtDlp.cacheFolder.path)
        let r = try await ProcessRunner.run(binary.path, args, timeout: 180)
        try Task.checkCancellation()
        guard r.status == 0 else { throw DownloadError.from(stderr: r.stderr, binary: binary, reading: true) }
        let probe: VideoProbe
        do { probe = try VideoProbe(json: r.stdout) } catch {
            throw DownloadError(failure: .other, detail: "réponse de yt-dlp illisible")
        }
        if probe.isPlaylist { throw DownloadError(failure: .playlist, detail: "") }
        if probe.allProtected { throw DownloadError(failure: .drm, detail: "") }
        if probe.isLive { throw DownloadError(failure: .notLive, detail: "") }
        return probe
    }

    struct Request: Sendable {
        var link: String
        var quality: DownloadQuality
        /// Language of the site's subtitles to fetch (nil: none).
        var subtitleLanguage: String?
        var subtitleFormat = "srt"
    }

    /// What yt-dlp left in the download's folder: the file, and the site's subtitles when asked.
    struct Outcome: Sendable {
        var file: URL
        var subtitles: [URL]
    }

    /// The folder where one link downloads (see `DownloadWorkspace`), locked while a run works in it. A second run of
    /// the same link at the same quality (the window and the CLI, a Shortcut) gets a folder of its own instead, which
    /// goes at the end.
    final class Workspace: @unchecked Sendable {
        let folder: URL
        /// False for a folder of its own (another run held the link's folder): it never waits for a later attempt.
        let resumable: Bool
        private let lock = NSLock()
        private var descriptor: Int32?

        private init(folder: URL, resumable: Bool, descriptor: Int32) {
            self.folder = folder
            self.resumable = resumable
            self.descriptor = descriptor
        }

        deinit { close(keep: true) }

        static var root: URL {
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Forma/Downloads", isDirectory: true)
        }

        /// The folder of a link at a quality, kept between attempts.
        static func folder(for request: Request) -> URL {
            root.appendingPathComponent(DownloadWorkspace.key(link: request.link, quality: request.quality), isDirectory: true)
        }

        static func open(for request: Request) throws -> Workspace {
            let fm = FileManager.default
            let shared = folder(for: request)
            try fm.createDirectory(at: shared, withIntermediateDirectories: true)
            let workspace: Workspace
            if let fd = Self.lock(shared) {
                workspace = Workspace(folder: shared, resumable: true, descriptor: fd)
            } else {
                let own = root.appendingPathComponent("\(shared.lastPathComponent).\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: own, withIntermediateDirectories: true)
                guard let fd = Self.lock(own) else {
                    try? fm.removeItem(at: own)
                    throw DownloadError(failure: .other, detail: "dossier de travail indisponible (\(own.path))")
                }
                workspace = Workspace(folder: own, resumable: false, descriptor: fd)
            }
            prune()
            return workspace
        }

        /// Removes the folders of the download cache that can go (`DownloadWorkspace.isStale`), unless a run holds
        /// them. Their last change is the newest date of the folder and of its files (a partial file grows).
        static func prune(now: Date = Date()) {
            let fm = FileManager.default
            guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
            func modified(_ url: URL) -> Date { (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast }
            for name in names where !name.hasPrefix(".") {
                let folder = root.appendingPathComponent(name, isDirectory: true)
                let files = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
                let last = files.map { modified(folder.appendingPathComponent($0)) }.reduce(modified(folder), max)
                guard DownloadWorkspace.isStale(name: name, idle: now.timeIntervalSince(last)), let fd = lock(folder) else { continue }
                try? fm.removeItem(at: folder)
                flock(fd, LOCK_UN)
                Darwin.close(fd)
            }
        }

        /// An exclusive lock on `<folder>/.lock`, or nil when another run holds it.
        static func lock(_ folder: URL) -> Int32? {
            let fd = Darwin.open(folder.appendingPathComponent(".lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            guard fd >= 0 else { return nil }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return fd }
            Darwin.close(fd)
            return nil
        }

        /// True when `url` is a file of this folder (symbolic links resolved).
        func contains(_ url: URL) -> Bool {
            DownloadWorkspace.contains(folder: folder.resolvingSymlinksInPath().path, path: url.resolvingSymlinksInPath().path)
        }

        /// Releases the folder. `keep`: leave it (and its partial files) for the next attempt, after a stop or a
        /// failure; otherwise, and always for a folder of its own, it goes.
        func close(keep: Bool) {
            let fd: Int32? = lock.withLock { let d = descriptor; descriptor = nil; return d }
            guard let fd else { return }
            if !keep || !resumable { try? FileManager.default.removeItem(at: folder) }
            flock(fd, LOCK_UN)
            Darwin.close(fd)
        }
    }

    /// Downloads one link into its folder. `estimate`: expected bytes (for one progress bar over the video and audio
    /// streams).
    static func download(_ request: Request, in workspace: Workspace, binary: YtDlpBinary, estimate: Int64?,
                         onProgress: @escaping @Sendable (Progress) -> Void) async throws -> Outcome {
        let fm = FileManager.default
        let folder = workspace.folder
        // Subtitles of an earlier attempt go: this run fetches its own, in the format asked now.
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where DownloadWorkspace.isSubtitle(name) {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
        let args = YtDlpArguments.download(request.link, quality: request.quality, av1: YtDlp.av1Playable, folder: folder.path,
                                           subtitleLanguage: request.subtitleLanguage, subtitleFormat: request.subtitleFormat,
                                           jsRuntime: await YtDlp.jsRuntime(for: binary), ffmpeg: YtDlp.ffmpeg, cacheDir: YtDlp.cacheFolder.path)
        let tracker = StreamTracker(estimate: estimate)
        onProgress(Progress(stage: .downloading, fraction: nil, label: "Préparation…"))
        let r = try await ProcessRunner.run(binary.path, args, timeout: 24 * 3600) { line in
            guard let event = YtDlpProgressParser.parse(line) else { return }
            if let p = tracker.handle(event) { onProgress(p) }
        }
        try Task.checkCancellation()
        guard r.status == 0 else { throw DownloadError.from(stderr: r.stderr, binary: binary, reading: false) }
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        // The file yt-dlp reports, as long as it is in the download's folder; else `video.<ext>` there. Never a file
        // anywhere else.
        var file: URL?
        if let path = tracker.finalFile {
            let reported = URL(fileURLWithPath: path)
            if workspace.contains(reported), fm.fileExists(atPath: reported.path) { file = reported }
        }
        if file == nil, let name = DownloadWorkspace.result(in: names) { file = folder.appendingPathComponent(name) }
        guard let file else { throw DownloadError(failure: .other, detail: "yt-dlp n'a pas indiqué le fichier écrit") }
        let subtitles = request.subtitleLanguage == nil ? []
            : DownloadWorkspace.subtitles(in: names, format: request.subtitleFormat).map { folder.appendingPathComponent($0) }
        return Outcome(file: file, subtitles: subtitles)
    }

    /// Moves the finished file out of its download folder into `folder`, as `base.<ext>` or the next free name. The
    /// final rename refuses to replace a file (`RENAME_EXCL`), so nothing already there is ever overwritten. On
    /// another volume, the file is first copied next to its destination under a hidden name: a half-copied file never
    /// carries the real name.
    static func place(_ file: URL, in folder: URL, base: String) throws -> URL {
        let fm = FileManager.default
        let ext = file.pathExtension
        let staging = folder.appendingPathComponent(".forma-\(UUID().uuidString).\(ext)")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.moveItem(at: file, to: staging)
        } catch {
            try? fm.removeItem(at: staging)
            throw DownloadError(failure: .other, detail: "impossible d'enregistrer dans « \(folder.lastPathComponent) » : \(error.localizedDescription)")
        }
        var reserved = Set<String>()
        while true {
            let name = ToolNaming.unique(base, ext: ext, reserved: reserved) { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
            let destination = folder.appendingPathComponent(name)
            if renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
            let code = errno
            if code == EEXIST, reserved.count < 1000 {
                reserved.insert(name.lowercased())   // appeared meanwhile: the next free name
                continue
            }
            if code == ENOTSUP || code == EINVAL, !fm.fileExists(atPath: destination.path) {
                // A volume without exclusive renames: checked just before.
                if (try? fm.moveItem(at: staging, to: destination)) != nil { return destination }
            }
            // Back into the download folder, for the next attempt.
            if (try? fm.moveItem(at: staging, to: file)) == nil { try? fm.removeItem(at: staging) }
            throw DownloadError(failure: .other, detail: "impossible de nommer « \(name) » : \(String(cString: strerror(code)))")
        }
    }

    /// Follows the streams of one download (video, then audio) to give one progress over both.
    private final class StreamTracker: @unchecked Sendable {
        private let lock = NSLock()
        private let estimate: Int64?
        private var completed: Int64 = 0
        private var current: Int64 = 0
        private var currentTotal: Int64?
        private(set) var finalFile: String?
        /// yt-dlp prints a progress line per chunk: at most ten a second reach the window (and the main thread).
        private var gate = ProgressGate()

        init(estimate: Int64?) { self.estimate = estimate }

        func handle(_ event: YtDlpEvent) -> Progress? {
            lock.withLock {
                switch event {
                case .progress(let downloaded, let total, let speed, let eta, let finished):
                    current = downloaded
                    currentTotal = total
                    if finished {
                        completed += total ?? downloaded
                        current = 0
                    }
                    guard gate.allows(final: finished) else { return nil }
                    let done = completed + current
                    let whole = max(estimate ?? 0, completed + (currentTotal ?? 0), done)
                    let fraction = whole > 0 ? min(0.99, Double(done) / Double(whole)) : nil
                    var label = "Téléchargement…"
                    if let speed, speed > 0 { label = "\(Int64(speed).formattedBytes)/s" + (eta.map { " · \(Self.time($0))" } ?? "") }
                    return Progress(stage: .downloading, fraction: fraction, speed: speed, eta: eta, label: label)
                case .postprocess(let name, let started):
                    guard started else { return nil }
                    return Progress(stage: .converting, fraction: nil, label: YtDlpProgressParser.label(postprocessor: name))
                case .file(let path):
                    finalFile = path
                    return nil
                }
            }
        }

        static func time(_ seconds: Int) -> String {
            seconds >= 3600 ? "\(seconds / 3600) h \(seconds % 3600 / 60) min"
                : seconds >= 60 ? "\(seconds / 60) min \(seconds % 60) s" : "\(seconds) s"
        }
    }

    // MARK: QuickTime

    /// What a downloaded file needs so that QuickTime plays it: nothing, a new container, or a new encoding of the
    /// streams it cannot play.
    enum Compatibility: Equatable { case playable, remux, reencode }

    /// Codecs of a file's streams, read by ffprobe (AVFoundation cannot open WebM or MKV). Cover pictures are left out.
    struct Streams: Equatable {
        var video: [String]
        var audio: [String]
    }

    static func streams(of file: URL) async -> Streams? {
        guard let ffprobe = Tool.ffprobe.path,
              let r = try? await ProcessRunner.run(ffprobe, ["-v", "error", "-show_entries",
                                                             "stream=codec_type,codec_name:stream_disposition=attached_pic",
                                                             "-of", "json", file.path], timeout: 120),
              r.status == 0,
              let o = try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any],
              let list = o["streams"] as? [[String: Any]] else { return nil }
        var s = Streams(video: [], audio: [])
        for st in list {
            let name = (st["codec_name"] as? String ?? "").lowercased()
            let cover = ((st["disposition"] as? [String: Any])?["attached_pic"] as? NSNumber)?.intValue == 1
            switch st["codec_type"] as? String {
            case "video" where !cover: s.video.append(name)
            case "audio": s.audio.append(name)
            default: break
            }
        }
        return s
    }

    static let playableVideoCodecs: Set<String> = ["h264", "hevc"]
    static let playableAudioCodecs: Set<String> = ["aac", "mp3", "alac", "ac3", "eac3"]

    static func compatibility(_ streams: Streams?, ext: String) -> Compatibility {
        let mp4Family = ["mp4", "m4a", "mov"].contains(ext.lowercased())
        guard let streams else { return mp4Family ? .playable : .reencode }   // no ffprobe: trust the container
        let video = playableVideoCodecs.union(YtDlp.av1Playable ? ["av1"] : [])
        guard streams.video.allSatisfy(video.contains), streams.audio.allSatisfy(playableAudioCodecs.contains) else { return .reencode }
        return mp4Family ? .playable : .remux
    }

    /// Makes `file` playable by QuickTime when it is not (container or codecs), with ffmpeg: streams QuickTime plays
    /// are copied, the others encoded (HEVC with VideoToolbox, AAC). Works only inside the download's folder: the file
    /// replaced is the download itself, never a file of the user's. Returns the file to keep.
    static func ensurePlayable(_ file: URL, in workspace: Workspace, onProgress: @escaping @Sendable (Progress) -> Void) async throws -> URL {
        guard workspace.contains(file) else { throw DownloadError(failure: .other, detail: "fichier inattendu : \(file.path)") }
        let info = await streams(of: file)
        let need = compatibility(info, ext: file.pathExtension)
        guard need != .playable, let info, let ffmpeg = YtDlp.ffmpeg else { return file }
        let audioOnly = info.video.isEmpty
        let ext = audioOnly ? "m4a" : "mp4"
        let fm = FileManager.default
        let temp = workspace.folder.appendingPathComponent(".forma-\(UUID().uuidString).\(ext)")
        // A stop, a time-out or a failure leaves no hidden half-converted file behind.
        var converted = false
        defer { if !converted { try? fm.removeItem(at: temp) } }
        var args = ["-hide_banner", "-nostdin", "-y", "-i", file.path, "-map", "0:v:0?", "-map", "0:a:0?"]
        let videoOK = info.video.allSatisfy(playableVideoCodecs.union(YtDlp.av1Playable ? ["av1"] : []).contains)
        let audioOK = info.audio.allSatisfy(playableAudioCodecs.contains)
        onProgress(Progress(stage: .converting, fraction: nil, label: need == .remux ? "Mise au format QuickTime…" : "Conversion pour QuickTime…"))
        if !audioOnly {
            args += videoOK ? ["-c:v", "copy"] : ["-c:v", "hevc_videotoolbox", "-q:v", "65"]
            if !videoOK || info.video.first == "hevc" { args += ["-tag:v", "hvc1"] }
        }
        args += audioOK ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "192k"]
        args += ["-movflags", "+faststart", temp.path]
        let r = try await ProcessRunner.run(ffmpeg, args, timeout: 24 * 3600)
        try Task.checkCancellation()
        guard r.status == 0 else {
            let lines = r.stderr.split(whereSeparator: \.isNewline).map(String.init)
            let last = lines.last { $0.localizedCaseInsensitiveContains("error") && !$0.hasPrefix("Conversion failed") } ?? lines.last ?? ""
            throw DownloadError(failure: .other, detail: "conversion pour QuickTime impossible (\(last.prefix(160)))")
        }
        // `video.mp4` in the download's folder: the source itself when the name is the same, or what an earlier
        // attempt left there.
        let out = workspace.folder.appendingPathComponent("\(DownloadWorkspace.stem).\(ext)")
        let replacesSource = out.resolvingSymlinksInPath().path == file.resolvingSymlinksInPath().path
        if fm.fileExists(atPath: out.path) { try fm.removeItem(at: out) }
        try fm.moveItem(at: temp, to: out)
        converted = true
        if !replacesSource { try? fm.removeItem(at: file) }
        return out
    }
}
