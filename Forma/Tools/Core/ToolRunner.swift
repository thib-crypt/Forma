import Foundation

// The tools that are not pipeline modes (see `ToolID.engine`) each have a runner: what the tool does, with its options,
// independent of any window. The main window (`ToolStore`), the CLI and, later, the jobs of the Finder and the
// Shortcuts all go through the registry below.

protocol ToolRunner: Sendable {
    associatedtype Options: Codable & Sendable
    static var tool: ToolID { get }
    /// Options when none are given (the reference app's defaults).
    static var defaults: Options { get }
    /// Makes the tool's files from `inputs` (in list order). The context names, writes, records and stops.
    /// Returns the files written, at their final place.
    func run(_ inputs: [URL], _ options: Options, _ ctx: ToolContext) async throws -> [URL]
}

/// A runner with its options as JSON, so callers that only know a `ToolID` can use it.
struct AnyToolRunner: Sendable {
    let tool: ToolID
    private let body: @Sendable ([URL], Data?, ToolContext) async throws -> [URL]

    init<R: ToolRunner>(_ runner: R) {
        tool = R.tool
        body = { inputs, json, ctx in
            try await runner.run(inputs, ToolOptionsCoding.decode(R.Options.self, json, defaults: R.defaults), ctx)
        }
    }

    /// `options`: JSON of the tool's options; missing fields take the defaults, `nil` means all defaults.
    func run(_ inputs: [URL], options: Data?, context: ToolContext) async throws -> [URL] {
        try await body(inputs, options, context)
    }
}

/// The registry: ToolID → runner.
enum ToolRunners {
    static func runner(for tool: ToolID) -> AnyToolRunner? {
        switch tool {
        case .combinePDFs: AnyToolRunner(CombinePDFsRunner())
        case .splitPDF: AnyToolRunner(SplitPDFRunner())
        case .organizePages: AnyToolRunner(OrganizePagesRunner())
        case .imagesToPDF: AnyToolRunner(ImagesToPDFRunner())
        case .combineVideos: AnyToolRunner(CombineVideosRunner())
        case .slideshow: AnyToolRunner(SlideshowRunner())
        case .mergeAudio: AnyToolRunner(MergeAudioRunner())
        case .splitChapters: AnyToolRunner(SplitChaptersRunner())
        case .crop: AnyToolRunner(CropRunner())
        case .removeBackground: AnyToolRunner(RemoveBackgroundRunner())
        case .vectorize: AnyToolRunner(VectorizeRunner())
        case .appIcons: AnyToolRunner(AppIconsRunner())
        case .transcribe: AnyToolRunner(TranscribeRunner())
        case .videoDownload: AnyToolRunner(VideoDownloadRunner())
        default: nil
        }
    }

    /// Every tool that `ToolID.engine` declares as `.runner` must have one here (checked at launch in debug builds).
    static func checkRegistry() {
        #if DEBUG
        for tool in ToolID.allCases where tool.engine == .runner {
            assert(runner(for: tool) != nil, "\(tool.rawValue) is declared available but has no runner")
        }
        #endif
    }
}

/// Options are decoded like the preferences: given fields over the defaults, so a partial JSON (CLI, Shortcuts, an
/// older recipe) works.
enum ToolOptionsCoding {
    static func decode<O: Codable>(_ type: O.Type, _ json: Data?, defaults: O) throws -> O {
        guard let json, !json.isEmpty else { return defaults }
        guard let base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(defaults)) as? [String: Any],
              let given = try JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            return try JSONDecoder().decode(O.self, from: json)
        }
        let merged = base.merging(given) { old, new in coerce(new, like: old) }
        guard JSONSerialization.isValidJSONObject(merged) else { throw ToolError("Option invalide (nombre hors limites).") }
        return try JSONDecoder().decode(O.self, from: JSONSerialization.data(withJSONObject: merged))
    }

    /// A link or `--option pageRange=4` gives a number where the option is text, or text where it is a number:
    /// the value takes the type of the default it replaces.
    static func coerce(_ value: Any, like model: Any) -> Any {
        switch (model, value) {
        case let (m as [String: Any], v as [String: Any]):
            return m.merging(v) { old, new in coerce(new, like: old) }
        case let (_ as String, n as NSNumber) where !isBool(n):
            return n.stringValue
        case let (m as NSNumber, s as String):
            let t = s.trimmingCharacters(in: .whitespaces)
            if isBool(m) {
                switch t.lowercased() {
                case "true", "1", "oui", "yes": return true
                case "false", "0", "non", "no": return false
                default: return value
                }
            }
            if let i = Int(t) { return i }
            if let d = Double(t.replacingOccurrences(of: ",", with: ".")), d.isFinite { return d }
            return value
        default:
            return value
        }
    }

    private static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
}

/// Thrown by a runner for an input it leaves alone without failing (no speech in an audio file…): nothing is written,
/// and the window shows the reason on the file's row instead of an error.
struct ToolSkipped: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}
