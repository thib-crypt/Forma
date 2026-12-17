import Foundation

// Which tools a watched folder can run, and the few options of each that its editor shows (Foundation only, tested).

extension ToolID {
    /// Tools a watched folder can run: those with a runner that work on files (not the pages of one PDF, not links).
    var isWatchable: Bool { engine == .runner && shape != .pages && shape != .links }
}

/// A watched folder's own options for its tool (`WatchedFolderOptions.toolOptions`), laid over the tool's saved
/// options when the folder runs. Only what differs is stored: « Celle de l'outil » removes the key.
enum WatchToolOptions {
    /// Ratios offered for Rogner, the common photo and screen ones.
    static let cropRatios = ["1:1", "4:5", "3:4", "2:3", "9:16", "16:9", "4:3", "3:2"]

    /// The options the editor shows for `tool` (keys of the tool's options).
    static func keys(for tool: ToolID) -> [String] {
        switch tool {
        case .crop: ["ratio", "anchor"]
        case .transcribe: ["format"]
        case .vectorize: ["style"]
        case .imagesToPDF: ["pageSize", "quality"]
        default: []
        }
    }

    /// Sets (or removes, with nil or "") one text option. nil when nothing is left.
    static func setting(_ key: String, _ value: String?, in options: [String: JSONValue]?) -> [String: JSONValue]? {
        var o = options ?? [:]
        if let value, !value.isEmpty { o[key] = .string(value) } else { o[key] = nil }
        return o.isEmpty ? nil : o
    }

    /// A ratio for Rogner also switches it to « Proportions »; going back to the tool's own ratio also gives the
    /// tool back its own mode (and drops the anchor, which only goes with a ratio).
    static func settingCropRatio(_ ratio: String?, in options: [String: JSONValue]?) -> [String: JSONValue]? {
        guard let ratio, !ratio.isEmpty, AspectRatio(ratio) != nil else {
            var o = options ?? [:]
            o["ratio"] = nil; o["mode"] = nil; o["anchor"] = nil
            return o.isEmpty ? nil : o
        }
        var o = setting("ratio", ratio, in: options) ?? [:]
        o["mode"] = .string(CropMode.aspectRatio.rawValue)
        return o
    }

    /// The anchor only matters with a ratio of the folder's own.
    static func anchorApplies(_ options: [String: JSONValue]?) -> Bool { options?["ratio"]?.stringValue != nil }
}

// MARK: - forma watch add / list

extension WatchToolOptions {
    /// The tool options given to `forma watch add`, as typed. nil = « celle de l'outil ».
    struct CLIValues: Equatable, Sendable {
        var ratio: String?
        var anchor: String?
        var format: String?
        var style: String?
    }

    struct UsageError: LocalizedError, Equatable {
        var message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// `--format` (or `-f`) of `forma watch add`: the transcripts' format with the Transcrire action, otherwise the
    /// conversion format, like `--to` (as before).
    static func formatIsTranscript(flag: String, tool: ToolID?) -> Bool {
        tool == .transcribe && (flag == "--format" || flag == "-f")
    }

    /// Anchors on the command line: the ids (`top`), the editor's labels (`haut`, `intelligent`), and the other
    /// spellings of `forma crop --anchor` (`middle`, `auto`).
    static func cropAnchor(cli text: String) -> CropAnchor? {
        func fold(_ s: String) -> String { s.lowercased().folding(options: .diacriticInsensitive, locale: nil) }
        let t = fold(text.trimmingCharacters(in: .whitespaces))
        if let a = CropAnchor(rawValue: t) ?? CropAnchor.allCases.first(where: { fold($0.label) == t }) { return a }
        return ["middle": .center, "auto": .smart][t]
    }

    /// The folder's own options from `forma watch add`, with the values and the defaults of the folder editor: nil
    /// when none is given (the tool's own options apply). An option of another tool, an anchor without a ratio, or a
    /// value the editor does not offer is refused.
    static func options(for tool: ToolID?, cli v: CLIValues) throws -> [String: JSONValue]? {
        func requires(_ flag: String, _ owner: ToolID) throws {
            guard tool == owner else { throw UsageError("\(flag) s'utilise avec --action \(owner.cliCommand ?? owner.rawValue).") }
        }
        var o: [String: JSONValue]?
        if let text = v.ratio {
            try requires("--ratio", .crop)
            guard let ratio = AspectRatio(text)?.label, cropRatios.contains(ratio) else {
                throw UsageError("--ratio attend l'une de ces proportions : \(cropRatios.joined(separator: ", ")).")
            }
            o = settingCropRatio(ratio, in: o)
        }
        if let text = v.anchor {
            try requires("--anchor", .crop)
            guard v.ratio != nil else { throw UsageError("--anchor s'utilise avec --ratio.") }
            guard let anchor = cropAnchor(cli: text) else {
                throw UsageError("--anchor attend \(CropAnchor.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            o = setting("anchor", anchor.rawValue, in: o)
        }
        if let text = v.format {
            try requires("--format", .transcribe)
            guard let format = TranscriptFormat(rawValue: text.lowercased()) else { throw UsageError("--format attend txt, srt ou vtt.") }
            o = setting("format", format.rawValue, in: o)
        }
        if let text = v.style {
            try requires("--style", .vectorize)
            guard let style = VectorizeStyle(cli: text) else { throw UsageError("--style attend logo, photo ou bw.") }
            o = setting("style", style.rawValue, in: o)
        }
        return o
    }

    /// The folder's own options in a few words, for its line in the list and `forma watch list` (« 16:9 (haut) »,
    /// « SRT », « style logo »). Empty when the folder keeps the tool's options.
    static func summary(for tool: ToolID, _ options: [String: JSONValue]?) -> [String] {
        guard let o = options else { return [] }
        switch tool {
        case .crop:
            guard let ratio = o["ratio"]?.stringValue else { return [] }
            guard let anchor = o["anchor"]?.stringValue.flatMap(CropAnchor.init(rawValue:)) else { return [ratio] }
            return ["\(ratio) (\(anchor.label.lowercased()))"]
        case .transcribe:
            return o["format"]?.stringValue.flatMap(TranscriptFormat.init(rawValue:)).map { [$0.label] } ?? []
        case .vectorize:
            return o["style"]?.stringValue.flatMap(VectorizeStyle.init(rawValue:)).map { ["style \($0.label.lowercased())"] } ?? []
        default:
            return []
        }
    }
}
