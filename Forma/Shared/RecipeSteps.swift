import Foundation

// Steps of a recipe: a recipe can chain sidebar tools, each with its options (« Story 9:16 » = rogner en 9:16, puis
// compresser pour le web, puis Drop). The outputs of a step are the inputs of the next one; the intermediate files are
// deleted, only the last step's files are kept. The recipe's `drop` sends them at the end.
//
// Foundation only: shared with the extensions (menus) and the tests. The app runs the steps in
// Integration/RecipeChains.swift.

/// One step of a recipe: a tool and the options it runs with.
///
/// `options` are fields of the tool's options as JSON (missing fields: the tool's saved options, then its defaults).
/// For Convertir, Compresser and Agrandir: `to` (format id), `preset`, and the fields of `RequestOverrides`
/// (`quality`, `maxDimension`, `targetSizeKB`, `metadata`, `watermark`, `compressWhileConverting`).
struct RecipeStep: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    /// The tool's id as stored, kept even when this version does not know it (a newer Forma wrote it), so saving the
    /// recipe again does not lose it.
    private var toolName: String
    var options: [String: JSONValue] = [:]

    init(tool: ToolID, options: [String: JSONValue] = [:]) {
        toolName = tool.rawValue
        self.options = options
    }

    /// nil for a tool this version does not know: the recipe then refuses to run (nothing is processed by surprise).
    var tool: ToolID? {
        get { ToolID(rawValue: toolName) }
        set { toolName = newValue?.rawValue ?? toolName }
    }

    enum CodingKeys: String, CodingKey { case id, tool, options }

    /// Never throws: a step is an element of the preferences' recipes, and one bad element must not reset them all.
    init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        id = (try? c?.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        toolName = (try? c?.decodeIfPresent(String.self, forKey: .tool)) ?? ""
        options = (try? c?.decodeIfPresent([String: JSONValue].self, forKey: .options)) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(toolName, forKey: .tool)
        if !options.isEmpty { try c.encode(options, forKey: .options) }
    }

    // MARK: Pipeline steps

    /// Format of a Convertir or Agrandir step (`to`, or `target`).
    var target: String? {
        get { (options["to"] ?? options["target"])?.stringValue }
        set {
            options["target"] = nil
            options["to"] = newValue.map(JSONValue.string)
        }
    }

    /// Compression preset of a pipeline step.
    var preset: CompressionPreset? {
        get { options["preset"]?.stringValue.flatMap { CompressionPreset(rawValue: $0.replacingOccurrences(of: "-", with: "_")) } }
        set { options["preset"] = newValue.map { .string($0.rawValue) } }
    }

    /// Settings of a pipeline step besides the format and the preset (`nil` fields keep the preferences).
    var overrides: RequestOverrides {
        get {
            var rest = options
            for k in ["to", "target", "preset"] { rest[k] = nil }
            var o = rest.jsonData.flatMap { try? JSONDecoder().decode(RequestOverrides.self, from: $0) } ?? RequestOverrides()
            o.preset = preset
            o.replaceOriginals = nil    // a step never replaces an original
            return o
        }
        set {
            let keep = ["to", "target"].compactMap { k in options[k].map { (k, $0) } }
            var o = newValue
            o.replaceOriginals = nil
            let data = (try? JSONEncoder().encode(o)) ?? Data("{}".utf8)
            options = [String: JSONValue](jsonData: data) ?? [:]
            for (k, v) in keep { options[k] = v }
        }
    }

    // MARK: Text

    /// "Convertir en WebP", "Compresser · Optimisé web", "Rogner"…
    var title: String {
        guard let tool else { return "Étape inconnue de cette version" }
        switch tool.processMode {
        case .convert?: return target.flatMap(FormatCatalog.format).map { "Convertir en \($0.name)" } ?? "Convertir (format par défaut)"
        case .compress?: return preset.map { "Compresser · \($0.label)" } ?? "Compresser"
        case .upscale?: return target.flatMap(FormatCatalog.format).map { "Agrandir en \($0.name)" } ?? "Agrandir"
        case nil: return tool.label
        }
    }
}

/// What can be chained, and what a chain accepts. Pure: the editor, the menus and the runner agree.
enum RecipeChainRules {
    /// Tools a step can run: the available ones that work without their window.
    static var stepTools: [ToolID] { ToolID.available.filter(\.runsInBackground) }

    /// Why these steps cannot run, or nil when they can.
    static func problem(_ steps: [RecipeStep]) -> String? {
        guard !steps.isEmpty else { return "Ajoutez au moins une étape." }
        for (i, step) in steps.enumerated() {
            guard let tool = step.tool else {
                return "L'étape \(i + 1) utilise un outil que cette version de Forma ne connaît pas."
            }
            guard tool.isAvailable else { return "« \(tool.label) » n'est pas encore disponible dans cette version de Forma." }
            guard tool.runsInBackground else { return "« \(tool.label) » demande sa fenêtre : il ne peut pas faire partie d'une recette." }
            if let t = step.target, FormatCatalog.format(t) ?? FormatCatalog.resolve(t) == nil {
                return "Étape \(i + 1) : format inconnu (\(t))."
            }
        }
        return nil
    }

    /// Kinds of files the first step takes (empty = every kind), for the menus.
    static func kinds(_ steps: [RecipeStep]) -> [MediaKind] {
        guard let tool = steps.first?.tool else { return [] }
        if tool == .upscale { return [.image] }
        if tool.processMode != nil { return [] }
        return MediaKind.allCases.filter(tool.accepts.contains)
    }

    /// One result made from all the files: some step assembles them.
    static func assembles(_ steps: [RecipeStep]) -> Bool { steps.contains { $0.tool?.shape == .assemble } }

    /// "Rogner → Compresser · Optimisé web → Drop"
    static func summary(_ steps: [RecipeStep], drop: Bool) -> String {
        (steps.map(\.title) + (drop ? ["Drop"] : [])).joined(separator: " → ")
    }
}
