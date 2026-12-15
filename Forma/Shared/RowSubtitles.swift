import Foundation

// Subtitles of one video in Convertir (« Options de la vidéo » of its row): a file chosen by hand, or the SRT that
// « Transcrire et incruster » wrote in Forma's cache. They take the place of the sidecar file (movie.srt next to
// movie.mp4) that Réglages › Vidéo picks up for every video. Pure parts only (Foundation): the extensions share them.

/// The subtitles attached to one video.
struct SubtitleAttachment: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        /// Chosen by hand: Forma only reads it.
        case file
        /// Written by « Transcrire et incruster » in `SubtitleCache`: Forma deletes it with the row.
        case transcript
    }

    var url: URL
    /// Burned into the picture (with the style of Réglages › Vidéo for SRT and VTT), otherwise a subtitle track.
    var burn: Bool
    var source: Source
    /// How a transcript was made ("Rapide · anglais · 1 min 00 s"), for the row.
    var note: String? = nil

    /// Extensions that can be attached: SRT and VTT, plus ASS and SSA (which keep their own style when burned).
    static let extensions = ["srt", "vtt", "ass", "ssa"]

    static func accepts(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    var isTranscript: Bool { source == .transcript }
}

/// Where « Transcrire et incruster » keeps its SRT files: ~/Library/Caches/Forma/Subtitles, never next to the video.
/// A file lives as long as its row; the folder is emptied when the app quits and when it starts (after a crash).
enum SubtitleCache {
    static let folderName = "Forma/Subtitles"

    /// The cache folder inside a Caches folder.
    static func folder(caches: URL) -> URL {
        caches.appendingPathComponent(folderName, isDirectory: true)
    }

    /// The cache folder of this user.
    static var folder: URL {
        folder(caches: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0])
    }

    /// A new file for the transcript of `video`: "<name>-<8 hex>.srt". The name keeps only ASCII letters, digits,
    /// `-` and `_`, so the path can go into ffmpeg's `subtitles` filter without any escaping.
    static func newFile(for video: URL, in folder: URL, id: UUID = UUID()) -> URL {
        let tag = id.uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        return folder.appendingPathComponent("\(safeName(video.deletingPathExtension().lastPathComponent))-\(tag).srt")
    }

    /// "Conférence d'été (1)" → "Conf_rence_d__t___1_" (at most 48 characters, "video" when nothing is left).
    static func safeName(_ name: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let mapped = String(name.map { allowed.contains($0) ? $0 : "_" }.prefix(48))
        return mapped.allSatisfy({ $0 == "_" }) ? "video" : mapped
    }

    /// True when `url` is a file inside `folder` (paths compared once standardized, symbolic links resolved).
    static func contains(_ url: URL, folder: URL) -> Bool {
        let dir = folder.standardizedFileURL.resolvingSymlinksInPath().path
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix(dir.hasSuffix("/") ? dir : dir + "/")
    }

    /// Deletes the files of `urls` that live in `folder`, and nothing else (a subtitle chosen by hand stays where it
    /// is). Returns the files removed.
    @discardableResult
    static func remove(_ urls: [URL], folder: URL) -> [URL] {
        let fm = FileManager.default
        return urls.filter { contains($0, folder: folder) && (try? fm.removeItem(at: $0)) != nil }
    }

    /// Empties `folder`, apart from `keeping`. Returns how many files were removed.
    @discardableResult
    static func purge(folder: URL, keeping: Set<URL> = []) -> Int {
        let fm = FileManager.default
        let kept = Set(keeping.map { $0.standardizedFileURL.resolvingSymlinksInPath().path })
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        var removed = 0
        for name in names {
            let url = folder.appendingPathComponent(name)
            guard !kept.contains(url.standardizedFileURL.resolvingSymlinksInPath().path) else { continue }
            if (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }
}

/// Which rows of Convertir « Transcrire et incruster » can take, and which of them would lose subtitles.
enum TranscribeAndBurn {
    /// What the action needs to know about a row.
    struct Row<ID: Hashable> {
        var id: ID
        var isVideo: Bool
        /// The format chosen for this row is a video (not audio, not an animated image).
        var outputIsVideo: Bool
        /// Pending or stopped: the next « Convertir » takes it (as for its format menu).
        var isWaiting: Bool
        /// Already queued or being transcribed.
        var isTranscribing: Bool
        /// Subtitles would go into the result now: a file attached to the row, or a sidecar file picked up.
        var hasSubtitles: Bool

        init(id: ID, isVideo: Bool, outputIsVideo: Bool, isWaiting: Bool, isTranscribing: Bool = false,
             hasSubtitles: Bool = false) {
            self.id = id
            self.isVideo = isVideo
            self.outputIsVideo = outputIsVideo
            self.isWaiting = isWaiting
            self.isTranscribing = isTranscribing
            self.hasSubtitles = hasSubtitles
        }
    }

    enum Refusal: Equatable, Sendable {
        case notVideo, outputNotVideo, notWaiting, transcribing

        /// Why the action is off for one video (shown as help on the disabled button).
        var reason: String {
            switch self {
            case .notVideo: "Seules les vidéos peuvent recevoir des sous-titres."
            case .outputNotVideo: "Choisissez un format vidéo en sortie : un son ou une animation ne garde pas de sous-titres."
            case .notWaiting: "Ce fichier est déjà traité. Choisissez « Retraiter » d'abord."
            case .transcribing: "La transcription de cette vidéo est déjà en cours."
            }
        }
    }

    static func refusal<ID>(_ row: Row<ID>) -> Refusal? {
        if !row.isVideo { return .notVideo }
        if row.isTranscribing { return .transcribing }
        if !row.isWaiting { return .notWaiting }
        if !row.outputIsVideo { return .outputNotVideo }
        return nil
    }

    /// The rows the action takes, in list order.
    static func eligible<ID>(_ rows: [Row<ID>]) -> [ID] {
        rows.filter { refusal($0) == nil }.map(\.id)
    }

    /// Among the rows taken, those whose subtitles the transcript would replace (asked before going on).
    static func replacing<ID>(_ rows: [Row<ID>]) -> [ID] {
        rows.filter { refusal($0) == nil && $0.hasSubtitles }.map(\.id)
    }

    /// Title of the menu item for a selection: "Transcrire et incruster les sous-titres (3 vidéos)".
    static func menuTitle(count: Int) -> String {
        count > 1 ? "Transcrire et incruster les sous-titres (\(count) vidéos)" : "Transcrire et incruster les sous-titres"
    }
}
