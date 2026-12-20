import Foundation
import CryptoKit

// Pure parts of « Télécharger une vidéo » (shared with the extensions and the tests). The engine that runs yt-dlp is
// Engines/Downloader.swift; the window is in Tools/VideoDownload/.

// MARK: - Quality

/// Quality asked for a link. A height is a ceiling: the best format at or under it (the nearest above when the site
/// has nothing that small).
enum DownloadQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case best, p2160, p1440, p1080, p720, p480, p360, audioOnly
    var id: String { rawValue }

    var height: Int? {
        switch self {
        case .best, .audioOnly: nil
        case .p2160: 2160
        case .p1440: 1440
        case .p1080: 1080
        case .p720: 720
        case .p480: 480
        case .p360: 360
        }
    }

    var label: String {
        switch self {
        case .best: "Meilleure"
        case .p2160: "2160p (4K)"
        case .p1440: "1440p"
        case .p1080: "1080p"
        case .p720: "720p"
        case .p480: "480p"
        case .p360: "360p"
        case .audioOnly: "Audio seul"
        }
    }

    var shortLabel: String {
        switch self {
        case .best: "Meilleure"
        case .audioOnly: "Audio"
        default: "\(height!)p"
        }
    }

    /// CLI spellings: `best`, `meilleure`, `2160`, `4k`, `1080p`, `720`, `audio`…
    init?(cli: String) {
        let s = cli.lowercased().folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "p", with: "")
        switch s {
        case "best", "meilleure", "max": self = .best
        case "2160", "4k", "uhd": self = .p2160
        case "1440", "2k", "qhd": self = .p1440
        case "1080", "hd", "fullhd": self = .p1080
        case "720": self = .p720
        case "480": self = .p480
        case "360": self = .p360
        case "audio", "audioonly", "son", "m4a": self = .audioOnly
        default: return nil
        }
    }
}

// MARK: - yt-dlp arguments

enum YtDlpArguments {
    static let progressPrefix = "FORMA-DL "
    static let postprocessPrefix = "FORMA-PP "
    static let filePrefix = "FORMA-FILE "

    /// Video codecs QuickTime and AVFoundation play. AV1 only where the Mac decodes it in hardware (M3 and later).
    static func playableVideoCodecs(av1: Bool) -> String { av1 ? "^(avc1|av01|hvc1|hev1)" : "^(avc1|hvc1|hev1)" }

    /// `-f` and `-S` for a quality (§7.5 of the plan): playable video + AAC audio merged into MP4, by height, H.264
    /// preferred at equal height; then a single playable file; then anything (converted afterwards).
    static func formatSelection(_ quality: DownloadQuality, av1: Bool) -> [String] {
        if quality == .audioOnly {
            return ["-f", "ba[acodec^=mp4a]/ba/b", "-x", "--audio-format", "m4a"]
        }
        let v = playableVideoCodecs(av1: av1)
        let format = "bv*[vcodec~='\(v)']+ba[acodec^=mp4a]/b[vcodec~='\(v)'][acodec^=mp4a]/bv*+ba/b"
        let sort = quality.height.map { "res:\($0),vcodec:h264,acodec:m4a" } ?? "res,vcodec:h264,acodec:m4a"
        return ["-f", format, "-S", sort, "--merge-output-format", "mp4"]
    }

    /// `%` starts a field in yt-dlp's output template: a literal one is doubled.
    static func templateEscaped(_ name: String) -> String { name.replacingOccurrences(of: "%", with: "%%") }

    /// Common options: no playlist expansion, no colours, the JavaScript engine (YouTube needs one for all its
    /// formats), ffmpeg for the merge.
    static func common(jsRuntime: (name: String, path: String)?, ffmpeg: String?, cacheDir: String? = nil) -> [String] {
        var a = ["--ignore-config", "--no-playlist", "--color", "never"]
        if let js = jsRuntime { a += ["--js-runtimes", "\(js.name):\(js.path)"] }
        if let ffmpeg { a += ["--ffmpeg-location", ffmpeg] }
        // yt-dlp's own cache (site scripts) stays in Forma's cache folder, not in ~/.cache.
        if let cacheDir { a += ["--cache-dir", cacheDir] }
        return a
    }

    /// True when yt-dlp's `--help` lists `--js-runtimes` (versions from late 2025 on).
    static func helpListsJSRuntimes(_ help: String) -> Bool {
        help.range(of: #"(^|\s)--js-runtimes(\s|$)"#, options: .regularExpression) != nil
    }

    /// Reads a link without downloading (title, formats, subtitles).
    static func probe(_ link: String, jsRuntime: (name: String, path: String)?, ffmpeg: String?, cacheDir: String? = nil) -> [String] {
        common(jsRuntime: jsRuntime, ffmpeg: ffmpeg, cacheDir: cacheDir) + ["-J", "--", link]
    }

    /// Downloads one link into its own folder (see `DownloadWorkspace`), as `video.<ext>` beside its partial files and
    /// subtitles. yt-dlp writes nowhere else: Forma moves the finished file out itself. The folder is kept between
    /// attempts, so a stopped download picks up where it was.
    static func download(_ link: String, quality: DownloadQuality, av1: Bool, folder: String,
                         subtitleLanguage: String?, subtitleFormat: String = "srt",
                         jsRuntime: (name: String, path: String)?, ffmpeg: String?, cacheDir: String? = nil) -> [String] {
        var a = common(jsRuntime: jsRuntime, ffmpeg: ffmpeg, cacheDir: cacheDir)
        a += formatSelection(quality, av1: av1)
        a += ["-P", "home:\(folder)", "-o", "\(templateEscaped(DownloadWorkspace.stem)).%(ext)s",
              "--continue", "--no-mtime", "--newline", "--progress",
              "--progress-template", "download:\(progressPrefix)%(progress)j",
              "--progress-template", "postprocess:\(postprocessPrefix)%(progress.status)s %(progress.postprocessor)s",
              "--print", "after_move:\(filePrefix)%(filepath)s"]
        if let lang = subtitleLanguage {
            a += ["--write-subs", "--sub-langs", lang, "--sub-format", "srt/vtt/best", "--convert-subs", subtitleFormat]
        }
        a += ["--", link]
        return a
    }
}

// MARK: - Progress lines

enum YtDlpEvent: Equatable, Sendable {
    /// A stream being downloaded: bytes so far, expected total (exact or estimated), speed in B/s, seconds left.
    case progress(downloaded: Int64, total: Int64?, speed: Double?, eta: Int?, finished: Bool)
    /// A post-processing step started or finished ("Merger", "FixupM4a", "SubtitlesConvertor"…).
    case postprocess(name: String, started: Bool)
    /// The final file, once moved into place.
    case file(String)
}

enum YtDlpProgressParser {
    static func parse(_ line: String) -> YtDlpEvent? {
        if line.hasPrefix(YtDlpArguments.progressPrefix) {
            let json = Data(line.dropFirst(YtDlpArguments.progressPrefix.count).utf8)
            guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
            func int(_ k: String) -> Int64? { (o[k] as? NSNumber).map { $0.int64Value } }
            let total = int("total_bytes") ?? int("total_bytes_estimate")
            return .progress(downloaded: int("downloaded_bytes") ?? 0, total: total,
                             speed: (o["speed"] as? NSNumber)?.doubleValue, eta: (o["eta"] as? NSNumber)?.intValue,
                             finished: (o["status"] as? String) == "finished")
        }
        if line.hasPrefix(YtDlpArguments.postprocessPrefix) {
            let parts = line.dropFirst(YtDlpArguments.postprocessPrefix.count).split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            return .postprocess(name: parts[1].trimmingCharacters(in: .whitespaces), started: parts[0] == "started")
        }
        if line.hasPrefix(YtDlpArguments.filePrefix) {
            return .file(String(line.dropFirst(YtDlpArguments.filePrefix.count)))
        }
        return nil
    }

    /// What the user sees during a post-processing step.
    static func label(postprocessor name: String) -> String {
        switch name {
        case "Merger": "Assemblage de l'image et du son…"
        case "SubtitlesConvertor", "FFmpegSubtitlesConvertor": "Sous-titres…"
        case "ExtractAudio", "FFmpegExtractAudio": "Extraction du son…"
        case "VideoRemuxer", "VideoConvertor", "FFmpegVideoRemuxer", "FFmpegVideoConvertor": "Conversion…"
        default: "Finalisation…"
        }
    }
}

// MARK: - Progress rate

/// Lets progress through at most once every `interval` seconds, plus the last step. A fast download reads thousands of
/// chunks a second (the transcription model is 574 MB): one update to the main thread for each would flood it.
struct ProgressGate: Sendable {
    let interval: TimeInterval
    private var last: Date?

    init(interval: TimeInterval = 0.1) { self.interval = interval }

    /// True when an update at `now` goes through. `final`: the last step, always let through.
    mutating func allows(at now: Date = Date(), final: Bool = false) -> Bool {
        if !final, let last, now.timeIntervalSince(last) < interval { return false }
        last = now
        return true
    }
}

// MARK: - Errors

/// Why a download failed, read from yt-dlp's messages, in French.
enum DownloadFailure: String, Equatable, Sendable {
    case privateVideo, region, members, removed, rateLimit, botCheck, drm, ageRestricted, unsupported,
         qualityUnavailable, noFormats, outdatedTool, network, notLive, playlist, toolMissing, other

    var message: String {
        switch self {
        case .privateVideo: "Cette vidéo est privée, ou il faut être connecté pour la voir."
        case .region: "Cette vidéo n'est pas proposée dans votre pays."
        case .members: "Cette vidéo est réservée aux membres de la chaîne."
        case .removed: "Cette vidéo n'existe plus : elle a été retirée ou supprimée."
        case .rateLimit: "Le site limite les téléchargements pour l'instant. Réessayez dans quelques minutes."
        case .botCheck: "Le site veut vérifier que vous n'êtes pas un robot. Réessayez plus tard, ou ouvrez la vidéo dans le navigateur."
        case .drm: "Cette vidéo est protégée contre la copie. Forma ne télécharge pas les contenus protégés."
        case .ageRestricted: "Cette vidéo est soumise à une limite d'âge : il faut être connecté pour la voir."
        case .unsupported: "Ce lien ne mène pas à une vidéo que Forma sait télécharger."
        case .qualityUnavailable: "Ce lien ne propose pas cette qualité. Essayez « Meilleure »."
        case .noFormats: "yt-dlp n'a trouvé aucune vidéo à télécharger derrière ce lien."
        case .outdatedTool: "yt-dlp est trop ancien pour ce lien : mettez-le à jour."
        case .network: "Le site ne répond pas. Vérifiez le lien et la connexion à Internet."
        case .notLive: "C'est un direct : il ne se télécharge qu'une fois terminé."
        case .playlist: "C'est une liste de lecture : ajoutez plutôt les liens des vidéos."
        case .toolMissing: "yt-dlp n'est pas installé. Installez-le depuis l'outil Télécharger une vidéo."
        case .other: "Le téléchargement a échoué."
        }
    }

    /// Reads yt-dlp's error output. The DRM check comes first: a protected video is always refused, never worked around.
    static func classify(_ stderr: String) -> DownloadFailure {
        let s = stderr.lowercased()
        func has(_ needles: String...) -> Bool { needles.contains { s.contains($0) } }
        if has("drm protected", "drm-protected", "is drm", "widevine", "playready", "fairplay") { return .drm }
        if has("not a bot", "confirm you're not a bot", "confirm you’re not a bot", "captcha", "bot check") { return .botCheck }
        if has("http error 429", "too many requests", "rate-limit", "rate limit", "ratelimit") { return .rateLimit }
        if has("members-only", "members only", "join this channel", "channel membership") { return .members }
        if has("confirm your age", "age-restricted", "age restricted", "inappropriate for some users") { return .ageRestricted }
        if has("private video", "this video is private", "sign in if you've been granted", "login required",
               "requires authentication", "you need to log in", "account cookies", "use --cookies") { return .privateVideo }
        if has("not available in your country", "geo restrict", "geo-restrict", "not made this video available in your country",
               "available in your region", "blocked it in your country") { return .region }
        if has("live event will begin", "premieres in", "is_upcoming", "this live event", "is currently live", "is live") { return .notLive }
        if has("requested format is not available", "requested format not available") { return .qualityUnavailable }
        if has("video unavailable", "has been removed", "no longer available", "account associated with this video has been terminated",
               "does not exist", "http error 404", "http error 410", "video has been deleted", "this video is unavailable") { return .removed }
        if has("no video formats found") { return .noFormats }
        if has("unsupported url", "no media found", "is not a valid url") { return .unsupported }
        if has("unable to download webpage", "getaddrinfo", "failed to resolve", "name or service not known",
               "network is unreachable", "timed out", "connection reset", "nodename nor servname", "urlopen error",
               "connection refused", "ssl:") { return .network }
        return .other
    }

    /// `classify`, knowing what was asked and how old yt-dlp is.
    /// - `reading`: the link was only read (`-J`), no quality was asked: « format not available » then means yt-dlp
    ///   found nothing to download, not that the quality chosen is missing.
    /// - `outdated`: sites change, and an old yt-dlp fails in ways that say nothing of its age (no formats, HTTP 400 or
    ///   403, errors it cannot explain). The message then says to update it. Errors about the video itself (private,
    ///   removed, protected…) keep theirs.
    static func classify(_ stderr: String, reading: Bool, outdated: Bool) -> DownloadFailure {
        var failure = classify(stderr)
        if reading, failure == .qualityUnavailable { failure = .noFormats }
        if outdated, [.noFormats, .qualityUnavailable, .other].contains(failure) { return .outdatedTool }
        return failure
    }

    /// The last error line of yt-dlp, without its prefix, for the details shown under the French message.
    static func detail(_ stderr: String) -> String {
        let lines = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let line = lines.last { $0.hasPrefix("ERROR:") } ?? lines.last { !$0.isEmpty } ?? ""
        var d = line.hasPrefix("ERROR:") ? String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces) : line
        // "[youtube] abc123: message" → "message"
        if d.hasPrefix("["), let r = d.range(of: ": ") { d = String(d[r.upperBound...]) }
        return String(d.prefix(240))
    }
}

// MARK: - Versions and checksums

/// yt-dlp versions are dates: `2026.12.12`, nightly `2026.12.13.232453`.
struct YtDlpVersion: Comparable, CustomStringConvertible, Sendable {
    let components: [Int]
    let description: String

    init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = t.split(separator: ".").map { Int($0) }
        guard parts.count >= 3, parts.allSatisfy({ $0 != nil }) else { return nil }
        components = parts.map { $0! }
        description = t
    }

    /// The release day (yt-dlp numbers its versions by date), in UTC.
    var releaseDate: Date? {
        guard components.count >= 3, components[0] >= 2000, (1...12).contains(components[1]), (1...31).contains(components[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar.date(from: DateComponents(year: components[0], month: components[1], day: components[2]))
    }

    /// Released more than `days` ago. Sites change often, and an old yt-dlp fails on some of them: the window
    /// suggests an update (no network needed, the version is a date).
    func isOutdated(now: Date = Date(), days: Int = 60) -> Bool {
        guard let date = releaseDate else { return false }
        return now.timeIntervalSince(date) > Double(days) * 86_400
    }

    /// Which yt-dlp to use among `versions` (Forma's copy listed first): the newest. The first wins a tie, and one
    /// that gave no version loses to any that did (a broken copy). nil when the list is empty.
    static func newest(_ versions: [YtDlpVersion?]) -> Int? {
        var best: Int?
        for (i, v) in versions.enumerated() {
            guard let b = best else { best = i; continue }
            if let v, versions[b].map({ v > $0 }) ?? true { best = i }
        }
        return best
    }

    static func < (a: YtDlpVersion, b: YtDlpVersion) -> Bool {
        for (x, y) in zip(a.components, b.components) where x != y { return x < y }
        return a.components.count < b.components.count
    }
    static func == (a: YtDlpVersion, b: YtDlpVersion) -> Bool { a.components == b.components }
}

enum Checksums {
    /// The hash of `file` in a `SHA2-256SUMS` listing ("<hash>  <file>" or "<hash> *<file>" per line).
    static func sha256(for file: String, in listing: String) -> String? {
        for line in listing.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2 else { continue }
            var name = String(parts.last!)
            if name.hasPrefix("*") { name.removeFirst() }
            if name == file, parts[0].count == 64 { return parts[0].lowercased() }
        }
        return nil
    }

    /// SHA-256 of a file, read 4 MB at a time.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Links, names, sites

enum DownloadLinks {
    /// Web links in pasted text: one per line, or anywhere in the text. `youtube.com/watch?v=…` without a scheme is
    /// taken too. Duplicates are dropped, order kept.
    static func extract(_ text: String) -> [String] {
        var found: [String] = []
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let range = NSRange(line.startIndex..., in: line)
            var inLine: [String] = []
            detector?.enumerateMatches(in: line, range: range) { m, _, _ in
                guard let url = m?.url, let scheme = url.scheme?.lowercased() else { return }
                if scheme == "http" || scheme == "https" { inLine.append(url.absoluteString) }
            }
            if inLine.isEmpty, !line.contains(" "), line.contains("."), let url = URL(string: "https://" + line), url.host?.contains(".") == true {
                inLine.append(url.absoluteString)
            }
            found += inLine
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0).inserted }
    }

    /// Site of a link, for the row's symbol: "youtube", "x", "instagram"… or nil.
    static func site(_ link: String) -> String? {
        guard let host = URL(string: link)?.host?.lowercased() else { return nil }
        let table: [(String, [String])] = [
            ("youtube", ["youtube.com", "youtu.be"]), ("x", ["x.com", "twitter.com"]), ("instagram", ["instagram.com"]),
            ("tiktok", ["tiktok.com"]), ("vimeo", ["vimeo.com"]), ("facebook", ["facebook.com", "fb.watch"]),
            ("dailymotion", ["dailymotion.com", "dai.ly"]), ("twitch", ["twitch.tv"]), ("soundcloud", ["soundcloud.com"]),
            ("reddit", ["reddit.com", "redd.it"]),
        ]
        return table.first { $0.1.contains { host == $0 || host.hasSuffix("." + $0) } }?.0
    }

    /// SF Symbol standing in for a site's logo (Forma shows no third-party logos).
    static func symbol(site: String?) -> String {
        switch site {
        case "youtube": "play.rectangle.fill"
        case "x": "bird"
        case "instagram": "camera"
        case "tiktok": "music.note"
        case "vimeo": "play.square"
        case "facebook": "person.2"
        case "dailymotion": "play.circle"
        case "twitch": "gamecontroller"
        case "soundcloud": "waveform"
        case "reddit": "bubble.left.and.bubble.right"
        default: "globe"
        }
    }
}

// MARK: - Workspace

/// Each download works in a folder of its own, in Forma's caches: yt-dlp writes there and nowhere else, so a file of
/// the user's with the same title can never be taken for the download (« already downloaded »), converted or deleted.
/// The finished file is then moved to the destination under a free name. The folder stays after a stop or a failure,
/// so that the next attempt resumes, and goes once the link is done.
enum DownloadWorkspace {
    /// Every file of a download is named after this in its folder: `video.mp4`, `video.fr.srt`, `video.f137.mp4.part`.
    static let stem = "video"

    /// Name of the folder of a link at a quality: the SHA-256 of both, in full. Two links of one site, or one link at
    /// two qualities, never share a folder (the first name kept only about 36 bytes of the link, and no quality).
    static func key(link: String, quality: DownloadQuality) -> String {
        SHA256.hash(data: Data("\(link)\n\(quality.rawValue)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static let hexDigits = Set("0123456789abcdef")

    /// Whether a folder left in Forma's download cache can go, `idle` seconds after its last change. A folder named
    /// after a key waits 30 days for its download to be resumed. Any other folder (an old name from before the
    /// SHA-256 keys, whose partial files the new names cannot resume; the folder of its own of a run that ended
    /// without cleaning up) goes after an hour without change. A folder a run holds is skipped by the caller.
    static func isStale(name: String, idle: TimeInterval) -> Bool {
        let isKey = name.count == 64 && name.allSatisfy(hexDigits.contains)
        return idle > (isKey ? 30 * 86_400 : 3_600)
    }

    /// Containers a download can end in, the most likely first.
    static let mediaExtensions = ["mp4", "m4a", "mov", "m4v", "mkv", "webm", "mp3", "aac", "opus", "ogg", "oga", "flac",
                                  "wav", "flv", "3gp", "avi", "ts"]
    static let subtitleExtensions: Set<String> = ["srt", "vtt", "ass", "ssa", "ttml", "srv1", "srv2", "srv3", "json3", "lrc", "sbv"]

    private static func parts(_ name: String) -> [Substring] { name.split(separator: ".", omittingEmptySubsequences: false) }

    /// The finished download among the names in its folder: `video.<container>`, exactly. Partial files (`.part`,
    /// `.ytdl`), streams waiting to be merged (`video.f137.mp4`), subtitles and Forma's own files (`.lock`, `.forma-…`)
    /// are not it.
    static func result(in names: [String]) -> String? {
        let found = names.filter { name in
            let p = parts(name)
            return p.count == 2 && p[0] == stem && mediaExtensions.contains(p[1].lowercased())
        }
        return found.min { a, b in
            (mediaExtensions.firstIndex(of: String(parts(a)[1]).lowercased()) ?? .max)
                < (mediaExtensions.firstIndex(of: String(parts(b)[1]).lowercased()) ?? .max)
        }
    }

    /// A subtitle file of the download: `video.<langue>.<format>`.
    static func isSubtitle(_ name: String) -> Bool {
        let p = parts(name)
        return p.count >= 3 && p[0] == stem && !p[1].isEmpty && subtitleExtensions.contains(p[p.count - 1].lowercased())
    }

    /// The site's subtitles saved in the folder, in `format` (`video.fr.srt`).
    static func subtitles(in names: [String], format: String) -> [String] {
        names.filter { isSubtitle($0) && parts($0).last?.lowercased() == format.lowercased() }.sorted()
    }

    /// True when `path` is inside `folder`: a path that yt-dlp reports is only used there. Both are standardized
    /// (`..`, `/private`), so a path that climbs out is not inside.
    static func contains(folder: String, path: String) -> Bool {
        let f = (folder as NSString).standardizingPath, p = (path as NSString).standardizingPath
        return p.hasPrefix(f.hasSuffix("/") ? f : f + "/")
    }
}

enum DownloadNaming {
    /// A base name free in the destination for every extension the download writes there (the video, and its
    /// transcript): `Titre`, else `Titre 2`, `Titre 3`… The video and its transcript keep one name, and no file
    /// already there is replaced. `taken` gets a file name.
    static func freeBase(_ base: String, exts: [String], taken: (String) -> Bool) -> String {
        var candidate = base
        var n = 2
        while exts.contains(where: { taken($0.isEmpty ? candidate : "\(candidate).\($0)") }) {
            candidate = "\(base) \(n)"
            n += 1
        }
        return candidate
    }

    /// A file name from a video's title: no path separators or control characters, no leading dot, spaces
    /// collapsed, at most 180 bytes (room for ` 2`, `.en.srt`…). "Vidéo" when nothing is left.
    static func base(title: String?) -> String {
        var s = (title ?? "")
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: " -")
            .replacingOccurrences(of: "｜", with: "|")
            .unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(String.init).joined()
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        while s.utf8.count > 180 { s.removeLast() }
        s = s.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Vidéo" : s
    }
}

// MARK: - Probe (yt-dlp -J)

/// What `yt-dlp -J` says about a link, reduced to what Forma shows and estimates.
struct VideoProbe: Equatable, Sendable {
    struct Format: Equatable, Sendable {
        var id: String
        var vcodec: String?
        var acodec: String?
        var height: Int?
        var size: Int64?
        /// Total bitrate in kb/s (for the estimate when the size is unknown).
        var tbr: Double?
        var hasDRM = false

        var hasVideo: Bool { vcodec.map { $0 != "none" } ?? (height != nil) }
        var hasAudio: Bool { acodec.map { $0 != "none" } ?? false }
    }

    var title: String?
    var duration: Double?
    var site: String?
    var language: String?
    var isLive = false
    var isPlaylist = false
    var formats: [Format] = []
    /// Languages of the site's own subtitles (not automatic captions).
    var subtitleLanguages: [String] = []

    var allProtected: Bool { !formats.isEmpty && formats.allSatisfy(\.hasDRM) }
    var maxHeight: Int? { formats.compactMap(\.height).max() }

    init(title: String? = nil, duration: Double? = nil, formats: [Format] = []) {
        self.title = title
        self.duration = duration
        self.formats = formats
    }

    init(json: Data) throws {
        guard let o = try JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw CocoaError(.coderReadCorrupt)
        }
        title = o["title"] as? String ?? o["fulltitle"] as? String
        duration = (o["duration"] as? NSNumber)?.doubleValue
        site = (o["extractor_key"] as? String)?.lowercased()
        language = o["language"] as? String
        isLive = (o["is_live"] as? Bool) == true || (o["live_status"] as? String) == "is_upcoming"
        isPlaylist = (o["_type"] as? String) == "playlist"
        subtitleLanguages = ((o["subtitles"] as? [String: Any]) ?? [:]).keys.filter { $0 != "live_chat" }.sorted()
        formats = ((o["formats"] as? [[String: Any]]) ?? []).map { f in
            Format(id: f["format_id"] as? String ?? "",
                   vcodec: f["vcodec"] as? String, acodec: f["acodec"] as? String,
                   height: (f["height"] as? NSNumber)?.intValue,
                   size: ((f["filesize"] as? NSNumber) ?? (f["filesize_approx"] as? NSNumber))?.int64Value,
                   tbr: (f["tbr"] as? NSNumber)?.doubleValue,
                   hasDRM: (f["has_drm"] as? Bool) == true || (f["has_drm"] as? String) == "maybe")
        }
    }

    // MARK: Estimate

    /// The formats yt-dlp will most likely pick for `quality` (a local copy of `YtDlpArguments.formatSelection`).
    func pick(_ quality: DownloadQuality, av1: Bool) -> (video: Format?, audio: Format?) {
        let usable = formats.filter { !$0.hasDRM && !$0.id.isEmpty }
        let audios = usable.filter { !$0.hasVideo && $0.hasAudio }
        func audioRank(_ f: Format) -> (Int, Double) { ((f.acodec ?? "").hasPrefix("mp4a") ? 1 : 0, f.tbr ?? 0) }
        let bestAudio = audios.max { audioRank($0) < audioRank($1) }
        if quality == .audioOnly { return (nil, bestAudio ?? usable.filter(\.hasAudio).max { ($0.tbr ?? 0) < ($1.tbr ?? 0) }) }

        let prefixes = av1 ? ["avc1", "hvc1", "hev1", "av01"] : ["avc1", "hvc1", "hev1"]
        func playable(_ f: Format) -> Bool { prefixes.contains { (f.vcodec ?? "").hasPrefix($0) } }
        func codecRank(_ f: Format) -> Int {
            let c = f.vcodec ?? ""
            return c.hasPrefix("avc1") ? 3 : (c.hasPrefix("hvc1") || c.hasPrefix("hev1")) ? 2 : c.hasPrefix("av01") ? 1 : 0
        }
        func choose(_ list: [Format]) -> Format? {
            guard !list.isEmpty else { return nil }
            let heights = Set(list.compactMap(\.height))
            var target: Int?
            if let h = quality.height {
                target = heights.filter { $0 <= h }.max() ?? heights.min()
            } else {
                target = heights.max()
            }
            let same = list.filter { $0.height == target }
            return (same.isEmpty ? list : same).max { (codecRank($0), $0.tbr ?? 0) < (codecRank($1), $1.tbr ?? 0) }
        }
        // Same order as the selector: `bv*` (any format with video, with or without sound) + an AAC track, then a
        // playable format with AAC, then anything.
        let withVideo = usable.filter(\.hasVideo)
        let combined = withVideo.filter(\.hasAudio)
        let aac = audios.filter { ($0.acodec ?? "").hasPrefix("mp4a") }.max { ($0.tbr ?? 0) < ($1.tbr ?? 0) }
        if let a = aac, let v = choose(withVideo.filter(playable)) { return (v, v.hasAudio ? nil : a) }
        if let c = choose(combined.filter { playable($0) && ($0.acodec ?? "").hasPrefix("mp4a") }) { return (c, nil) }
        if let v = choose(withVideo), let a = bestAudio { return (v, v.hasAudio ? nil : a) }
        return (choose(combined), nil)
    }

    /// Estimated size of the download for `quality`, in bytes.
    func estimatedSize(_ quality: DownloadQuality, av1: Bool) -> Int64? {
        let (v, a) = pick(quality, av1: av1)
        guard v != nil || a != nil else { return nil }
        func size(_ f: Format?) -> Int64? {
            guard let f else { return 0 }
            if let s = f.size { return s }
            if let tbr = f.tbr, let d = duration { return Int64(tbr * 1000 / 8 * d) }
            return nil
        }
        guard let sv = size(v), let sa = size(a) else { return nil }
        return sv + sa
    }

    /// The height that `quality` will give (for the row: « 1080p »).
    func resultHeight(_ quality: DownloadQuality, av1: Bool) -> Int? { pick(quality, av1: av1).video?.height }

    /// The language of the site's subtitles to fetch: the video's own language, else the Mac's, else the only one.
    func subtitleLanguage(preferred: [String]) -> String? {
        guard !subtitleLanguages.isEmpty else { return nil }
        func base(_ code: String) -> String { String(code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "").lowercased() }
        for want in ([language].compactMap { $0 } + preferred).map(base) {
            if let exact = subtitleLanguages.first(where: { $0.lowercased() == want }) { return exact }
            if let near = subtitleLanguages.first(where: { base($0) == want }) { return near }
        }
        return subtitleLanguages.count == 1 ? subtitleLanguages[0] : nil
    }
}
