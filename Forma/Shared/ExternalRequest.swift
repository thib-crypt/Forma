import Foundation

// A job handed to Forma by the Finder extension, the Share extension, a Service, the CLI or a `forma://` URL.
// Written as JSON into the App Group inbox; only the request id travels in the URL.

enum RequestSource: String, Codable, Sendable {
    case finder, share, service, url, cli, menuBar, shortcut
}

enum RequestAction: String, Codable, Sendable {
    case process        // convert / compress / upscale with `mode` + `target`
    case recipe         // apply `recipe`
    case open           // add the files to the main window (the old behaviour)
    case undo           // undo `batch` (or the last batch started outside the window)
    case watch          // watch `paths[0]` (opens the Automation settings, pre-filled)
    case clipboard      // run the clipboard optimizer now
    case showApp        // bring Forma to the front
    case settings       // open the Finder settings tab
    case upload         // send the files as they are to Drop (any type, folders are zipped)
    case refresh        // re-publish the menu configuration (after `forma drop login`)
    case tool           // run `tool` (a sidebar tool that has a runner) with `toolOptions`, in the background

    /// Unknown actions (a newer Forma wrote the request) open the files in the window: nothing is processed by surprise.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = RequestAction(rawValue: raw) ?? .open
    }
}

enum RequestDestination: Codable, Hashable, Sendable {
    case standard               // the output settings of the app
    case alongside              // next to each original
    case folder(String)
    case clipboard              // next to the original (or the shares folder) + copied to the clipboard

    var label: String {
        switch self {
        case .standard: "Réglages de sortie"
        case .alongside: "À côté de l'original"
        case .folder(let p): (p as NSString).lastPathComponent
        case .clipboard: "Presse-papiers"
        }
    }
}

/// Settings a request (or a recipe) changes on top of the current preferences. `nil` = keep the preference.
struct RequestOverrides: Codable, Hashable, Sendable {
    var preset: CompressionPreset?
    var quality: Int?                 // 1…100, images and video
    var maxDimension: Int?            // fit within N × N (images)
    var targetSizeKB: Int?            // images: compress until ≤ target
    var metadata: MetadataMode?
    var compressWhileConverting: Bool?
    var replaceOriginals: Bool?       // compression in place (originals go to the Trash)
    var watermark: Bool?

    var isEmpty: Bool { self == RequestOverrides() }
}

struct ExternalRequest: Codable, Identifiable, Sendable {
    var id = UUID()
    var date = Date()
    var source: RequestSource
    var action: RequestAction = .process
    var mode: ProcessMode = .convert
    /// FormatCatalog id. `nil` = the default target of each file's kind.
    var target: String?
    /// Only process files of these kinds (mixed selections, "les images du dossier").
    var kinds: [MediaKind]?
    var recipe: UUID?
    var batch: UUID?
    var paths: [String] = []
    /// Folders are expanded recursively unless `false` ("les images de ce dossier").
    var recursive: Bool?
    /// Copies made by the Share extension for items that had no file on disk. Deleted after the job.
    var stagedDirectory: String?
    var overrides: RequestOverrides?
    var destination: RequestDestination?
    /// Select the results in the Finder when done. `nil` = Finder settings.
    var reveal: Bool?
    /// Send the results (or, for `.upload`, the files themselves) to Drop. `nil` = don't.
    var drop: DropOptions?
    /// `.tool`: the tool to run. `nil` when absent or unknown to this version (the job then fails with a message).
    var tool: ToolID?
    /// `.tool`: options of the tool, as the JSON of its `Options` (missing fields keep the tool's saved options, then
    /// its defaults). Written as a plain JSON object in the request file.
    var toolOptions: [String: JSONValue]?

    init(source: RequestSource, action: RequestAction = .process, mode: ProcessMode = .convert, target: String? = nil,
         paths: [String] = []) {
        self.source = source
        self.action = action
        self.mode = mode
        self.target = target
        self.paths = paths
    }

    /// A request that runs a tool on files.
    static func tool(_ tool: ToolID, source: RequestSource, paths: [String], options: [String: JSONValue]? = nil) -> ExternalRequest {
        var r = ExternalRequest(source: source, action: .tool, paths: paths)
        r.tool = tool
        r.toolOptions = options
        return r
    }

    /// A `.tool` request for a pipeline tool (Convertir, Compresser, Agrandir) is an ordinary `.process` request:
    /// `toolOptions["to"]` (or `"target"`) is the format, `"preset"` the compression preset.
    var normalized: ExternalRequest {
        guard action == .tool, let mode = tool?.processMode else { return self }
        var r = self
        r.action = .process
        r.mode = mode
        if r.target == nil { r.target = (toolOptions?["to"] ?? toolOptions?["target"])?.stringValue }
        if let p = toolOptions?["preset"]?.stringValue.flatMap({ CompressionPreset(rawValue: $0.replacingOccurrences(of: "-", with: "_")) }) {
            var o = r.overrides ?? RequestOverrides()
            o.preset = p
            r.overrides = o
        }
        r.tool = nil
        r.toolOptions = nil
        return r
    }
}

extension ExternalRequest {
    /// Tolerant decoding: a request written by an older (or newer) Forma, the CLI or an extension still reads.
    /// Missing fields take their defaults; an unknown tool becomes `nil`; an unknown source counts as the CLI.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let source = (try? c.decodeIfPresent(String.self, forKey: .source)).flatMap(RequestSource.init(rawValue:)) ?? .cli
        self.init(source: source)
        if let v = try? c.decodeIfPresent(UUID.self, forKey: .id) { id = v }
        if let v = try? c.decodeIfPresent(Date.self, forKey: .date) { date = v }
        action = try c.decodeIfPresent(RequestAction.self, forKey: .action) ?? .process
        mode = (try? c.decodeIfPresent(ProcessMode.self, forKey: .mode)) ?? .convert
        target = try? c.decodeIfPresent(String.self, forKey: .target)
        kinds = (try? c.decodeIfPresent([String].self, forKey: .kinds))?.compactMap(MediaKind.init(rawValue:))
        recipe = try? c.decodeIfPresent(UUID.self, forKey: .recipe)
        batch = try? c.decodeIfPresent(UUID.self, forKey: .batch)
        paths = (try? c.decodeIfPresent([String].self, forKey: .paths)) ?? []
        recursive = try? c.decodeIfPresent(Bool.self, forKey: .recursive)
        stagedDirectory = try? c.decodeIfPresent(String.self, forKey: .stagedDirectory)
        overrides = try? c.decodeIfPresent(RequestOverrides.self, forKey: .overrides)
        destination = try? c.decodeIfPresent(RequestDestination.self, forKey: .destination)
        reveal = try? c.decodeIfPresent(Bool.self, forKey: .reveal)
        drop = try? c.decodeIfPresent(DropOptions.self, forKey: .drop)
        tool = (try? c.decodeIfPresent(String.self, forKey: .tool)).flatMap(ToolID.init(rawValue:))
        toolOptions = try? c.decodeIfPresent([String: JSONValue].self, forKey: .toolOptions)
    }
}

enum RequestCodec {
    static func encode(_ r: ExternalRequest) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(r)
    }
    static func decode(_ data: Data) throws -> ExternalRequest {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(ExternalRequest.self, from: data)
    }
}
