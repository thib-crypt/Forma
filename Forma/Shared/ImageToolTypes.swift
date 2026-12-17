import Foundation

// Pure parts of the image tools (Foundation only: shared with the extensions and the tests): options, geometry of the
// crops, edge detection on a bitmap, icon sizes and the `Contents.json` of an iOS icon set, output names. The engines
// that use them are in Engines/ (ImageTools, VisionTools, IconMaker, Vectorizer), the windows in Tools/<Tool>/.

// MARK: - Rogner

enum CropMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case margins, aspectRatio
    var id: String { rawValue }
    var label: String { self == .margins ? "Marges" : "Proportions" }
}

/// Which part an aspect-ratio crop keeps. Top and bottom matter when the crop cuts the height, left and right when it
/// cuts the width; the other axis stays centred. `smart` keeps the area that draws the eye (Vision saliency).
enum CropAnchor: String, Codable, CaseIterable, Identifiable, Sendable {
    case center, top, bottom, left, right, smart
    var id: String { rawValue }
    var label: String {
        switch self {
        case .center: "Centre"
        case .top: "Haut"
        case .bottom: "Bas"
        case .left: "Gauche"
        case .right: "Droite"
        case .smart: "Intelligent"
        }
    }
}

/// Margins to take off each side: pixels for an image, millimetres for a PDF page.
struct CropEdges: Codable, Equatable, Sendable {
    var top = 0.0
    var bottom = 0.0
    var left = 0.0
    var right = 0.0

    var isZero: Bool { top <= 0 && bottom <= 0 && left <= 0 && right <= 0 }
    var isValid: Bool { [top, bottom, left, right].allSatisfy { $0 >= 0 && $0.isFinite } }
}

/// Width : height, in whole numbers ("16:9").
struct AspectRatio: Equatable, Hashable, Sendable {
    var width: Int
    var height: Int

    init(_ width: Int, _ height: Int) { self.width = width; self.height = height }

    /// "16:9", also "16x9", "16/9" or "16 × 9". Whole numbers only, each 1…10 000.
    init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        let parts = t.split(whereSeparator: { ":xX/×".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), (1...10_000).contains(w), (1...10_000).contains(h) else {
            return nil
        }
        width = w; height = h
    }

    var label: String { "\(width):\(height)" }
    var swapped: AspectRatio { AspectRatio(height, width) }
    var value: Double { Double(width) / Double(height) }

    /// Ratios offered in the options popover.
    static let common: [AspectRatio] = [AspectRatio(1, 1), AspectRatio(4, 3), AspectRatio(3, 2), AspectRatio(16, 9),
                                        AspectRatio(3, 4), AspectRatio(2, 3), AspectRatio(9, 16), AspectRatio(4, 5)]
}

struct CropOptions: Codable, Equatable, Sendable {
    var mode: CropMode = .margins
    /// Pixels for images, millimetres for PDF pages.
    var edges = CropEdges()
    /// Trim the blank border: images to the colour of their corners, PDF pages to their ink.
    var autoTrim = false
    /// Auto-trim colour tolerance, in percent (0…50).
    var fuzz = 5
    /// "W:H", stored as text (an enum with a payload would break the preferences' tolerant decoding).
    var ratio = "16:9"
    var anchor: CropAnchor = .center

    static let fuzzRange = 0...50
    var clampedFuzz: Int { min(max(fuzz, Self.fuzzRange.lowerBound), Self.fuzzRange.upperBound) }
    var aspectRatio: AspectRatio? { AspectRatio(ratio) }

    /// Why these options crop nothing, or nil when they do something.
    var problem: String? {
        switch mode {
        case .margins:
            if !edges.isValid { return "Les marges doivent être positives ou nulles" }
            if edges.isZero && !autoTrim { return "Indiquez une marge ou activez le rognage automatique" }
        case .aspectRatio:
            if aspectRatio == nil { return "Proportions invalides : écrivez L:H, par exemple 9:16" }
        }
        return nil
    }
}

/// Crop rectangles. Every rectangle here is in the upright image (or page) with its origin at the **top left**, y going
/// down, as the user sees it. The engines convert to their own spaces.
enum CropGeometry {
    /// What is left once `edges` are taken off a `size` area; nil when nothing would remain.
    static func margins(_ size: CGSize, _ edges: CropEdges) -> CGRect? {
        // Checked on the raw values: CGRect makes a negative width positive (margins larger than the image).
        let w = size.width - edges.left - edges.right, h = size.height - edges.top - edges.bottom
        guard w >= 1, h >= 1, edges.left >= 0, edges.top >= 0, edges.right >= 0, edges.bottom >= 0 else { return nil }
        return CGRect(x: edges.left, y: edges.top, width: w, height: h)
    }

    /// The largest `ratio` rectangle inside `size`, placed by `anchor`. `salient` (top-left space too) centres the
    /// smart crop on what draws the eye; without it the smart crop is centred. Whole pixels when `integral`.
    static func aspect(_ size: CGSize, ratio: AspectRatio, anchor: CropAnchor, salient: CGRect? = nil,
                       integral: Bool = true) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        var w = size.width, h = size.height
        if size.width / size.height > ratio.value { w = size.height * ratio.value } else { h = size.width / ratio.value }
        if integral {
            w = max(1, min(size.width, w.rounded()))
            h = max(1, min(size.height, h.rounded()))
        }
        let spareX = size.width - w, spareY = size.height - h
        var x = spareX / 2, y = spareY / 2
        switch anchor {
        case .center: break
        case .top: y = 0
        case .bottom: y = spareY
        case .left: x = 0
        case .right: x = spareX
        case .smart:
            if let s = salient, !s.isEmpty {
                x = min(max(s.midX - w / 2, 0), spareX)
                y = min(max(s.midY - h / 2, 0), spareY)
            }
        }
        if integral { x = x.rounded(); y = y.rounded() }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// The crop of an image or a page in margins mode: the margins first, then the trim inside what is left.
    /// `trimmed` is the content box found by auto-trim (same space), or nil when off or when nothing was found.
    static func marginsCrop(_ size: CGSize, edges: CropEdges, trimmed: CGRect?) -> CGRect? {
        guard let kept = margins(size, edges) else { return nil }
        guard let t = trimmed else { return kept }
        let r = kept.intersection(t)
        return r.isNull || r.width < 1 || r.height < 1 ? kept : r
    }

    /// Millimetres → PostScript points.
    static func points(mm: Double) -> Double { mm * 72 / 25.4 }
    static func millimetres(points: Double) -> Double { points * 25.4 / 72 }

    /// Size of a page box as the reader sees it, turned by `rotation` degrees clockwise.
    static func visualSize(_ box: CGRect, rotation: Int) -> CGSize {
        normalized(rotation) % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    /// A rectangle given as the reader sees the page (top-left origin, page turned by `rotation` degrees clockwise)
    /// → the same area in PDF page space (bottom-left origin, y up, unrotated), inside `box`.
    static func pageRect(visual r: CGRect, box: CGRect, rotation: Int) -> CGRect {
        switch normalized(rotation) {
        case 90:
            return CGRect(x: box.minX + r.minY, y: box.minY + r.minX, width: r.height, height: r.width)
        case 180:
            return CGRect(x: box.maxX - r.maxX, y: box.minY + r.minY, width: r.width, height: r.height)
        case 270:
            return CGRect(x: box.maxX - r.maxY, y: box.maxY - r.maxX, width: r.height, height: r.width)
        default:
            return CGRect(x: box.minX + r.minX, y: box.maxY - r.maxY, width: r.width, height: r.height)
        }
    }

    /// The inverse of `pageRect`: a page-space rectangle as the reader sees it.
    static func visualRect(page r: CGRect, box: CGRect, rotation: Int) -> CGRect {
        switch normalized(rotation) {
        case 90:
            return CGRect(x: r.minY - box.minY, y: r.minX - box.minX, width: r.height, height: r.width)
        case 180:
            return CGRect(x: box.maxX - r.maxX, y: r.minY - box.minY, width: r.width, height: r.height)
        case 270:
            return CGRect(x: box.maxY - r.maxY, y: box.maxX - r.maxX, width: r.height, height: r.width)
        default:
            return CGRect(x: r.minX - box.minX, y: box.maxY - r.maxY, width: r.width, height: r.height)
        }
    }

    static func normalized(_ rotation: Int) -> Int { ((rotation % 360) + 360) % 360 }

    /// Whether a PDF annotation counts as ink for the trim of its page: what a reader shows on the page (a signature,
    /// a note, a stamp, a shape, a form field…). Links (invisible areas), the pop-up windows of notes (shown only once
    /// opened) and hidden annotations do not.
    static func annotationCountsAsInk(type: String?, hidden: Bool) -> Bool {
        guard !hidden else { return false }
        guard let t = type?.lowercased() else { return true }
        return t != "link" && t != "popup"
    }
}

// MARK: - Files with several images

/// What the images of a file with several images are, from its type (as ImageIO names it) and the dictionaries of its
/// file-level properties. Decides how the image tools read it: Rogner keeps every frame or page, the others take the
/// main image.
enum ImageFrames: Equatable, Sendable {
    /// One picture: a single image, or a container whose other images are not part of it (only the main one counts).
    case single
    /// Frames of an animation (GIF, APNG, animated WebP, HEIC and AVIF sequences): one canvas, frames of its size.
    case animation
    /// Pages of a document (multi-page TIFF): each one a picture of its own, maybe of its own size.
    case pages
    /// The same picture at several sizes (.icns, .ico): only the largest counts.
    case sizes

    static func kind(type: String?, count: Int, fileKeys: Set<String> = []) -> ImageFrames {
        guard count > 1, let type else { return .single }
        switch type {
        case "com.compuserve.gif", "public.png", "org.webmproject.webp", "public.heics", "public.avis":
            return .animation
        case "public.heic", "public.heif", "public.avif":
            return fileKeys.contains("{HEICS}") || fileKeys.contains("{AVIS}") ? .animation : .single
        case "public.tiff":
            return .pages
        case "com.apple.icns", "com.microsoft.ico", "com.microsoft.cur":
            return .sizes
        default:
            return .single
        }
    }

    /// The type to write a cropped animation in: GIF and HEIC sequences stay as they are, the others become APNG
    /// (ImageIO cannot write animated WebP or AVIF).
    static func animationWriterType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "gif": "com.compuserve.gif"
        case "heic", "heics", "heif": "public.heics"
        default: "public.png"
        }
    }
}

/// Delays and loops of an animation, carried from the format read to the format written. GIF, APNG, animated WebP and
/// HEIC/AVIF sequences use the same names, each in its own dictionary, and a writer only reads its own: without this, an
/// animated WebP cropped to APNG plays at 0.1 s a frame.
enum AnimationTiming {
    /// ImageIO's animation dictionaries (`kCGImagePropertyGIFDictionary`…), as ImageIO names them.
    static let dictionaries = ["{GIF}", "{PNG}", "{WebP}", "{HEICS}", "{AVIS}"]
    static let frameKeys = ["DelayTime", "UnclampedDelayTime"]
    static let loopKey = "LoopCount"

    /// The dictionary a writer reads its timing from.
    static func dictionary(forWriter type: String) -> String? {
        switch type {
        case "com.compuserve.gif": "{GIF}"
        case "public.png": "{PNG}"
        case "public.heics": "{HEICS}"
        default: nil
        }
    }

    /// Properties of one frame for the writer: the source frame's, without its size, its delays in the writer's
    /// dictionary.
    static func frame(_ source: [String: Any], writer type: String) -> [String: Any] {
        var p = source
        p["PixelWidth"] = nil
        p["PixelHeight"] = nil
        guard let target = dictionary(forWriter: type) else { return p }
        var timing = p[target] as? [String: Any] ?? [:]
        for d in dictionaries where d != target {
            guard let other = p.removeValue(forKey: d) as? [String: Any] else { continue }
            for k in frameKeys where timing[k] == nil { timing[k] = other[k] }
        }
        if !timing.isEmpty { p[target] = timing }
        return p
    }

    /// Properties of the whole file for the writer: the loop count only, in the writer's dictionary. The source's
    /// canvas size and frame list no longer apply once cropped.
    static func file(_ source: [String: Any], writer type: String) -> [String: Any] {
        guard let target = dictionary(forWriter: type) else { return [:] }
        for d in [target] + dictionaries {
            if let loops = (source[d] as? [String: Any])?[loopKey] { return [target: [loopKey: loops]] }
        }
        return [:]
    }
}

// MARK: - Edge detection (auto-trim)

/// Bounding boxes on 8-bit bitmaps, rows from the top. Shared by the window's preview and the engine.
enum EdgeDetection {
    /// Maximum colour distance (0…255) for a tolerance in percent.
    static func threshold(fuzz: Int) -> Int {
        Int((Double(min(max(fuzz, 0), 100)) * 255 / 100).rounded())
    }

    /// The box of what differs from the border colour in an RGBA bitmap (4 bytes a pixel, any alpha convention, row 0
    /// at the top). The border colour is the one most corners share (the top-left one when they all differ). A pixel
    /// belongs to the content when one channel (alpha included) differs by more than the tolerance. Returns nil when
    /// the whole bitmap is border (nothing to keep) — the caller then leaves the image alone.
    static func contentBox(rgba p: [UInt8], width w: Int, height h: Int, bytesPerRow: Int? = nil, fuzz: Int) -> CGRect? {
        guard w > 0, h > 0 else { return nil }
        let bpr = bytesPerRow ?? w * 4
        guard p.count >= bpr * (h - 1) + w * 4 else { return nil }
        func px(_ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
            let i = y * bpr + x * 4
            return (Int(p[i]), Int(p[i + 1]), Int(p[i + 2]), Int(p[i + 3]))
        }
        let limit = threshold(fuzz: fuzz)
        func near(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int)) -> Bool {
            abs(a.0 - b.0) <= limit && abs(a.1 - b.1) <= limit && abs(a.2 - b.2) <= limit && abs(a.3 - b.3) <= limit
        }
        let corners = [px(0, 0), px(w - 1, 0), px(0, h - 1), px(w - 1, h - 1)]
        let border = corners.max { a, b in
            corners.filter { near($0, a) }.count < corners.filter { near($0, b) }.count
        } ?? corners[0]
        let reference = corners.filter { near($0, border) }.count >= 2 ? border : corners[0]

        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = y * bpr
            var x = 0
            while x < w {
                let i = row + x * 4
                if abs(Int(p[i]) - reference.0) > limit || abs(Int(p[i + 1]) - reference.1) > limit
                    || abs(Int(p[i + 2]) - reference.2) > limit || abs(Int(p[i + 3]) - reference.3) > limit {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                    // Inside the known box, only its right edge can still grow on this row.
                    if x < maxX { x = maxX }
                }
                x += 1
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// The box of the ink on a grey page bitmap (1 byte a pixel, white = paper, row 0 at the top): pixels darker than
    /// the tolerance allows. Nil for a blank page.
    static func inkBox(gray p: [UInt8], width w: Int, height h: Int, bytesPerRow: Int? = nil, fuzz: Int) -> CGRect? {
        guard w > 0, h > 0 else { return nil }
        let bpr = bytesPerRow ?? w
        guard p.count >= bpr * (h - 1) + w else { return nil }
        let limit = 255 - threshold(fuzz: max(1, fuzz))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = y * bpr
            for x in 0..<w where Int(p[row + x]) < limit {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}

// MARK: - Supprimer l'arrière-plan

enum CutoutFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case png, heic
    var id: String { rawValue }
    var ext: String { rawValue }
    var label: String { self == .png ? "PNG" : "HEIC" }
    var uti: String { self == .png ? "public.png" : "public.heic" }
}

struct RemoveBackgroundOptions: Codable, Equatable, Sendable {
    /// Forma: crop the result to the subject (with a small margin) instead of keeping the whole canvas.
    var cropToSubject = false
    /// Forma: fill the background with this colour ("#RRGGBB") instead of leaving it transparent. Empty = transparent.
    var background = ""
    /// PNG (the reference app's only output) or HEIC, both with transparency.
    var format: CutoutFormat = .png

    /// The fill colour as 0…1 components, or nil for a transparent background.
    var backgroundRGB: (r: Double, g: Double, b: Double)? { HexColor.unit(background) }
}

// MARK: - Agrandir

enum UpscaleFactor: Int, Codable, CaseIterable, Identifiable, Sendable {
    case x2 = 2, x4 = 4
    var id: Int { rawValue }
    var label: String { "×\(rawValue)" }

    /// Largest input the factor takes: ×4 makes 16 times the pixels (12 Mpx → 192 Mpx, ~0.8 GB while it works).
    /// « 12 Mpx » includes the 12 MP photos of phones and cameras (4032 × 3024 = 12.19 Mpx).
    var maxInputPixels: Int { self == .x4 ? 12_600_000 : 50_000_000 }
    var maxInputLabel: String { self == .x4 ? "12 Mpx" : "50 Mpx" }

    /// 2 or 4; anything else (an older or newer value) is ×2.
    init(scale: Int?) { self = scale == 4 ? .x4 : .x2 }

    /// Largest side a WebP holds (libwebp refuses more).
    static let webPMaxSide = 16_383

    /// Whether an image of `width × height` enlarged by this factor is too large for a WebP.
    func exceedsWebP(width: Int, height: Int) -> Bool { max(width, height) * rawValue > Self.webPMaxSide }

    /// Why a WebP cannot hold the enlargement, said before the work starts.
    func webPRefusal(width: Int, height: Int) -> String {
        "Le WebP ne dépasse pas \(Self.webPMaxSide.formatted()) px de côté, et cette image agrandie \(label) ferait "
            + "\((width * rawValue).formatted()) × \((height * rawValue).formatted()) px. Choisissez un autre format de sortie "
            + "(PNG, par exemple)\(self == .x4 ? " ou ×2" : "")."
    }
}

enum UpscaleNaming {
    /// The default pattern names the factor (`{original}@2x`); at ×4 its `@2x` / `_x2` become `@4x` / `_x4`.
    static func pattern(_ pattern: String, factor: Int) -> String {
        let p = pattern.isEmpty ? "{original}@2x" : pattern
        guard factor != 2 else { return p }
        return p.replacingOccurrences(of: "@2x", with: "@\(factor)x").replacingOccurrences(of: "_x2", with: "_x\(factor)")
    }

    /// The factor a result's name gives (`photo@4x`, `photo_x4`, `photo@4x 2`), or nil when its name does not say
    /// (a pattern of the user's own). The last mark wins: `logo@2x` enlarged ×4 is `logo@2x@4x`.
    static func factor(inName name: String) -> Int? {
        var best: (at: String.Index, factor: Int)?
        for f in UpscaleFactor.allCases {
            for mark in ["@\(f.rawValue)x", "_x\(f.rawValue)"] {
                var searchEnd = name.endIndex
                while let r = name.range(of: mark, options: .backwards, range: name.startIndex..<searchEnd) {
                    // A mark ends the name or is followed by something that is not a letter or a digit.
                    if r.upperBound == name.endIndex || !(name[r.upperBound].isLetter || name[r.upperBound].isNumber) {
                        if best.map({ r.lowerBound > $0.at }) ?? true { best = (r.lowerBound, f.rawValue) }
                        break
                    }
                    searchEnd = r.lowerBound
                }
            }
        }
        return best?.factor
    }
}

// MARK: - Icônes d'app

/// Shape given to the macOS icon.
enum AppIconShape: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The image as it is, on the whole canvas.
    case none
    /// macOS grid: the image in a rounded square with continuous corners, 824 px on a 1024 canvas, with a soft shadow.
    case continuous
    var id: String { rawValue }
    var label: String { self == .none ? "Image telle quelle" : "Coins continus (grille macOS)" }
}

struct AppIconsOptions: Codable, Equatable, Sendable {
    var macOS = true
    var windows = true
    var iOS = true
    var shape: AppIconShape = .none
    /// The icons go straight into the output folder, without their `<name> (icônes d'app)` folder. Only the CLI asks
    /// for it (`forma app-icons <image> -o <dossier>`): watched folders, the Finder and the Share menu also give an
    /// output folder, and there each image keeps its own folder.
    var intoOutputFolder = false

    var hasTarget: Bool { macOS || windows || iOS }

    /// Whether a run writes the icons straight into the output folder: asked, with an output folder, for one image.
    func writesIntoOutputFolder(hasOutputFolder: Bool, inputs: Int) -> Bool {
        intoOutputFolder && hasOutputFolder && inputs == 1
    }
    var targetsLabel: String {
        let names = [macOS ? "macOS" : nil, windows ? "Windows" : nil, iOS ? "iOS" : nil].compactMap { $0 }
        return names.isEmpty ? "Aucun format" : names.joined(separator: ", ")
    }
}

enum IconSizes {
    /// Side the source should reach for every size to stay sharp.
    static let recommendedSource = 1024
    /// Windows .ico: the usual sizes, 256 the largest the format holds.
    static let ico = [16, 24, 32, 48, 64, 128, 256]
    /// macOS .iconset entries (name, pixels), the layout `iconutil` turns into an .icns: 16 to 512 pt, @1x and @2x.
    static let iconset: [(name: String, pixels: Int)] = [16, 32, 128, 256, 512].flatMap { pt in
        [("icon_\(pt)x\(pt).png", pt), ("icon_\(pt)x\(pt)@2x.png", pt * 2)]
    }
    /// Distinct pixel sizes of the macOS icon.
    static var icns: [Int] { Array(Set(iconset.map(\.pixels))).sorted() }
    /// iOS single-size icon set (Xcode 14 and later): one universal 1024 px image.
    static let iOS = 1024
    static let iOSFileName = "AppIcon-1024.png"

    /// The `Contents.json` of `AppIcon.appiconset` for one 1024 px universal iOS image.
    static func iOSContentsJSON(fileName: String = iOSFileName) -> Data {
        let json = """
        {
          "images" : [
            {
              "filename" : "\(fileName)",
              "idiom" : "universal",
              "platform" : "ios",
              "size" : "1024x1024"
            }
          ],
          "info" : {
            "author" : "xcode",
            "version" : 1
          }
        }

        """
        return Data(json.utf8)
    }
}

/// Windows .ico container: a directory of PNG images (Windows Vista and later read PNG at every size).
enum ICOFile {
    /// `images`: (side in pixels, PNG data), largest last or in any order. Sides above 256 are refused.
    static func build(_ images: [(side: Int, png: Data)]) -> Data? {
        guard !images.isEmpty, images.count <= 255, images.allSatisfy({ (1...256).contains($0.side) }) else { return nil }
        var data = Data()
        func le16(_ v: Int) { var x = UInt16(v).littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func le32(_ v: Int) { var x = UInt32(v).littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        le16(0); le16(1); le16(images.count)                       // ICONDIR: reserved, type 1 = icon, count
        var offset = 6 + 16 * images.count
        for image in images {                                       // ICONDIRENTRY
            data.append(UInt8(image.side == 256 ? 0 : image.side))  // 0 means 256
            data.append(UInt8(image.side == 256 ? 0 : image.side))
            data.append(0)                                          // no palette
            data.append(0)                                          // reserved
            le16(1)                                                 // colour planes
            le16(32)                                                // bits per pixel
            le32(image.png.count)
            le32(offset)
            offset += image.png.count
        }
        for image in images { data.append(image.png) }
        return data
    }

    /// Sides stored in an .ico (for checks): nil when the data is not an icon directory.
    static func sides(_ data: Data) -> [Int]? {
        let b = [UInt8](data)
        guard b.count >= 6, b[0] == 0, b[1] == 0, b[2] == 1, b[3] == 0 else { return nil }
        let count = Int(b[4]) | Int(b[5]) << 8
        guard b.count >= 6 + 16 * count else { return nil }
        return (0..<count).map { i in let w = Int(b[6 + 16 * i]); return w == 0 ? 256 : w }
    }
}

/// The rounded square with continuous corners of the macOS icon grid, as a polygon (for the engine's mask).
enum IconGeometry {
    /// The shape spans 824 of 1024 px, centred (100 px around it).
    static let gridScale = 824.0 / 1024
    /// Corner radius of the grid's rounded square, as a fraction of its side (185.4 / 824).
    static let cornerRadius = 185.4 / 824
    /// A continuous corner spreads over about 1.528 radius along each edge.
    static let cornerSpread = 1.528

    /// Points of the shape inside `rect` (y up or down, it is symmetric). Each corner is a superellipse quadrant, so the
    /// curvature grows from zero where the straight edge ends: no visible joint, unlike a circular arc.
    static func continuousSquare(in rect: CGRect, pointsPerCorner: Int = 48, exponent: Double = 3.3) -> [CGPoint] {
        let side = min(rect.width, rect.height)
        let c = min(side / 2, side * cornerRadius * cornerSpread)
        var points: [CGPoint] = []
        // Corners counter-clockwise from the right edge: (centre of the corner box, x sign, y sign).
        let corners: [(CGPoint, Double, Double)] = [
            (CGPoint(x: rect.maxX - c, y: rect.maxY - c), 1, 1),
            (CGPoint(x: rect.minX + c, y: rect.maxY - c), -1, 1),
            (CGPoint(x: rect.minX + c, y: rect.minY + c), -1, -1),
            (CGPoint(x: rect.maxX - c, y: rect.minY + c), 1, -1),
        ]
        for (k, (centre, sx, sy)) in corners.enumerated() {
            for i in 0...pointsPerCorner {
                // Angle 0…90° inside the quadrant, walked counter-clockwise for every corner.
                let t = Double(i) / Double(pointsPerCorner) * .pi / 2
                let a = k % 2 == 0 ? t : .pi / 2 - t
                let x = pow(cos(a), 2 / exponent), y = pow(sin(a), 2 / exponent)
                let px = centre.x + sx * c * x, py = centre.y + sy * c * y
                points.append(CGPoint(x: px, y: py))
            }
        }
        return points
    }
}

// MARK: - Vectoriser

enum VectorizeStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case logo, photo, blackWhite
    var id: String { rawValue }
    var label: String {
        switch self {
        case .logo: "Logo"
        case .photo: "Photo"
        case .blackWhite: "Noir et blanc"
        }
    }
    var help: String {
        switch self {
        case .logo: "Aplats de couleur nets : logos, icônes, illustrations"
        case .photo: "Dégradés fins : photos, peintures (fichier plus lourd)"
        case .blackWhite: "Deux tons : dessins au trait, signatures, scans"
        }
    }
    /// The vtracer preset of the style.
    var preset: String {
        switch self {
        case .logo: "poster"
        case .photo: "photo"
        case .blackWhite: "bw"
        }
    }
    /// Short names accepted by the CLI.
    init?(cli: String) {
        switch cli.lowercased() {
        case "logo", "poster": self = .logo
        case "photo": self = .photo
        case "bw", "nb", "blackwhite", "noir-et-blanc", "black-and-white": self = .blackWhite
        default: return nil
        }
    }
}

struct VectorizeOptions: Codable, Equatable, Sendable {
    /// Style of the rows that have not been given their own.
    var style: VectorizeStyle = .logo
    /// Per-row styles, by input path. Filled by the window for the run; never kept in the preferences.
    var styles: [String: VectorizeStyle] = [:]

    func style(for url: URL) -> VectorizeStyle { styles[url.path] ?? style }

    var forStorage: VectorizeOptions { var o = self; o.styles = [:]; return o }

    /// vtracer arguments for one image.
    static func arguments(input: String, output: String, style: VectorizeStyle) -> [String] {
        ["--input", input, "--output", output, "--preset", style.preset]
    }
}

// MARK: - Output names

/// Names of the image tools' results, translated from the reference app's: `<name>_rogné.<ext>`,
/// `<name>_détouré.png`, `<name>.svg`, a folder `<name> (icônes d'app)`.
extension ToolNaming {
    static func cropped(_ input: URL) -> String { "\(base(input))_rogné" }
    static func cutout(_ input: URL) -> String { "\(base(input))_détouré" }
    static func vectorized(_ input: URL) -> String { base(input) }
    static func appIconsFolder(_ input: URL) -> String { "\(base(input)) (icônes d'app)" }

    /// Extension of a cropped image: its own when macOS writes that format well, PNG otherwise.
    static func croppedExtension(_ input: URL) -> String {
        let ext = input.pathExtension.lowercased()
        if ext == "pdf" { return "pdf" }
        let map = ["jpg": "jpg", "jpeg": "jpg", "jpe": "jpg", "png": "png", "heic": "heic", "heif": "heic", "heics": "heics",
                   "tif": "tiff", "tiff": "tiff", "gif": "gif", "bmp": "bmp", "avif": "avif", "jp2": "jp2"]
        return map[ext] ?? "png"
    }
}
