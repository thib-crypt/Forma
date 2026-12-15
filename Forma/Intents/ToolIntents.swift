import AppIntents
import Foundation
import UniformTypeIdentifiers

// Shortcuts for the sidebar tools. Each intent only declares its parameters and turns them into the tool's options
// (the JSON of its `Options`); `ToolIntentRunner` does the rest through the same planner and runner as the Finder, the
// Services and the CLI: saved options under the given ones, results next to the first file, history (origin
// « Raccourci ») and undo. A new tool needs one struct like the ones below, and an `AppShortcut` line if it deserves one
// (10 at most per app).

enum ToolIntentRunner {
    /// Runs `tool` on the files (in the order given) and returns what it wrote.
    static func run(_ tool: ToolID, files: [IntentFile], options: [String: JSONValue] = [:]) async throws -> [IntentFile] {
        let paths = try IntentRunner.urls(from: files).map(\.path)
        var request = ExternalRequest.tool(tool, source: .shortcut, paths: paths, options: options)
        request.reveal = false
        let plan = try ToolJobs.plan(request, prefs: PreferencesStore.loadSnapshot())
        guard !plan.units.isEmpty else { throw ToolError("Aucun des fichiers reçus ne convient à « \(tool.label) ».") }
        return try await ToolJobs.runCollecting(plan).map(file)
    }

    /// One result, for the tools that make a single file.
    static func single(_ tool: ToolID, files: [IntentFile], options: [String: JSONValue] = [:]) async throws -> IntentFile {
        guard let first = try await run(tool, files: files, options: options).first else {
            throw ToolError("« \(tool.label) » n'a rien créé.")
        }
        return first
    }

    static func file(_ url: URL) -> IntentFile {
        IntentFile(fileURL: url, filename: url.lastPathComponent, type: UTType(filenameExtension: url.pathExtension))
    }
}

// MARK: - PDF

struct CombinePDFsIntent: AppIntent {
    static let title: LocalizedStringResource = "Combiner des PDF"
    static let description = IntentDescription("Réunit deux PDF ou plus en un seul document, dans l'ordre reçu, avec Forma.",
                                               categoryName: "PDF")
    static let openAppWhenRun = false

    @Parameter(title: "PDF", description: "Les PDF à réunir, dans l'ordre de leurs pages", supportedContentTypes: [.pdf])
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("Réunir \(\.$files) en un seul PDF")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try await ToolIntentRunner.single(.combinePDFs, files: files))
    }
}

struct SplitPDFIntent: AppIntent {
    static let title: LocalizedStringResource = "Diviser un PDF"
    static let description = IntentDescription("Sépare un PDF en un document par plage de pages, avec Forma. Sans plage, chaque page devient un PDF.",
                                               categoryName: "PDF")
    static let openAppWhenRun = false

    @Parameter(title: "PDF", description: "Le PDF à séparer", supportedContentTypes: [.pdf])
    var file: IntentFile

    @Parameter(title: "Plages de pages", description: "Par exemple 1-3, 5, 8-. Vide : un PDF par page.", default: "")
    var pages: String

    static var parameterSummary: some ParameterSummary {
        Summary("Diviser \(\.$file) selon les pages \(\.$pages)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        guard PageRanges.isValidSyntax(pages) else { throw ToolError("« \(pages) » n'est pas une liste de plages, par exemple 1-3, 5, 8-.") }
        return .result(value: try await ToolIntentRunner.run(.splitPDF, files: [file], options: ["pageRange": .string(pages)]))
    }
}

enum IntentPageSize: String, AppEnum {
    case fitToImage, a4, letter
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Taille de page"
    static let caseDisplayRepresentations: [IntentPageSize: DisplayRepresentation] = [
        .fitToImage: DisplayRepresentation(title: "Ajustée à l'image", subtitle: "Chaque page prend la taille de son image"),
        .a4: DisplayRepresentation(title: "A4", subtitle: "En portrait ou en paysage selon chaque image"),
        .letter: DisplayRepresentation(title: "US Letter", subtitle: "En portrait ou en paysage selon chaque image"),
    ]
}

struct ImagesToPDFIntent: AppIntent {
    static let title: LocalizedStringResource = "Images en PDF"
    static let description = IntentDescription("Fait un PDF d'une page par image, dans l'ordre reçu, avec Forma.", categoryName: "PDF")
    static let openAppWhenRun = false

    @Parameter(title: "Images", description: "Les images à mettre en pages, dans l'ordre", supportedContentTypes: [.image])
    var files: [IntentFile]

    @Parameter(title: "Taille de page", description: "La page sur laquelle chaque image est posée", default: .fitToImage)
    var pageSize: IntentPageSize

    @Parameter(title: "Qualité", description: "Qualité JPEG des images dans le PDF, de 40 à 100. Plus bas, le fichier est plus léger.",
               default: 85, inclusiveRange: (40, 100))
    var quality: Int

    @Parameter(title: "Mot de passe", description: "Facultatif : demandé à l'ouverture du PDF")
    var password: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Faire un PDF de \(\.$files)") {
            \.$pageSize
            \.$quality
            \.$password
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        var options: [String: JSONValue] = ["pageSize": .string(pageSize.rawValue), "quality": .int(quality)]
        if let password, !password.isEmpty { options["password"] = .string(password) }
        return .result(value: try await ToolIntentRunner.single(.imagesToPDF, files: files, options: options))
    }
}

enum IntentPageRotation: Int, AppEnum {
    case upright = 0, right = 90, upsideDown = 180, left = 270
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Rotation"
    static let caseDisplayRepresentations: [IntentPageRotation: DisplayRepresentation] = [
        .upright: "Aucune", .right: "90° à droite", .upsideDown: "180°", .left: "90° à gauche",
    ]
}

/// Not in the reference app: Organiser les pages from Shortcuts (pick, reorder, turn).
struct OrganizePagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Organiser les pages d'un PDF"
    static let description = IntentDescription("Crée un nouveau PDF avec les pages choisies, dans l'ordre donné, éventuellement tournées. L'original ne change pas.",
                                               categoryName: "PDF")
    static let openAppWhenRun = false

    @Parameter(title: "PDF", supportedContentTypes: [.pdf])
    var file: IntentFile

    @Parameter(title: "Pages", description: "Dans l'ordre voulu, par exemple 3, 1-2, 5-. Vide : toutes, dans l'ordre.", default: "")
    var pages: String

    @Parameter(title: "Rotation", description: "Appliquée à chaque page gardée", default: .upright)
    var rotation: IntentPageRotation

    static var parameterSummary: some ParameterSummary {
        Summary("Garder les pages \(\.$pages) de \(\.$file)") { \.$rotation }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let input = try IntentRunner.urls(from: [file])
        guard let url = input.first else { throw ToolError("Aucun PDF reçu.") }
        let count = try PDFTools.open(url).pageCount
        let ranges = try PageRanges.parse(pages.trimmingCharacters(in: .whitespaces).isEmpty ? "1-" : pages, pageCount: count)
        let specs: [JSONValue] = ranges.flatMap(\.indices).map { .object(["index": .int($0), "rotation": .int(rotation.rawValue)]) }
        let outputs = try await ToolIntentRunner.run(.organizePages, files: [IntentFile(fileURL: url, filename: url.lastPathComponent)],
                                                     options: ["pages": .array(specs)])
        guard let first = outputs.first else { throw ToolError("Aucun PDF n'a été créé.") }
        return .result(value: first)
    }
}
