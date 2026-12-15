import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox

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

    /// The newest yt-dlp on this Mac (Forma's copy wins a tie). nil when there is none.
    static func locate() async -> YtDlpBinary? {
        var best: YtDlpBinary?
        for (path, source) in candidates() {
            let v = await version(at: path)
            guard v != nil || source == .managed else { continue }
            let b = YtDlpBinary(path: path, version: v, source: source)
            if let current = best {
                if let v, let cv = current.version, v > cv { best = b }
            } else {
                best = b
            }
        }
        return best
    }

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

    static func from(stderr: String) -> DownloadError {
        DownloadError(failure: DownloadFailure.classify(stderr), detail: DownloadFailure.detail(stderr))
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
        let args = YtDlpArguments.probe(link, jsRuntime: YtDlp.jsRuntime(), ffmpeg: YtDlp.ffmpeg, cacheDir: YtDlp.cacheFolder.path)
        let r = try await ProcessRunner.run(binary.path, args, timeout: 180)
        try Task.checkCancellation()
        guard r.status == 0 else { throw DownloadError.from(stderr: r.stderr) }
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
        var folder: URL
        /// File name without extension (from the title, already free in `folder`).
        var base: String
        /// Language of the site's subtitles to save beside the video (nil: none).
        var subtitleLanguage: String?
        var subtitleFormat = "srt"
    }

    struct Outcome: Sendable {
        var file: URL
        var subtitles: [URL]
    }

    /// Partial files of a link wait here between attempts (a stop, a lost connection), then go.
    static func tempFolder(for request: Request) -> URL {
        let key = Data("\(request.link)|\(request.quality.rawValue)".utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-").prefix(48)
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Forma/Downloads/\(key)", isDirectory: true)
    }

    /// Downloads one link. `estimate`: expected bytes (for one progress bar over the video and audio streams).
    static func download(_ request: Request, binary: YtDlpBinary, estimate: Int64?,
                         onProgress: @escaping @Sendable (Progress) -> Void) async throws -> Outcome {
        let temp = tempFolder(for: request)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: request.folder, withIntermediateDirectories: true)
        let args = YtDlpArguments.download(request.link, quality: request.quality, av1: YtDlp.av1Playable, base: request.base,
                                           folder: request.folder.path, tempFolder: temp.path,
                                           subtitleLanguage: request.subtitleLanguage, subtitleFormat: request.subtitleFormat,
                                           jsRuntime: YtDlp.jsRuntime(), ffmpeg: YtDlp.ffmpeg, cacheDir: YtDlp.cacheFolder.path)
        let tracker = StreamTracker(estimate: estimate)
        let started = Date()
        onProgress(Progress(stage: .downloading, fraction: nil, label: "Préparation…"))
        let r = try await ProcessRunner.run(binary.path, args, timeout: 24 * 3600) { line in
            guard let event = YtDlpProgressParser.parse(line) else { return }
            if let p = tracker.handle(event) { onProgress(p) }
        }
        try Task.checkCancellation()
        guard r.status == 0 else { throw DownloadError.from(stderr: r.stderr) }
        guard let path = tracker.finalFile ?? findFile(base: request.base, in: request.folder, since: started) else {
            throw DownloadError(failure: .other, detail: "yt-dlp n'a pas indiqué le fichier écrit")
        }
        try? FileManager.default.removeItem(at: temp)
        let file = URL(fileURLWithPath: path)
        let subs = subtitleFiles(base: request.base, in: request.folder, since: started, excluding: file)
        return Outcome(file: file, subtitles: subs)
    }

    private static func findFile(base: String, in folder: URL, since: Date) -> String? {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.first {
            $0.deletingPathExtension().lastPathComponent == base && ["mp4", "m4a", "mov", "webm", "mkv"].contains($0.pathExtension.lowercased())
        }?.path
    }

    /// `<base>.<lang>.srt` / `.vtt` written by this run.
    private static func subtitleFiles(base: String, in folder: URL, since: Date, excluding: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return items.filter {
            ["srt", "vtt"].contains($0.pathExtension.lowercased()) && $0.lastPathComponent.hasPrefix(base + ".") && $0 != excluding
                && ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) >= since.addingTimeInterval(-2)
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

    /// What a downloaded file needs so that QuickTime plays it: nothing, a new container, or a new encoding.
    enum Compatibility: Equatable { case playable, remux, reencode }

    static func compatibility(of file: URL) async -> Compatibility {
        let asset = AVURLAsset(url: file)
        let ext = file.pathExtension.lowercased()
        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        var codecs: [FourCharCode] = []
        for t in videoTracks + audioTracks {
            for d in (try? await t.load(.formatDescriptions)) ?? [] { codecs.append(CMFormatDescriptionGetMediaSubType(d)) }
        }
        let playableVideo: Set<FourCharCode> = Set([kCMVideoCodecType_H264, kCMVideoCodecType_HEVC, kCMVideoCodecType_HEVCWithAlpha]
            + (YtDlp.av1Playable ? [kCMVideoCodecType_AV1] : []))
        let playableAudio: Set<FourCharCode> = [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
                                                kAudioFormatAppleLossless, kAudioFormatMPEGLayer3, kAudioFormatAC3, kAudioFormatEnhancedAC3]
        let videoOK = videoTracks.isEmpty || codecs.contains(where: playableVideo.contains)
        let audioOK = audioTracks.isEmpty || codecs.contains(where: playableAudio.contains)
        if videoTracks.isEmpty && audioTracks.isEmpty { return ["mp4", "m4a", "mov"].contains(ext) ? .playable : .reencode }
        if videoOK && audioOK {
            let playable = (try? await asset.load(.isPlayable)) ?? false
            return playable && ["mp4", "m4a", "mov"].contains(ext) ? .playable : .remux
        }
        return .reencode
    }

    /// Makes `file` playable by QuickTime when it is not (container or codecs), with ffmpeg. Returns the file to keep.
    static func ensurePlayable(_ file: URL, onProgress: @escaping @Sendable (Progress) -> Void) async throws -> URL {
        let need = await compatibility(of: file)
        guard need != .playable else { return file }
        guard let ffmpeg = YtDlp.ffmpeg else { return file }
        let audioOnly = ((try? await AVURLAsset(url: file).loadTracks(withMediaType: .video)) ?? []).isEmpty
        let out = file.deletingPathExtension().appendingPathExtension(audioOnly ? "m4a" : "mp4")
        let temp = file.deletingLastPathComponent().appendingPathComponent(".forma-\(UUID().uuidString).\(out.pathExtension)")
        var args = ["-hide_banner", "-nostdin", "-y", "-i", file.path, "-map", "0:v:0?", "-map", "0:a:0?"]
        if need == .remux {
            onProgress(Progress(stage: .converting, fraction: nil, label: "Mise au format QuickTime…"))
            args += ["-c", "copy", "-tag:v", "hvc1"]
            // hvc1 is only for HEVC: let ffmpeg keep the right tag otherwise.
            if !(await isHEVC(file)) { args.removeLast(2) }
        } else {
            onProgress(Progress(stage: .converting, fraction: nil, label: "Conversion pour QuickTime…"))
            args += ["-c:v", "hevc_videotoolbox", "-q:v", "65", "-tag:v", "hvc1", "-c:a", "aac", "-b:a", "192k"]
        }
        args += ["-movflags", "+faststart", temp.path]
        let r = try await ProcessRunner.run(ffmpeg, args, timeout: 24 * 3600)
        guard r.status == 0 else {
            try? FileManager.default.removeItem(at: temp)
            throw DownloadError(failure: .other, detail: "conversion pour QuickTime impossible")
        }
        let fm = FileManager.default
        var final = out
        if out != file, fm.fileExists(atPath: out.path) {
            final = out.deletingLastPathComponent().appendingPathComponent(
                ToolNaming.unique(out.deletingPathExtension().lastPathComponent, ext: out.pathExtension) { fm.fileExists(atPath: out.deletingLastPathComponent().appendingPathComponent($0).path) })
        }
        try fm.removeItem(at: file)
        try fm.moveItem(at: temp, to: final)
        return final
    }

    private static func isHEVC(_ file: URL) async -> Bool {
        guard let t = try? await AVURLAsset(url: file).loadTracks(withMediaType: .video).first,
              let d = try? await t.load(.formatDescriptions).first else { return false }
        return CMFormatDescriptionGetMediaSubType(d) == kCMVideoCodecType_HEVC
    }
}
