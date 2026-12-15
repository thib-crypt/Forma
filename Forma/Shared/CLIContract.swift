import Foundation

// What scripts can rely on in the `forma` command line, in one place and tested (Foundation only): exit codes, the
// output mode (text, NDJSON events, one JSON document), the events themselves, paths read on stdin, the folder tree
// kept under `-o`, output-name collisions in a batch, the metadata flags and the video resolutions.

// MARK: - Exit codes

/// Exit codes of every `forma` command: the reference app's grid, without its « sans licence » code (3).
enum CLIExitCode: Int32, CaseIterable, Sendable {
    case ok = 0
    case generic = 1
    case usage = 2
    case inputMissing = 4
    case unsupportedFormat = 5
    case serverUnreachable = 6
    case cancelled = 7
    case ioFailure = 8
    case partialSuccess = 9
    case toolMissing = 10
    case corruptInput = 11
    case modelMissing = 12

    /// Stable name for scripts and the NDJSON events (`input-missing`…).
    var name: String {
        switch self {
        case .ok: "ok"
        case .generic: "generic"
        case .usage: "usage"
        case .inputMissing: "input-missing"
        case .unsupportedFormat: "unsupported-format"
        case .serverUnreachable: "server-unreachable"
        case .cancelled: "cancelled"
        case .ioFailure: "io-failure"
        case .partialSuccess: "partial-success"
        case .toolMissing: "tool-missing"
        case .corruptInput: "corrupt-input"
        case .modelMissing: "model-missing"
        }
    }

    /// One line for `forma help`.
    var label: String {
        switch self {
        case .ok: "tout s'est bien passé"
        case .generic: "échec"
        case .usage: "commande ou option incorrecte"
        case .inputMissing: "fichier introuvable"
        case .unsupportedFormat: "type de fichier ou format refusé"
        case .serverUnreachable: "serveur ou app injoignable"
        case .cancelled: "interrompu"
        case .ioFailure: "lecture ou écriture impossible (disque, droits)"
        case .partialSuccess: "une partie du lot a échoué"
        case .toolMissing: "moteur absent (ffmpeg, vtracer, yt-dlp…)"
        case .corruptInput: "fichier abîmé ou illisible"
        case .modelMissing: "modèle absent (transcription)"
        }
    }

    /// The code of a batch: `ok` when nothing failed, `partialSuccess` when some inputs gave results and others failed,
    /// otherwise the code of the failure (`failure`, the first one met).
    static func batch(succeeded: Int, failed: Int, failure: CLIExitCode = .generic) -> CLIExitCode {
        guard failed > 0 else { return .ok }
        if succeeded > 0 { return .partialSuccess }
        return failure == .ok || failure == .partialSuccess ? .generic : failure
    }

    /// The code of an error Foundation knows (missing files, disk and permissions, network, cancellation); nil for
    /// the others, which the caller classifies by type.
    static func classify(foundation error: Error) -> CLIExitCode? {
        if error is CancellationError { return .cancelled }
        if let coded = error as? CLIExitCoded { return coded.exitCode }
        let e = error as NSError
        switch e.domain {
        case NSCocoaErrorDomain:
            switch e.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return .inputMissing
            case NSFileReadCorruptFileError, NSFileReadInapplicableStringEncodingError: return .corruptInput
            case NSUserCancelledError: return .cancelled
            case NSFileReadUnsupportedSchemeError, NSFileWriteUnsupportedSchemeError: return .unsupportedFormat
            case NSFileErrorMinimum...NSFileErrorMaximum: return .ioFailure
            default: return nil
            }
        case NSPOSIXErrorDomain:
            switch Int32(e.code) {
            case ENOENT: return .inputMissing
            case ENOSPC, EACCES, EPERM, EROFS, EIO, EDQUOT, ENAMETOOLONG: return .ioFailure
            case ECANCELED: return .cancelled
            default: return nil
            }
        case NSURLErrorDomain:
            switch e.code {
            case NSURLErrorCancelled: return .cancelled
            case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
                 NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut, NSURLErrorDNSLookupFailed,
                 NSURLErrorSecureConnectionFailed, NSURLErrorBadServerResponse:
                return .serverUnreachable
            default: return nil
            }
        default:
            return nil
        }
    }
}

/// An error that knows its exit code.
protocol CLIExitCoded: Error {
    var exitCode: CLIExitCode { get }
}

// MARK: - Output mode

/// What a file command writes on stdout.
enum CLIOutputMode: String, Sendable {
    /// Lines for a person (the 1.x output).
    case text
    /// One JSON event per line: `start`, `progress`, `done` / `skipped` / `failed`, then `completed`.
    case ndjson
    /// One JSON document at the end (`--json`, as in Forma 1.x; Copia and Ledge read it).
    case json

    /// `--json` wins, then `--ndjson`, then `--text` or `--quiet` (a quiet script expects silence, not events), then
    /// `FORMA_OUTPUT` (`text`, `ndjson` or `json`), then: text in a terminal, NDJSON when stdout is a pipe or a file.
    static func resolve(json: Bool, ndjson: Bool, text: Bool, quiet: Bool, stdoutIsTerminal: Bool,
                        environment: [String: String] = [:]) -> CLIOutputMode {
        if json { return .json }
        if ndjson { return .ndjson }
        if text || quiet { return .text }
        if let v = environment["FORMA_OUTPUT"]?.lowercased(), let mode = CLIOutputMode(rawValue: v) { return mode }
        return stdoutIsTerminal ? .text : .ndjson
    }
}

// MARK: - NDJSON events

/// One result file in an event.
struct CLIEventOutput: Equatable, Sendable {
    var path: String
    var size: Int64
}

/// One line of the NDJSON stream. The final `completed` event closes every batch command.
enum CLIEvent: Equatable, Sendable {
    case start(command: String, inputs: Int)
    case progress(input: String?, fraction: Double)
    case done(input: String?, outputs: [CLIEventOutput], seconds: Double?, extra: [String: JSONValue])
    case skipped(input: String?, reason: String)
    case failed(input: String?, error: String, code: CLIExitCode)
    case warning(String)
    case completed(produced: Int, failed: Int, skipped: Int, seconds: Double, code: CLIExitCode)

    var name: String {
        switch self {
        case .start: "start"
        case .progress: "progress"
        case .done: "done"
        case .skipped: "skipped"
        case .failed: "failed"
        case .warning: "warning"
        case .completed: "completed"
        }
    }

    /// The event's fields, without `event`.
    var fields: [String: JSONValue] {
        func rounded(_ v: Double, _ places: Double = 100) -> JSONValue { .double((v * places).rounded() / places) }
        var d: [String: JSONValue] = [:]
        switch self {
        case .start(let command, let inputs):
            d["command"] = .string(command)
            d["inputs"] = .int(inputs)
        case .progress(let input, let fraction):
            if let input { d["input"] = .string(input) }
            d["fraction"] = rounded(min(1, max(0, fraction)), 1000)
        case .done(let input, let outputs, let seconds, let extra):
            d = extra
            if let input { d["input"] = .string(input) }
            d["outputs"] = .array(outputs.map { .object(["path": .string($0.path), "size": .int(Int($0.size))]) })
            if let seconds { d["seconds"] = rounded(seconds) }
        case .skipped(let input, let reason):
            if let input { d["input"] = .string(input) }
            d["reason"] = .string(reason)
        case .failed(let input, let error, let code):
            if let input { d["input"] = .string(input) }
            d["error"] = .string(error)
            d["code"] = .int(Int(code.rawValue))
            d["codeName"] = .string(code.name)
        case .warning(let message):
            d["message"] = .string(message)
        case .completed(let produced, let failed, let skipped, let seconds, let code):
            d["produced"] = .int(produced)
            d["failed"] = .int(failed)
            d["skipped"] = .int(skipped)
            d["seconds"] = rounded(seconds)
            d["exitCode"] = .int(Int(code.rawValue))
            d["codeName"] = .string(code.name)
        }
        return d
    }

    /// One line of JSON, `event` first, the other keys sorted, no newline inside.
    var jsonLine: String {
        // Numbers as people write them (0.1, not 0.10000000000000001).
        func plain(_ v: JSONValue) -> Any {
            switch v {
            case .double(let d) where d.isFinite: NSDecimalNumber(string: "\(d)")
            case .array(let a): a.map(plain)
            case .object(let o): o.mapValues(plain)
            default: v.any
            }
        }
        let body = (try? JSONSerialization.data(withJSONObject: fields.mapValues(plain), options: [.sortedKeys, .withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let head = "{\"event\":\"\(name)\""
        return body == "{}" ? head + "}" : head + "," + body.dropFirst()
    }
}

// MARK: - Inputs

/// What the command line names as inputs.
enum CLIPaths {
    /// `-i -`: one path per line on stdin. Blank lines are skipped, a trailing CR (Windows lines) is dropped, spaces
    /// inside a path are kept, `~` is expanded. NUL-separated lists (`find -print0`) work too.
    static func parseList(_ text: String) -> [String] {
        let separators: Set<Character> = text.contains("\0") ? ["\0"] : ["\n", "\r\n"]
        return text.split(whereSeparator: { separators.contains($0) }).compactMap { raw -> String? in
            var line = String(raw)
            if line.hasSuffix("\r") { line.removeLast() }
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return (line as NSString).expandingTildeInPath
        }
    }

    /// The folder of `file` relative to `root` (a folder given on the command line), "" when directly inside it, nil
    /// when `file` is not under `root`. Results of a folder go to the same place under `-o`, so its tree is kept.
    static func relativeFolder(of file: String, under root: String) -> String? {
        let r = (root as NSString).standardizingPath
        let f = (file as NSString).standardizingPath
        let prefix = r.hasSuffix("/") ? r : r + "/"
        guard f.hasPrefix(prefix) else { return nil }
        let rel = String(f.dropFirst(prefix.count))
        return (rel as NSString).deletingLastPathComponent
    }
}

// MARK: - Collisions

/// Two inputs of one batch that would give the same result name (`a/photo.png` and `b/photo.jpg` → `out/photo.webp`).
/// Forma numbers the later ones the Finder way (`photo 2.webp`) instead of letting one replace the other, and says so.
enum OutputCollisions {
    /// Groups of indices of `planned` (result paths) that are the same file. Case-insensitive, as APFS is by default.
    static func groups(_ planned: [String]) -> [[Int]] {
        var byKey: [String: [Int]] = [:]
        var order: [String] = []
        for (i, p) in planned.enumerated() {
            let key = (p as NSString).standardizingPath.lowercased()
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(i)
        }
        return order.compactMap { byKey[$0]!.count > 1 ? byKey[$0] : nil }
    }

    /// A suffix for each planned result so that all differ: "" for the first of a name, then " 2", " 3"…, skipping
    /// numbers that another planned result already has (`photo 2.webp` given by `photo 2.png`).
    static func suffixes(_ planned: [String]) -> [String] {
        var taken = Set(planned.map { ($0 as NSString).standardizingPath.lowercased() })
        var seen = Set<String>()
        return planned.map { p in
            let key = (p as NSString).standardizingPath.lowercased()
            if seen.insert(key).inserted { return "" }
            let ns = (p as NSString).standardizingPath as NSString
            let ext = ns.pathExtension
            let stem = ns.deletingPathExtension
            var n = 2
            while true {
                let candidate = stem + " \(n)" + (ext.isEmpty ? "" : "." + ext)
                if taken.insert(candidate.lowercased()).inserted { return " \(n)" }
                n += 1
            }
        }
    }
}

// MARK: - Metadata flags

/// `--keep` / `--strip` by category, `--metadata stripall|essential|keepall`.
enum CLIMetadataFlags {
    /// Names a category goes by on the command line.
    static func category(_ word: String) -> MetadataCategory? {
        switch word.lowercased().trimmingCharacters(in: .whitespaces) {
        case "location", "gps", "position", "lieu": .location
        case "camera", "appareil", "exif": .camera
        case "date", "datetime", "dates", "time": .dateTime
        case "copyright", "author", "auteur", "rights": .copyright
        case "icc", "color", "colour", "colorprofile", "profile", "profil": .colorProfile
        case "orientation", "rotation": .orientation
        case "serial", "identifiers", "ids", "owner", "serie": .identifiers
        case "thumbnail", "vignette", "preview": .thumbnail
        default: nil
        }
    }

    /// `location,camera` → the categories; nil when one word is not a category (the caller then says which).
    static func categories(_ list: String) -> Set<MetadataCategory>? {
        let words = list.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
        guard !words.isEmpty else { return nil }
        var out = Set<MetadataCategory>()
        for w in words {
            guard let c = category(w) else { return nil }
            out.insert(c)
        }
        return out
    }

    /// The first word of `list` that is not a category.
    static func unknownWord(_ list: String) -> String? {
        list.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init).first { category($0) == nil }
    }

    /// `--metadata` presets.
    static func mode(_ word: String) -> MetadataMode? {
        switch word.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "") {
        case "stripall", "strip", "none", "aucune": .stripAll
        case "essential", "essentiel", "keepessential": .keepEssential
        case "keepall", "keep", "all", "tout": .keepAll
        default: nil
        }
    }

    /// The kept categories once `--keep` and `--strip` are read: `--keep` alone keeps only those, `--strip` alone
    /// keeps all the others, both keep the `--keep` ones minus the `--strip` ones.
    static func kept(keep: Set<MetadataCategory>?, strip: Set<MetadataCategory>?) -> Set<MetadataCategory> {
        let base = keep ?? Set(MetadataCategory.allCases)
        return base.subtracting(strip ?? [])
    }
}

// MARK: - Video resolution

/// `--resolution 4k|1440p|1080p|720p|480p|360p|original` for video: the height it is brought down to (0 = original).
enum CLIVideoResolution {
    static let choices = ["4k", "1440p", "1080p", "720p", "480p", "360p", "original"]

    static func height(_ text: String) -> Int? {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        switch t {
        case "4k", "uhd", "2160", "2160p": return 2160
        case "2k", "1440", "1440p", "qhd": return 1440
        case "1080", "1080p", "fhd", "fullhd": return 1080
        case "720", "720p", "hd": return 720
        case "480", "480p", "sd": return 480
        case "360", "360p": return 360
        case "original", "source", "keep", "garder", "0": return 0
        default: return nil
        }
    }
}
