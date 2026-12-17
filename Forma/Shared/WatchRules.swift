import Foundation

// Pure parts of the watched folders (Foundation only: shared with the tests). The watcher itself is
// Automation/FolderWatcher.swift, the settings Views/WatchedFolderViews.swift.

/// Where a watched folder writes its results.
enum WatchDestination: String, Codable, CaseIterable, Identifiable, Sendable {
    case subfolder, sameFolder, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .subfolder: "Dans un sous-dossier"
        case .sameFolder: "Dans le dossier surveillé"
        case .custom: "Dans un autre dossier"
        }
    }
}

/// Resizing of the images a watched folder handles. `mode` is `app` (the app's own Images settings, as in Forma 1.x)
/// or one of the ids of the app's `ResizeMode` (`none`, `fit`, `width`, `height`, `percent`).
struct WatchResize: Codable, Equatable, Sendable {
    static let appSettings = "app"
    var mode = WatchResize.appSettings
    var width = 1920
    var height = 1080
    var percent = 50
    /// Compress until the file weighs at most this (images).
    var targetSizeKB: Int?

    /// The folder decides (otherwise the app's Images settings apply).
    var isOwn: Bool { mode != Self.appSettings || targetSizeKB != nil }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try? c.decodeIfPresent(String.self, forKey: .mode) { mode = v }
        if let v = try? c.decodeIfPresent(Int.self, forKey: .width) { width = v }
        if let v = try? c.decodeIfPresent(Int.self, forKey: .height) { height = v }
        if let v = try? c.decodeIfPresent(Int.self, forKey: .percent) { percent = v }
        targetSizeKB = try? c.decodeIfPresent(Int.self, forKey: .targetSizeKB)
    }
}

/// What a watched folder does besides the fields it had in Forma 1.x (mode, formats, subfolders, existing files, output
/// subfolder). Saved as `WatchedFolder.options`. Folders saved before have none (schema 1) and behave exactly as they
/// did: these defaults are that behaviour.
struct WatchedFolderOptions: Codable, Equatable, Sendable {
    /// 1 = Forma 1.x (no options), 2 = Forma 2.0.
    static let schema = 2
    var schemaVersion = WatchedFolderOptions.schema

    /// Run this tool (one that has a runner: Images en PDF, Combiner des PDF…) instead of the folder's mode.
    var tool: ToolID?
    /// Options of that tool (JSON of its `Options`), over the tool's saved options.
    var toolOptions: [String: JSONValue]?

    /// Preset per kind of media: nil = the app's current settings, otherwise a built-in preset id
    /// (`balanced`, `good`, `standard`…) or `user:<uuid>` for a saved preset.
    var imagePreset: String?
    var videoPreset: String?
    var audioPreset: String?
    var removeMetadata = false
    /// Convert, then compress with the presets above.
    var compressAfterConvert = false

    var prefix = ""
    var suffix = ""
    var resize = WatchResize()

    var destination: WatchDestination = .subfolder
    var customFolder: String?

    /// Only these kinds (nil = every kind the action takes).
    var kinds: [MediaKind]?
    var minSizeKB: Int?
    var maxSizeMB: Int?

    /// Originals go to the Trash once their result is written (undo puts them back).
    var deleteOriginals = false
    /// Tools that make one file from several: files that arrive less than this many seconds apart go together.
    var batchWindow: Double = 10

    init() {}

    /// Tolerant: a missing or unreadable field keeps its default, so a folder never disappears from the settings.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? 1
        tool = (try? c.decodeIfPresent(String.self, forKey: .tool)).flatMap(ToolID.init(rawValue:))
        toolOptions = try? c.decodeIfPresent([String: JSONValue].self, forKey: .toolOptions)
        imagePreset = try? c.decodeIfPresent(String.self, forKey: .imagePreset)
        videoPreset = try? c.decodeIfPresent(String.self, forKey: .videoPreset)
        audioPreset = try? c.decodeIfPresent(String.self, forKey: .audioPreset)
        if let v = try? c.decodeIfPresent(Bool.self, forKey: .removeMetadata) { removeMetadata = v }
        if let v = try? c.decodeIfPresent(Bool.self, forKey: .compressAfterConvert) { compressAfterConvert = v }
        if let v = try? c.decodeIfPresent(String.self, forKey: .prefix) { prefix = v }
        if let v = try? c.decodeIfPresent(String.self, forKey: .suffix) { suffix = v }
        if let v = try? c.decodeIfPresent(WatchResize.self, forKey: .resize) { resize = v }
        if let v = (try? c.decodeIfPresent(String.self, forKey: .destination)).flatMap(WatchDestination.init(rawValue:)) { destination = v }
        customFolder = try? c.decodeIfPresent(String.self, forKey: .customFolder)
        kinds = (try? c.decodeIfPresent([String].self, forKey: .kinds))?.compactMap(MediaKind.init(rawValue:))
        minSizeKB = try? c.decodeIfPresent(Int.self, forKey: .minSizeKB)
        maxSizeMB = try? c.decodeIfPresent(Int.self, forKey: .maxSizeMB)
        if let v = try? c.decodeIfPresent(Bool.self, forKey: .deleteOriginals) { deleteOriginals = v }
        if let v = try? c.decodeIfPresent(Double.self, forKey: .batchWindow), v > 0 { batchWindow = v }
    }
}

// MARK: - Filters

enum WatchFilter {
    enum Verdict: Equatable, Sendable {
        case accept, unsupported, wrongKind, tooSmall, tooLarge
        var reason: String? {
            switch self {
            case .accept: nil
            case .unsupported: "type de fichier non pris en charge"
            case .wrongKind: "type exclu par le filtre"
            case .tooSmall: "plus léger que la taille minimale"
            case .tooLarge: "plus lourd que la taille maximale"
            }
        }
    }

    /// `kind` nil = a file Forma cannot read. `allowed` = the kinds the folder's action takes.
    static func check(kind: MediaKind?, bytes: Int64, allowed: Set<MediaKind>, options o: WatchedFolderOptions) -> Verdict {
        guard let kind else { return .unsupported }
        guard allowed.contains(kind), o.kinds.map({ $0.contains(kind) }) ?? true else { return .wrongKind }
        if let min = o.minSizeKB, min > 0, bytes < Int64(min) * 1024 { return .tooSmall }
        if let max = o.maxSizeMB, max > 0, bytes > Int64(max) * 1024 * 1024 { return .tooLarge }
        return .accept
    }
}

// MARK: - Batches (tools that make one file from several)

enum WatchBatching {
    /// Files that arrive less than `window` seconds after the previous one join its batch (a gap of `window` or more
    /// starts a new one). Each batch is in Finder name order, whatever the order of arrival.
    static func batches(_ arrivals: [(url: URL, date: Date)], window: TimeInterval) -> [[URL]] {
        var out: [[URL]] = []
        var current: [URL] = []
        var last: Date?
        for a in arrivals.sorted(by: { $0.date < $1.date }) {
            if let last, a.date.timeIntervalSince(last) >= window, !current.isEmpty {
                out.append(FinderOrder.sorted(current))
                current = []
            }
            current.append(a.url)
            last = a.date
        }
        if !current.isEmpty { out.append(FinderOrder.sorted(current)) }
        return out
    }
}

// MARK: - What was already handled

/// Files a watched folder already handled (its inputs, and the results it wrote inside watched folders), so a file is
/// never processed twice: only a new size or a newer modification date makes it new again. « Tout retraiter » forgets
/// a folder's entries.
struct WatchLedger: Codable, Equatable, Sendable {
    struct Stamp: Codable, Equatable, Sendable {
        var size: Int64
        var modified: Double
        var at: Double
        /// A result Forma wrote there: kept by « Tout retraiter » and by the TTL, so it is never processed again.
        var output: Bool? = nil
    }

    /// Folder id → path → stamp.
    var folders: [String: [String: Stamp]] = [:]
    /// Folders whose existing files were already queued once (« traiter les fichiers déjà présents »).
    var scanned: Set<String> = []

    static let ttl: TimeInterval = 90 * 86_400
    static let maxPerFolder = 10_000

    func contains(_ folder: UUID, path: String, size: Int64, modified: Date) -> Bool {
        guard let s = folders[folder.uuidString]?[path] else { return false }
        return s.size == size && modified.timeIntervalSince1970 <= s.modified + 0.5
    }

    mutating func mark(_ folder: UUID, path: String, size: Int64, modified: Date, at: Date = Date(), output: Bool = false) {
        folders[folder.uuidString, default: [:]][path] = Stamp(size: size, modified: modified.timeIntervalSince1970,
                                                              at: at.timeIntervalSince1970, output: output ? true : nil)
    }

    /// « Tout retraiter »: the inputs become new again, the results written there stay known.
    mutating func forget(_ folder: UUID) {
        folders[folder.uuidString] = folders[folder.uuidString]?.filter { $0.value.output == true }
        scanned.remove(folder.uuidString)
    }

    /// Drops entries older than the TTL, keeps at most `maxPerFolder` per folder (the most recent), and the folders
    /// that still exist.
    mutating func prune(keeping ids: Set<UUID>, now: Date = Date()) {
        let keep = Set(ids.map(\.uuidString))
        folders = folders.filter { keep.contains($0.key) }
        scanned = scanned.filter { keep.contains($0) }
        let limit = now.timeIntervalSince1970 - Self.ttl
        for (id, entries) in folders {
            var e = entries.filter { $0.value.at >= limit || $0.value.output == true }
            if e.count > Self.maxPerFolder {
                let newest = e.sorted { $0.value.at > $1.value.at }.prefix(Self.maxPerFolder)
                e = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
            }
            folders[id] = e
        }
    }

    func count(_ folder: UUID) -> Int { folders[folder.uuidString]?.count ?? 0 }
}

/// What a watched folder records as its results: each result, and every file inside a result that is a folder (the
/// icons of Icônes d'app), so that « Tout retraiter » with subfolders never takes them for new files.
enum WatchOutputs {
    static func files(_ outputs: [URL]) -> [URL] {
        let fm = FileManager.default
        var all: [URL] = []
        for o in outputs {
            all.append(o)
            var folder: ObjCBool = false
            guard fm.fileExists(atPath: o.path, isDirectory: &folder), folder.boolValue,
                  let e = fm.enumerator(atPath: o.path) else { continue }
            // Relative names, appended to the result's own path: its form stays the one the ledger knows (a URL
            // enumerator would resolve /var into /private/var).
            for case let rel as String in e where !rel.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
                let f = o.appendingPathComponent(rel)
                var isFolder: ObjCBool = false
                if fm.fileExists(atPath: f.path, isDirectory: &isFolder), !isFolder.boolValue { all.append(f) }
            }
        }
        return all
    }
}

// MARK: - Sizes typed by people

enum ByteSizeText {
    /// "500KB", "2 Mo", "1.5mb", "300" (kilo-octets) → kilo-octets.
    static func kilobytes(_ text: String) -> Int? {
        let t = text.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ",", with: ".")
        let digits = t.prefix { $0.isNumber || $0 == "." }
        guard let n = Double(digits), n >= 0 else { return nil }
        let unit = t.dropFirst(digits.count)
        switch unit {
        case "", "k", "kb", "ko", "kio": return Int(n.rounded())
        case "m", "mb", "mo", "mio": return Int((n * 1024).rounded())
        case "g", "gb", "go", "gio": return Int((n * 1024 * 1024).rounded())
        default: return nil
        }
    }
}
