import Foundation

// Forma 2.0, lot 7: setting types and pure rules (Foundation only, shared with the tests).

// MARK: - Metadata categories

/// What « Choisir quoi garder » offers. Each image property belongs to exactly one category.
enum MetadataCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case location, camera, dateTime, copyright, colorProfile, orientation, identifiers, thumbnail
    var id: String { rawValue }
    var label: String {
        switch self {
        case .location: "Position"
        case .camera: "Appareil et prise de vue"
        case .dateTime: "Date et heure"
        case .copyright: "Copyright et auteur"
        case .colorProfile: "Profil colorimétrique (ICC)"
        case .orientation: "Orientation"
        case .identifiers: "Numéros de série et propriétaire"
        case .thumbnail: "Vignette intégrée"
        }
    }
    var help: String {
        switch self {
        case .location: "Coordonnées GPS et lieu (ville, pays)."
        case .camera: "Marque, modèle, objectif, ouverture, vitesse, ISO."
        case .dateTime: "Date de prise de vue et de numérisation."
        case .copyright: "Mention de copyright, auteur, crédit, légende, mots-clés."
        case .colorProfile: "Sans lui, l'image est ramenée en sRGB."
        case .orientation: "Sans elle, l'image est redressée dans les pixels."
        case .identifiers: "Numéros de série du boîtier et de l'objectif, nom du propriétaire, données propres à Apple."
        case .thumbnail: "Petite image d'aperçu enregistrée dans le fichier."
        }
    }
    var symbol: String {
        switch self {
        case .location: "location"
        case .camera: "camera"
        case .dateTime: "calendar"
        case .copyright: "c.circle"
        case .colorProfile: "paintpalette"
        case .orientation: "rotate.right"
        case .identifiers: "number"
        case .thumbnail: "photo"
        }
    }

    /// « Essentiel seulement »: orientation, color profile, copyright, camera and date; no location, serial numbers or thumbnail.
    static let essential: Set<MetadataCategory> = [.camera, .dateTime, .copyright, .colorProfile, .orientation]
}

extension MetadataMode {
    /// The categories this mode keeps (`custom` is the « Choisir quoi garder » selection).
    func keptCategories(custom: Set<MetadataCategory>) -> Set<MetadataCategory> {
        switch self {
        case .keepAll: Set(MetadataCategory.allCases)
        case .keepEssential: MetadataCategory.essential
        case .stripAll: []
        case .custom: custom
        }
    }
}

/// Sorts image properties (ImageIO dictionaries, by their string names) into categories and filters them.
enum MetadataFilter {
    static let exif = "{Exif}", tiff = "{TIFF}", gps = "{GPS}", iptc = "{IPTC}", exifAux = "{ExifAux}", makerApple = "{MakerApple}"
    /// Dictionaries that carry metadata (the others describe the pixels and are left to the encoder).
    static let dictionaries = [exif, tiff, gps, iptc, exifAux, makerApple]

    private static let dateKeys: Set<String> = [
        "DateTimeOriginal", "DateTimeDigitized", "SubsecTime", "SubsecTimeOriginal", "SubsecTimeDigitized",
        "OffsetTime", "OffsetTimeOriginal", "OffsetTimeDigitized", "DateTime",
        "DateCreated", "TimeCreated", "DigitalCreationDate", "DigitalCreationTime",
    ]
    private static let identifierKeys: Set<String> = [
        "BodySerialNumber", "LensSerialNumber", "CameraOwnerName", "ImageUniqueID",
        "SerialNumber", "OwnerName", "ImageNumber", "HostComputer",
    ]
    private static let iptcLocationKeys: Set<String> = [
        "City", "Province/State", "Country/PrimaryLocationName", "Country/PrimaryLocationCode", "SubLocation",
    ]
    private static let tiffRightsKeys: Set<String> = ["Copyright", "Artist", "ImageDescription"]

    /// Category of a property, given the name of its dictionary and its key.
    static func category(dictionary: String, key: String) -> MetadataCategory {
        if key == "Orientation" { return .orientation }
        switch dictionary {
        case gps: return .location
        case makerApple: return .identifiers
        case iptc:
            if iptcLocationKeys.contains(key) { return .location }
            if dateKeys.contains(key) { return .dateTime }
            return .copyright
        default:
            if dateKeys.contains(key) { return .dateTime }
            if identifierKeys.contains(key) { return .identifiers }
            if dictionary == tiff, tiffRightsKeys.contains(key) { return .copyright }
            return .camera
        }
    }

    /// The metadata dictionaries of `source` reduced to the kept categories. Other top-level properties are not copied.
    static func filter(_ source: [String: Any], keep: Set<MetadataCategory>) -> [String: Any] {
        var out: [String: Any] = [:]
        for name in dictionaries {
            guard let dict = source[name] as? [String: Any] else { continue }
            let kept = dict.filter { keep.contains(category(dictionary: name, key: $0.key)) }
            if !kept.isEmpty { out[name] = kept }
        }
        return out
    }
}

// MARK: - Watermarks

/// Where a watermark sits, on a 3 × 3 grid.
enum WatermarkAnchor: String, Codable, CaseIterable, Identifiable, Sendable {
    case topLeading, top, topTrailing, leading, center, trailing, bottomLeading, bottom, bottomTrailing
    var id: String { rawValue }
    /// 0 = left, 1 = middle, 2 = right.
    var column: Int { [0, 1, 2, 0, 1, 2, 0, 1, 2][Self.allCases.firstIndex(of: self)!] }
    /// 0 = top, 1 = middle, 2 = bottom.
    var row: Int { Self.allCases.firstIndex(of: self)! / 3 }
    var label: String {
        switch self {
        case .topLeading: "En haut à gauche"
        case .top: "En haut"
        case .topTrailing: "En haut à droite"
        case .leading: "À gauche"
        case .center: "Au centre"
        case .trailing: "À droite"
        case .bottomLeading: "En bas à gauche"
        case .bottom: "En bas"
        case .bottomTrailing: "En bas à droite"
        }
    }
}

enum WatermarkMarginUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Pixels of the image.
    case pixels
    /// Percent of the image's shortest side (Forma ≤ 1.5 watermark).
    case percent
    var id: String { rawValue }
    var label: String { self == .pixels ? "px" : "%" }
}

enum WatermarkScaleBase: String, Codable, CaseIterable, Identifiable, Sendable {
    case height, width
    var id: String { rawValue }
    var label: String { self == .height ? "de la hauteur" : "de la largeur" }
}

/// One watermark of the library (Settings › Filigrane).
struct WatermarkPreset: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var imagePath: String
    var anchor: WatermarkAnchor = .bottomTrailing
    /// Repeats the watermark over the whole image (anchor ignored).
    var tiled = false
    var marginX: Double = 24
    var marginY: Double = 24
    var marginUnit: WatermarkMarginUnit = .pixels
    /// 0…1.
    var opacity: Double = 0.7
    /// Size as a share of the image (`scaleBase`); nil = the watermark's own pixel size.
    var scale: Double? = 0.12
    var scaleBase: WatermarkScaleBase = .height
    var applyToVideos = false

    init(id: UUID = UUID(), name: String, imagePath: String) {
        self.id = id; self.name = name; self.imagePath = imagePath
    }

    enum CodingKeys: String, CodingKey {
        case id, name, imagePath, anchor, tiled, marginX, marginY, marginUnit, opacity, scale, scaleBase, applyToVideos
    }

    /// Tolerant: a field added later never makes the library unreadable (it is an array, not merged over defaults).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WatermarkPreset(name: "", imagePath: "")
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Filigrane"
        imagePath = try c.decodeIfPresent(String.self, forKey: .imagePath) ?? ""
        anchor = (try? c.decodeIfPresent(WatermarkAnchor.self, forKey: .anchor)) ?? d.anchor
        tiled = try c.decodeIfPresent(Bool.self, forKey: .tiled) ?? d.tiled
        marginX = try c.decodeIfPresent(Double.self, forKey: .marginX) ?? d.marginX
        marginY = try c.decodeIfPresent(Double.self, forKey: .marginY) ?? d.marginY
        marginUnit = (try? c.decodeIfPresent(WatermarkMarginUnit.self, forKey: .marginUnit)) ?? d.marginUnit
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? d.opacity
        scale = c.contains(.scale) ? try c.decodeIfPresent(Double.self, forKey: .scale) : d.scale
        scaleBase = (try? c.decodeIfPresent(WatermarkScaleBase.self, forKey: .scaleBase)) ?? d.scaleBase
        applyToVideos = try c.decodeIfPresent(Bool.self, forKey: .applyToVideos) ?? d.applyToVideos
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(imagePath, forKey: .imagePath)
        try c.encode(anchor, forKey: .anchor)
        try c.encode(tiled, forKey: .tiled)
        try c.encode(marginX, forKey: .marginX)
        try c.encode(marginY, forKey: .marginY)
        try c.encode(marginUnit, forKey: .marginUnit)
        try c.encode(opacity, forKey: .opacity)
        try c.encode(scale, forKey: .scale)    // null = own size, kept explicitly
        try c.encode(scaleBase, forKey: .scaleBase)
        try c.encode(applyToVideos, forKey: .applyToVideos)
    }

    /// Size of the watermark drawn on an image of `imageW` × `imageH`, for a mark of `markW` × `markH` pixels.
    func drawSize(imageW: Double, imageH: Double, markW: Double, markH: Double) -> (w: Double, h: Double) {
        guard markW > 0, markH > 0 else { return (0, 0) }
        guard let scale else { return (markW, markH) }
        switch scaleBase {
        case .height:
            let h = max(4, imageH * scale)
            return (h * markW / markH, h)
        case .width:
            let w = max(4, imageW * scale)
            return (w, w * markH / markW)
        }
    }

    /// Margins in pixels of the image.
    func margins(imageW: Double, imageH: Double) -> (x: Double, y: Double) {
        switch marginUnit {
        case .pixels: return (marginX, marginY)
        case .percent:
            let side = min(imageW, imageH)
            return (side * marginX / 100, side * marginY / 100)
        }
    }

    /// Frame of the watermark (origin at the top left of the image), or nil when tiled.
    func frame(imageW: Double, imageH: Double, markW: Double, markH: Double) -> (x: Double, y: Double, w: Double, h: Double)? {
        guard !tiled else { return nil }
        let (w, h) = drawSize(imageW: imageW, imageH: imageH, markW: markW, markH: markH)
        let (mx, my) = margins(imageW: imageW, imageH: imageH)
        let x: Double = switch anchor.column { case 0: mx; case 1: (imageW - w) / 2; default: imageW - w - mx }
        let y: Double = switch anchor.row { case 0: my; case 1: (imageH - h) / 2; default: imageH - h - my }
        return (x, y, w, h)
    }

    /// The Forma ≤ 1.5 single watermark (position name, size as a share of the width, margin as a share of the shortest
    /// side) as a library entry, with nothing lost.
    static func migrated(imagePath: String, position: String, opacity: Double, relativeSize: Double, margin: Double,
                         applyToVideos: Bool, id: UUID = UUID()) -> WatermarkPreset {
        var p = WatermarkPreset(id: id, name: URL(fileURLWithPath: imagePath).deletingPathExtension().lastPathComponent,
                                imagePath: imagePath)
        let anchors: [String: WatermarkAnchor] = [
            "topLeft": .topLeading, "top": .top, "topRight": .topTrailing, "left": .leading, "center": .center,
            "right": .trailing, "bottomLeft": .bottomLeading, "bottom": .bottom, "bottomRight": .bottomTrailing,
        ]
        p.tiled = position == "tiled"
        p.anchor = anchors[position] ?? (p.tiled ? .center : .bottomTrailing)
        p.opacity = opacity
        p.scale = relativeSize
        p.scaleBase = .width
        p.marginUnit = .percent
        p.marginX = margin * 100
        p.marginY = margin * 100
        p.applyToVideos = applyToVideos
        if p.name.isEmpty { p.name = "Filigrane" }
        return p
    }
}

// MARK: - Icons

/// Which picture of a multi-size icon (.icns, .ico) a conversion keeps.
enum IconExtractSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case largest, all, px1024, px512, px256, px128, px64, px32, px16
    var id: String { rawValue }
    var pixels: Int? { Int(rawValue.dropFirst(2)) }
    var label: String {
        switch self {
        case .largest: "La plus grande"
        case .all: "Toutes les tailles"
        default: "\(pixels ?? 0) px"
        }
    }

    /// Index of the picture to keep among `widths` (one per picture), nil for `all` or no picture.
    func pick(_ widths: [Int]) -> Int? {
        guard !widths.isEmpty, self != .all else { return nil }
        let largest = widths.indices.max { widths[$0] < widths[$1] }!
        guard let n = pixels else { return largest }
        if let exact = widths.firstIndex(of: n) { return exact }
        // The smallest picture larger than asked (downscaled later), else the largest one.
        return widths.indices.filter { widths[$0] > n }.min { widths[$0] < widths[$1] } ?? largest
    }
}

// MARK: - Cover art

enum CoverArtNames {
    static let defaultList = "cover.jpg folder.jpg front.jpg"
    /// Output formats that can hold cover art.
    static let formats: Set<String> = ["MP3", "M4A", "M4B", "AAC", "ALAC", "M4R", "FLAC"]

    /// File names, in order, from a list separated by spaces, commas or new lines.
    static func parse(_ list: String) -> [String] {
        list.components(separatedBy: CharacterSet(charactersIn: " ,;\n\t")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Names 1.x also looked for, kept while the list is the default one.
    static let legacyExtras = ["artwork", "album", "albumart"]

    /// The names to look for: the list, plus the 1.x names when it is the default list.
    static func names(from list: String) -> [String] {
        let names = parse(list)
        return names == parse(defaultList) ? names + legacyExtras : names
    }

    /// First file of `names` present in `directory` (case-insensitive). A name without extension, or with a picture
    /// extension (`cover.jpg`), matches .jpg, .jpeg and .png, the exact name first.
    static func find(in directoryListing: [String], names: [String]) -> String? {
        let lower = Dictionary(directoryListing.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        let pictures = ["jpg", "jpeg", "png"]
        // Exact names first, in order; then the same names in another picture format (cover.png for cover.jpg).
        for name in names { if let hit = lower[name.lowercased()] { return hit } }
        for name in names {
            let n = name.lowercased(), ext = (n as NSString).pathExtension
            guard ext.isEmpty || pictures.contains(ext) else { continue }
            let stem = ext.isEmpty ? n : (n as NSString).deletingPathExtension
            for e in pictures { if let hit = lower["\(stem).\(e)"] { return hit } }
        }
        return nil
    }
}

// MARK: - Default format rules

/// Rules « format d'entrée → format de sortie » of Settings › Sortie, and the format a newly dropped file gets.
enum FormatRules {
    /// Output id of a rule that keeps the input format.
    static let keep = "KEEP"

    enum Outcome: Equatable {
        case none
        case keep
        case format(String)
    }

    /// The rule for an extension (`rules` = input extension → output id, first match wins).
    static func outcome(for ext: String, rules: [(input: String, output: String)]) -> Outcome {
        let e = ext.lowercased()
        guard let r = rules.first(where: { $0.input.lowercased() == e }) else { return .none }
        return r.output == keep ? .keep : .format(r.output)
    }

    /// The per-file format a file dropped in Convertir starts with: nil follows the format chosen in the bar.
    /// Order: a rule for its extension (applied when it runs, so nothing is set here), then, for images,
    /// « Convertir les images déposées en » when it names a format, then the last format used for that extension.
    static func initialOverride(ext: String, isImage: Bool, rules: [(input: String, output: String)],
                                droppedImageTarget: String, lastUsed: [String: String]) -> String? {
        guard outcome(for: ext, rules: rules) == .none else { return nil }
        if isImage, !droppedImageTarget.isEmpty { return droppedImageTarget }
        return lastUsed[ext.lowercased()]
    }
}
