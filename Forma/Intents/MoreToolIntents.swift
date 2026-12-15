import AppIntents
import Foundation
import UniformTypeIdentifiers

// Shortcuts for the image tools, Transcrire and Télécharger une vidéo. Same pattern as `ToolIntents.swift`: each intent
// turns its parameters into the tool's options and lets `ToolIntentRunner` plan and run it (saved options under the
// given ones, results next to the first file, history with the origin « Raccourci », undo).

extension ToolIntentRunner {
    /// Runs a tool on web links (Télécharger une vidéo) and returns what it wrote.
    static func run(_ tool: ToolID, links: [URL], options: [String: JSONValue] = [:]) async throws -> [IntentFile] {
        var request = ExternalRequest.tool(tool, source: .shortcut, paths: links.map(\.absoluteString), options: options)
        request.reveal = false
        let plan = try ToolJobs.plan(request, prefs: PreferencesStore.loadSnapshot())
        guard !plan.units.isEmpty else { throw ToolError("Aucun lien web parmi ceux reçus.") }
        return try await ToolJobs.runCollecting(plan).map(file)
    }

    /// A tool's options from its typed `Options` (every field, so the given choices replace the saved ones).
    static func options(_ value: some Encodable) -> [String: JSONValue] {
        (try? JSONEncoder().encode(value)).flatMap { [String: JSONValue](jsonData: $0) } ?? [:]
    }

    /// The files of a result folder (Icônes d'app writes `<nom> (icônes d'app)/AppIcon.icns…`), so the next action
    /// gets the icons themselves.
    static func expandingFolders(_ files: [IntentFile]) -> [IntentFile] {
        files.flatMap { f -> [IntentFile] in
            guard let url = f.fileURL, url.isDirectory, url.pathExtension.isEmpty,
                  let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles),
                  !items.isEmpty else { return [f] }
            return items.sorted { $0.lastPathComponent < $1.lastPathComponent }.map(file)
        }
    }
}

// MARK: - Rogner

enum IntentCropMode: String, AppEnum {
    case margins, aspectRatio
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mode de rognage"
    static let caseDisplayRepresentations: [IntentCropMode: DisplayRepresentation] = [
        .margins: DisplayRepresentation(title: "Marges", subtitle: "Retirer des bandes sur les côtés, ou les bords vides"),
        .aspectRatio: DisplayRepresentation(title: "Proportions", subtitle: "Couper chaque fichier à un rapport largeur:hauteur"),
    ]
}

enum IntentCropAnchor: String, AppEnum {
    case center, top, bottom, left, right, smart
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Partie gardée"
    static let caseDisplayRepresentations: [IntentCropAnchor: DisplayRepresentation] = [
        .center: "Centre", .top: "Haut", .bottom: "Bas", .left: "Gauche", .right: "Droite",
        .smart: DisplayRepresentation(title: "Intelligent", subtitle: "La partie qui retient le regard"),
    ]
}

struct CropFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Rogner des images ou des PDF"
    static let description = IntentDescription(
        "Enlève des marges aux images (en pixels) et aux pages PDF (en millimètres), coupe leurs bords vides, ou les recadre à des proportions données, avec Forma. Le texte et les liens des PDF restent.",
        categoryName: "Image")
    static let openAppWhenRun = false

    @Parameter(title: "Fichiers", description: "Les images ou les PDF à rogner", supportedContentTypes: [.image, .pdf])
    var files: [IntentFile]

    @Parameter(title: "Mode", description: "Retirer des marges, ou couper chaque fichier à des proportions.", default: .margins)
    var mode: IntentCropMode

    @Parameter(title: "Proportions", description: "Largeur:hauteur visée, par exemple 9:16 ou 1:1.", default: "16:9")
    var ratio: String

    @Parameter(title: "Partie gardée", description: "Ce que garde un recadrage aux proportions. Intelligent garde la partie qui attire l'œil.",
               default: .center)
    var anchor: IntentCropAnchor

    @Parameter(title: "Couper les bords vides", description: "Images : jusqu'à la couleur des coins. PDF : jusqu'à l'encre.", default: false)
    var autoTrim: Bool

    @Parameter(title: "Tolérance des bords", description: "Écart de couleur accepté pour un bord vide, en % (0 à 50).",
               default: 5, inclusiveRange: (0, 50))
    var tolerance: Int

    @Parameter(title: "Haut", description: "Marge retirée en haut (px pour une image, mm pour un PDF).", default: 0)
    var top: Double

    @Parameter(title: "Bas", description: "Marge retirée en bas (px pour une image, mm pour un PDF).", default: 0)
    var bottom: Double

    @Parameter(title: "Gauche", description: "Marge retirée à gauche (px pour une image, mm pour un PDF).", default: 0)
    var left: Double

    @Parameter(title: "Droite", description: "Marge retirée à droite (px pour une image, mm pour un PDF).", default: 0)
    var right: Double

    static var parameterSummary: some ParameterSummary {
        When(\.$mode, .equalTo, .aspectRatio) {
            Summary("Rogner \(\.$files) en \(\.$mode) \(\.$ratio)") {
                \.$anchor
            }
        } otherwise: {
            Summary("Rogner \(\.$files) par \(\.$mode)") {
                \.$top
                \.$bottom
                \.$left
                \.$right
                \.$autoTrim
                \.$tolerance
            }
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        var o = CropOptions()
        switch mode {
        case .aspectRatio:
            guard let r = AspectRatio(ratio) else { throw ToolError("« \(ratio) » n'est pas une proportion : écrivez largeur:hauteur, par exemple 9:16.") }
            o.mode = .aspectRatio
            o.ratio = r.label
            o.anchor = CropAnchor(rawValue: anchor.rawValue) ?? .center
        case .margins:
            guard [top, bottom, left, right].allSatisfy({ $0 >= 0 && $0.isFinite }) else { throw ToolError("Les marges sont positives ou nulles.") }
            o.mode = .margins
            o.edges = CropEdges(top: top, bottom: bottom, left: left, right: right)
            o.autoTrim = autoTrim
            o.fuzz = tolerance
        }
        if let problem = o.problem { throw ToolError(problem + ".") }
        return .result(value: try await ToolIntentRunner.run(.crop, files: files, options: ToolIntentRunner.options(o)))
    }
}

// MARK: - Supprimer l'arrière-plan

struct RemoveBackgroundIntent: AppIntent {
    static let title: LocalizedStringResource = "Supprimer l'arrière-plan"
    static let description = IntentDescription(
        "Détoure le sujet de chaque image et rend une image transparente, sur ce Mac, avec Forma. Une image sans sujet net est laissée de côté.",
        categoryName: "Image")
    static let openAppWhenRun = false

    @Parameter(title: "Images", description: "Les images à détourer", supportedContentTypes: [.image])
    var images: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("Supprimer l'arrière-plan de \(\.$images)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: try await ToolIntentRunner.run(.removeBackground, files: images))
    }
}

// MARK: - Icônes d'app

struct AppIconsIntent: AppIntent {
    static let title: LocalizedStringResource = "Créer des icônes d'app"
    static let description = IntentDescription(
        "Fabrique les icônes d'une app à partir d'une seule image : macOS (.icns), Windows (.ico) et iOS (jeu d'icônes pour Xcode), avec Forma.",
        categoryName: "Image")
    static let openAppWhenRun = false

    @Parameter(title: "Image", description: "L'image de départ, carrée et d'au moins 1024 px de préférence",
               supportedContentTypes: [.image])
    var image: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Créer les icônes d'app de \(\.$image)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let made = try await ToolIntentRunner.run(.appIcons, files: [image])
        return .result(value: ToolIntentRunner.expandingFolders(made))
    }
}

// MARK: - Vectoriser

enum IntentVectorizeStyle: String, AppEnum {
    case logo, photo, blackWhite
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Style de tracé"
    static let caseDisplayRepresentations: [IntentVectorizeStyle: DisplayRepresentation] = [
        .logo: DisplayRepresentation(title: "Logo", subtitle: "Aplats nets : logos, icônes, illustrations"),
        .photo: DisplayRepresentation(title: "Photo", subtitle: "Dégradés fins, fichier plus lourd"),
        .blackWhite: DisplayRepresentation(title: "Noir et blanc", subtitle: "Deux tons : traits, signatures, scans"),
    ]
}

/// Not in the reference app's Shortcuts: Vectoriser.
struct VectorizeImagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Vectoriser des images"
    static let description = IntentDescription("Retrace chaque image en dessin vectoriel SVG, sur ce Mac, avec Forma.", categoryName: "Image")
    static let openAppWhenRun = false

    @Parameter(title: "Images", description: "Les images à retracer", supportedContentTypes: [.image])
    var images: [IntentFile]

    @Parameter(title: "Style", description: "Le genre d'image, qui règle la finesse du tracé", default: .logo)
    var style: IntentVectorizeStyle

    static var parameterSummary: some ParameterSummary {
        Summary("Vectoriser \(\.$images) en style \(\.$style)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        guard Vectorizer.isAvailable else { throw ToolError(Vectorizer.unavailableMessage) }
        return .result(value: try await ToolIntentRunner.run(.vectorize, files: images, options: ["style": .string(style.rawValue)]))
    }
}

// MARK: - Transcrire

enum IntentTranscriptFormat: String, AppEnum {
    case txt, srt, vtt
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Format de la transcription"
    static let caseDisplayRepresentations: [IntentTranscriptFormat: DisplayRepresentation] = [
        .txt: DisplayRepresentation(title: "TXT", subtitle: "Texte seul, en paragraphes"),
        .srt: DisplayRepresentation(title: "SRT", subtitle: "Sous-titres horodatés"),
        .vtt: DisplayRepresentation(title: "VTT", subtitle: "Sous-titres WebVTT, pour le web"),
    ]
}

enum IntentTranscriptionModel: String, AppEnum {
    case fast, highQuality
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Modèle de transcription"
    static let caseDisplayRepresentations: [IntentTranscriptionModel: DisplayRepresentation] = [
        .fast: DisplayRepresentation(title: "Rapide", subtitle: "Celui de macOS, sans téléchargement"),
        .highQuality: DisplayRepresentation(title: "Haute qualité", subtitle: "Whisper, 99 langues, à télécharger dans Forma"),
    ]
}

/// Languages offered in Shortcuts: « Automatique », then every language by its French name.
struct TranscriptionLanguageOptions: DynamicOptionsProvider {
    func results() async throws -> ItemCollection<String> {
        let items = ([TranscriptionLanguages.auto] + TranscriptionLanguages.sortedByName).map {
            IntentItem($0, title: "\(TranscriptionLanguages.name($0))")
        }
        return ItemCollection(sections: [ItemSection("Langues", items: items)])
    }
}

struct TranscribeIntent: AppIntent {
    static let title: LocalizedStringResource = "Transcrire de l'audio ou de la vidéo"
    static let description = IntentDescription(
        "Met par écrit ce qui est dit dans des fichiers audio et vidéo, sur ce Mac : rien n'est envoyé en ligne. Texte seul ou sous-titres. Un fichier sans parole ne donne rien.",
        categoryName: "Audio")
    static let openAppWhenRun = false

    @Parameter(title: "Fichiers", description: "Les fichiers audio ou vidéo à transcrire", supportedContentTypes: [.audio, .movie])
    var files: [IntentFile]

    @Parameter(title: "Format", default: .txt)
    var format: IntentTranscriptFormat

    @Parameter(title: "Langue", description: "La langue parlée. Automatique la reconnaît.", default: "auto",
               optionsProvider: TranscriptionLanguageOptions())
    var language: String

    @Parameter(title: "Modèle", description: "Vide : le modèle choisi dans l'outil Transcrire (Rapide au départ).")
    var model: IntentTranscriptionModel?

    @Parameter(title: "Noms et termes", description: "Noms propres et mots rares prononcés, séparés par des virgules, pour qu'ils soient bien écrits.")
    var terms: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Transcrire \(\.$files) en \(\.$format)") {
            \.$language
            \.$model
            \.$terms
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        guard let code = TranscriptionLanguages.normalize(language) else { throw ToolError("Langue inconnue : « \(language) ».") }
        var options: [String: JSONValue] = ["format": .string(format.rawValue), "language": .string(code)]
        if let model { options["model"] = .string(model.rawValue) }
        if let terms, !terms.trimmingCharacters(in: .whitespaces).isEmpty { options["terms"] = .string(terms) }
        do {
            return .result(value: try await ToolIntentRunner.run(.transcribe, files: files, options: options))
        } catch is ToolSkipped {
            // No speech anywhere: nothing written, which is not an error.
            return .result(value: [])
        }
    }
}

// MARK: - Télécharger une vidéo

enum IntentDownloadQuality: String, AppEnum {
    case best, p2160, p1440, p1080, p720, p480, p360, audioOnly
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Qualité"
    static let caseDisplayRepresentations: [IntentDownloadQuality: DisplayRepresentation] = [
        .best: "Meilleure", .p2160: "2160p (4K)", .p1440: "1440p", .p1080: "1080p", .p720: "720p", .p480: "480p", .p360: "360p",
        .audioOnly: DisplayRepresentation(title: "Audio seul", subtitle: "Un fichier M4A"),
    ]
}

/// Not in the reference app's Shortcuts: Télécharger une vidéo.
struct DownloadVideosIntent: AppIntent {
    static let title: LocalizedStringResource = "Télécharger des vidéos"
    static let description = IntentDescription(
        "Télécharge des vidéos à partir de leurs liens, lisibles par QuickTime, pour un usage personnel. Les contenus protégés contre la copie sont refusés.",
        categoryName: "Vidéo")
    static let openAppWhenRun = false

    @Parameter(title: "Liens", description: "Les adresses des pages des vidéos")
    var links: [URL]

    @Parameter(title: "Qualité", description: "La plus haute définition voulue", default: .best)
    var quality: IntentDownloadQuality

    @Parameter(title: "Transcription", description: "Ajoute une transcription : les sous-titres du site, sinon une transcription sur ce Mac.",
               default: false)
    var transcript: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Télécharger \(\.$links) en qualité \(\.$quality)") {
            \.$transcript
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let options: [String: JSONValue] = ["quality": .string(quality.rawValue), "includeTranscript": .bool(transcript)]
        return .result(value: try await ToolIntentRunner.run(.videoDownload, links: links, options: options))
    }
}
