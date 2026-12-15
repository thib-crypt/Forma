import AppIntents
import Foundation
import UniformTypeIdentifiers

// Shortcuts for the audio and video tools, on the pattern of ToolIntents.swift: each intent turns its parameters into
// the tool's options and lets `ToolIntentRunner` run the tool (saved options under the given ones, results next to the
// first file, history « Raccourci », undo). No App Shortcut: the app already has the 10 it is allowed.

// MARK: - Video

struct CombineVideosIntent: AppIntent {
    static let title: LocalizedStringResource = "Assembler des vidéos"
    static let description = IntentDescription("Met deux vidéos ou plus bout à bout, dans l'ordre reçu, avec Forma. Sans perte quand elles ont le même format ; sinon chacune est mise au format de la première.",
                                               categoryName: "Vidéo")
    static let openAppWhenRun = false

    @Parameter(title: "Vidéos", description: "Les vidéos à mettre bout à bout, dans l'ordre", supportedContentTypes: [.movie])
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("Assembler \(\.$files) en une seule vidéo")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        guard files.count >= 2 else { throw ToolError("Il faut au moins deux vidéos à assembler.") }
        return .result(value: try await ToolIntentRunner.single(.combineVideos, files: files))
    }
}

enum IntentSlideshowAspect: String, AppEnum {
    case auto, r16x9, r9x16, r1x1, r4x3, r3x2
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Format du diaporama"
    static let caseDisplayRepresentations: [IntentSlideshowAspect: DisplayRepresentation] = [
        .auto: DisplayRepresentation(title: "Automatique", subtitle: "16:9, ou 9:16 si la plupart des fichiers sont en hauteur"),
        .r16x9: "16:9", .r9x16: "9:16", .r1x1: "1:1 (carré)", .r4x3: "4:3", .r3x2: "3:2",
    ]
}

enum IntentSlideshowResolution: String, AppEnum {
    case p720, p1080, p2160, matchLargest
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Définition"
    static let caseDisplayRepresentations: [IntentSlideshowResolution: DisplayRepresentation] = [
        .p720: "720p", .p1080: "1080p", .p2160: "2160p (4K)",
        .matchLargest: DisplayRepresentation(title: "Taille d'origine", subtitle: "Celle de la plus grande image"),
    ]
}

enum IntentSlideshowFit: String, AppEnum {
    case fit, fill
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Cadrage"
    static let caseDisplayRepresentations: [IntentSlideshowFit: DisplayRepresentation] = [
        .fit: DisplayRepresentation(title: "Ajuster", subtitle: "Toute l'image, le fond autour"),
        .fill: DisplayRepresentation(title: "Remplir", subtitle: "L'image recadrée couvre tout le cadre"),
    ]
}

enum IntentSlideshowDevice: String, AppEnum {
    // Not `none`: `default: .none` would read as « no default ».
    case noDevice = "none", phone, mockup
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Appareil"
    static let caseDisplayRepresentations: [IntentSlideshowDevice: DisplayRepresentation] = [
        .noDevice: "Aucun",
        .phone: DisplayRepresentation(title: "Téléphone", subtitle: "Dessiné par Forma, avec la finition choisie dans la fenêtre"),
        .mockup: DisplayRepresentation(title: "Maquette", subtitle: "L'image d'un appareil dont l'écran est transparent ou uni"),
    ]
}

struct SlideshowIntent: AppIntent {
    static let title: LocalizedStringResource = "Faire un diaporama"
    static let description = IntentDescription("Fait une vidéo MP4 des images et des vidéos reçues, dans l'ordre, avec Forma. Les autres réglages (marge, fond, codec…) sont ceux de la fenêtre Diaporama.",
                                               categoryName: "Vidéo")
    static let openAppWhenRun = false

    @Parameter(title: "Images et vidéos", description: "Dans l'ordre où elles passeront", supportedContentTypes: [.image, .movie])
    var files: [IntentFile]

    @Parameter(title: "Secondes par image", description: "Durée d'affichage de chaque image. Une vidéo garde sa durée.",
               default: 3, inclusiveRange: (0.1, 600))
    var seconds: Double

    @Parameter(title: "Format", default: .auto)
    var aspect: IntentSlideshowAspect

    @Parameter(title: "Définition", default: .p1080)
    var resolution: IntentSlideshowResolution

    @Parameter(title: "Cadrage", default: .fit)
    var fit: IntentSlideshowFit

    @Parameter(title: "Garder le son des vidéos", default: true)
    var keepSound: Bool

    @Parameter(title: "Appareil", description: "Montrer chaque image dans un téléphone ou dans l'écran d'une maquette", default: .noDevice)
    var device: IntentSlideshowDevice

    @Parameter(title: "Maquette", description: "Image de l'appareil, pour « Maquette ». Vide : celle choisie dans la fenêtre.",
               supportedContentTypes: [.image])
    var mockup: IntentFile?

    static var parameterSummary: some ParameterSummary {
        Summary("Faire un diaporama de \(\.$files)") {
            \.$seconds
            \.$aspect
            \.$resolution
            \.$fit
            \.$keepSound
            \.$device
            \.$mockup
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        var options: [String: JSONValue] = [
            "secondsPerImage": .double(seconds), "aspect": .string(aspect.rawValue), "resolution": .string(resolution.rawValue),
            "fit": .string(fit.rawValue), "keepSound": .bool(keepSound), "device": .string(device.rawValue),
        ]
        if device == .mockup, let mockup, let url = try IntentRunner.urls(from: [mockup]).first {
            options["mockupPath"] = .string(url.path)
            options["mockupScreen"] = .null
        }
        return .result(value: try await ToolIntentRunner.single(.slideshow, files: files, options: options))
    }
}

// MARK: - Audio

enum IntentAudioFormat: String, AppEnum {
    case keep, m4b, m4a, mp3, flac, wav
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Format audio"
    static let caseDisplayRepresentations: [IntentAudioFormat: DisplayRepresentation] = [
        .keep: DisplayRepresentation(title: "Comme l'original", subtitle: "Sans ré-encodage quand c'est possible"),
        .m4b: DisplayRepresentation(title: "M4B", subtitle: "Livre audio, avec ses chapitres"),
        .m4a: "M4A (AAC)", .mp3: "MP3", .flac: DisplayRepresentation(title: "FLAC", subtitle: "Sans perte"), .wav: "WAV",
    ]
}

struct MergeAudioIntent: AppIntent {
    static let title: LocalizedStringResource = "Fusionner l'audio"
    static let description = IntentDescription("Réunit deux fichiers audio ou plus en un seul, dans l'ordre reçu, avec Forma. Sans ré-encodage quand ils ont le même format.",
                                               categoryName: "Audio")
    static let openAppWhenRun = false

    @Parameter(title: "Fichiers audio", description: "Les fichiers à réunir, dans l'ordre", supportedContentTypes: [.audio])
    var files: [IntentFile]

    @Parameter(title: "Ajouter des chapitres", description: "Un chapitre par fichier, nommé d'après ses étiquettes ou son nom. En M4B, on obtient un livre audio.",
               default: false)
    var chapters: Bool

    @Parameter(title: "Format", default: .keep)
    var format: IntentAudioFormat

    static var parameterSummary: some ParameterSummary {
        Summary("Fusionner \(\.$files) en un seul fichier") {
            \.$chapters
            \.$format
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        guard files.count >= 2 else { throw ToolError("Il faut au moins deux fichiers audio à fusionner.") }
        let options: [String: JSONValue] = ["addChapters": .bool(chapters), "format": .string(format.rawValue)]
        return .result(value: try await ToolIntentRunner.single(.mergeAudio, files: files, options: options))
    }
}

struct SplitChaptersIntent: AppIntent {
    static let title: LocalizedStringResource = "Découper par chapitres"
    static let description = IntentDescription("Crée un fichier par chapitre d'un livre audio (M4B, M4A…), avec son titre et son numéro, à côté de l'original, avec Forma. Un fichier sans chapitres est ignoré.",
                                               categoryName: "Audio")
    static let openAppWhenRun = false

    @Parameter(title: "Livres audio", description: "Les fichiers à découper à leurs chapitres", supportedContentTypes: [.audio])
    var files: [IntentFile]

    @Parameter(title: "Format", description: "« Comme l'original » copie les chapitres sans les ré-encoder", default: .keep)
    var format: IntentAudioFormat

    static var parameterSummary: some ParameterSummary {
        Summary("Découper \(\.$files) par chapitres") { \.$format }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: try await ToolIntentRunner.run(.splitChapters, files: files, options: ["format": .string(format.rawValue)]))
    }
}
