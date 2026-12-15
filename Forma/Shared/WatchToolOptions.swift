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
