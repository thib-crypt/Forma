import Foundation

// The tools of the main window's sidebar. Shared with the extensions and the tests (Foundation only).
//
// `ProcessMode` stays the engine of the existing pipeline (convert / compress / upscale), the history, the recipes and
// the extensions: a tool that is one of those modes bridges to it through `processMode`.

/// A group of tools in the sidebar. The first one is shown without a heading.
enum ToolSection: String, CaseIterable, Codable, Identifiable, Sendable {
    case general, image, video, audio, pdf
    var id: String { rawValue }

    /// Sidebar heading; `nil` for the untitled first group.
    var title: String? {
        switch self {
        case .general: nil
        case .image: "Image"
        case .video: "Vidéo"
        case .audio: "Audio"
        case .pdf: "PDF"
        }
    }

    /// The tools of this section, in sidebar order.
    var tools: [ToolID] { ToolID.allCases.filter { $0.section == self } }
}

/// How a tool treats its list: one result per file, several files into one, the pages of one PDF, or web links.
enum ToolShape: String, Codable, Sendable {
    case perFile, assemble, pages, links
}

/// What runs a tool (see `ToolID.engine`).
enum ToolEngine: Hashable, Sendable {
    case pipeline(ProcessMode)
    case runner
}

/// Every tool, declared in sidebar order (`allCases` is that order).
enum ToolID: String, CaseIterable, Codable, Identifiable, Sendable {
    case convert, compress, crop, transcribe
    case removeBackground, upscale, vectorize, appIcons
    case combineVideos, slideshow, videoDownload
    case mergeAudio, splitChapters
    case combinePDFs, splitPDF, organizePages, imagesToPDF

    var id: String { rawValue }

    var section: ToolSection {
        switch self {
        case .convert, .compress, .crop, .transcribe: .general
        case .removeBackground, .upscale, .vectorize, .appIcons: .image
        case .combineVideos, .slideshow, .videoDownload: .video
        case .mergeAudio, .splitChapters: .audio
        case .combinePDFs, .splitPDF, .organizePages, .imagesToPDF: .pdf
        }
    }

    var label: String {
        switch self {
        case .convert: "Convertir"
        case .compress: "Compresser"
        case .crop: "Rogner"
        case .transcribe: "Transcrire"
        case .removeBackground: "Supprimer le fond"
        case .upscale: "Agrandir"
        case .vectorize: "Vectoriser"
        case .appIcons: "Icônes d'app"
        case .combineVideos: "Assembler des vidéos"
        case .slideshow: "Diaporama"
        case .videoDownload: "Télécharger une vidéo"
        case .mergeAudio: "Fusionner l'audio"
        case .splitChapters: "Découper par chapitres"
        case .combinePDFs: "Combiner des PDF"
        case .splitPDF: "Diviser un PDF"
        case .organizePages: "Organiser les pages"
        case .imagesToPDF: "Images en PDF"
        }
    }

    /// SF Symbol of the sidebar row.
    var symbol: String {
        switch self {
        case .convert: "arrow.triangle.2.circlepath"
        case .compress: "arrow.down.right.and.arrow.up.left"
        case .crop: "crop"
        case .transcribe: "captions.bubble"
        case .removeBackground: "person.and.background.dotted"
        case .upscale: "arrow.up.left.and.arrow.down.right"
        case .vectorize: "point.3.connected.trianglepath.dotted"
        case .appIcons: "app.dashed"
        case .combineVideos: "film.stack"
        case .slideshow: "photo.on.rectangle.angled"
        case .videoDownload: "arrow.down.circle"
        case .mergeAudio: "waveform.badge.plus"
        case .splitChapters: "list.bullet.rectangle"
        case .combinePDFs: "doc.on.doc"
        case .splitPDF: "scissors"
        case .organizePages: "square.grid.2x2"
        case .imagesToPDF: "doc.richtext"
        }
    }

    /// Title of the empty state.
    var emptyTitle: String {
        switch self {
        case .convert, .compress: "Déposez vos fichiers ici"
        case .crop: "Déposez des images ou des PDF ici"
        case .transcribe: "Déposez de l'audio ou de la vidéo ici"
        case .removeBackground, .upscale, .vectorize, .imagesToPDF: "Déposez vos images ici"
        case .appIcons: "Déposez l'image de l'icône (1024 × 1024 px ou plus)"
        case .combineVideos: "Déposez vos vidéos ici"
        case .slideshow: "Déposez vos images et vidéos ici"
        case .videoDownload: "Ajoutez des liens vidéo"
        case .mergeAudio: "Déposez vos fichiers audio ici"
        case .splitChapters: "Déposez un livre audio ici"
        case .combinePDFs, .splitPDF: "Déposez vos PDF ici"
        case .organizePages: "Déposez un PDF ici"
        }
    }

    var shape: ToolShape {
        switch self {
        case .combineVideos, .slideshow, .mergeAudio, .combinePDFs, .imagesToPDF: .assemble
        case .organizePages: .pages
        case .videoDownload: .links
        default: .perFile
        }
    }

    /// Kinds of files the tool takes. `.document` covers PDF and vector sources.
    var accepts: Set<MediaKind> {
        switch self {
        case .convert, .compress: Set(MediaKind.allCases)
        case .crop: [.image, .document]
        case .transcribe: [.audio, .video]
        case .removeBackground, .upscale, .vectorize, .appIcons, .imagesToPDF: [.image]
        case .combineVideos: [.video]
        case .slideshow: [.image, .video]
        case .videoDownload: []
        case .mergeAudio, .splitChapters: [.audio]
        case .combinePDFs, .splitPDF, .organizePages: [.document]
        }
    }

    /// Whether the tool takes this file. Files of unknown type only go to the tools that take every kind.
    /// The PDF tools take PDF files only (not the PostScript sources that share their kind).
    func takes(_ url: URL) -> Bool {
        let input = FileDetection.classify(url)
        guard let kind = input.mediaKind else { return accepts == Set(MediaKind.allCases) }
        if takesPDFOnly { return input == .pdf }
        if self == .crop, kind == .document { return input == .pdf }   // images and PDF, not PostScript
        // These tools read images with macOS only: not SVG, nor the formats only ImageMagick reads (QOI, XCF, PSB…).
        if [.crop, .removeBackground, .vectorize, .appIcons].contains(self), input == .svg || input == .exotic { return false }
        return accepts.contains(kind)
    }

    var takesPDFOnly: Bool { [.combinePDFs, .splitPDF, .organizePages].contains(self) }

    /// Bridge to the pipeline for the tools that are one of its modes.
    var processMode: ProcessMode? {
        switch self {
        case .convert: .convert
        case .compress: .compress
        case .upscale: .upscale
        default: nil
        }
    }

    init(_ mode: ProcessMode) {
        switch mode {
        case .convert: self = .convert
        case .compress: self = .compress
        case .upscale: self = .upscale
        }
    }

    /// What runs the tool in this build: the registry of tools. `.pipeline` tools go through `Pipeline` (their
    /// `ProcessMode`); `.runner` tools have a `ToolRunner` in the app's `ToolRunners` (checked at launch in debug
    /// builds); `nil` means not built yet.
    var engine: ToolEngine? {
        switch self {
        case .convert, .compress, .upscale: processMode.map(ToolEngine.pipeline)
        case .combinePDFs, .splitPDF, .organizePages, .imagesToPDF: .runner
        case .combineVideos, .slideshow, .mergeAudio, .splitChapters: .runner
        case .crop, .removeBackground, .vectorize, .appIcons: .runner
        case .transcribe, .videoDownload: .runner
        default: nil
        }
    }

    /// Tools that work in this build. The sidebar, the shortcuts and the palette only show these.
    var isAvailable: Bool { engine != nil }

    static var available: [ToolID] { allCases.filter(\.isAvailable) }

    /// ⌘1…⌘9 go to the first nine available tools, in sidebar order.
    var shortcutDigit: Int? {
        guard let i = Self.available.firstIndex(of: self), i < 9 else { return nil }
        return i + 1
    }

    /// Words the ⌘K palette matches besides the label (accents and case are ignored).
    var keywords: [String] {
        switch self {
        case .convert: ["format", "exporter", "webp", "heic", "jpeg", "png", "mp4", "mp3", "pdf"]
        case .compress: ["poids", "taille", "réduire", "optimiser"]
        case .crop: ["recadrer", "marges", "ratio"]
        case .transcribe: ["sous-titres", "srt", "texte", "parole"]
        case .removeBackground: ["détourer", "arrière-plan", "transparent"]
        case .upscale: ["super-résolution", "ia", "agrandissement", "×4", "×2"]
        case .vectorize: ["svg", "tracer", "vecteur"]
        case .appIcons: ["icns", "ico", "appiconset", "icône"]
        case .combineVideos: ["concaténer", "joindre", "fusionner"]
        case .slideshow: ["photos", "film", "montage"]
        case .videoDownload: ["youtube", "lien", "url"]
        case .mergeAudio: ["livre audio", "m4b", "concaténer"]
        case .splitChapters: ["m4b", "chapitres", "livre audio"]
        case .combinePDFs: ["fusionner", "assembler"]
        case .splitPDF: ["extraire", "pages", "séparer"]
        case .organizePages: ["réordonner", "supprimer", "pivoter", "pages"]
        case .imagesToPDF: ["scanner", "album"]
        }
    }

    /// Case- and accent-insensitive match on the label and keywords, for the ⌘K palette.
    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return ([label] + keywords).contains { $0.range(of: q, options: options) != nil }
    }

    /// Unknown values (a newer Forma wrote them) fall back to Convertir instead of failing the whole decode.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ToolID(rawValue: raw) ?? .convert
    }
}
