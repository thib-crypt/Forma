import Foundation
import ImageIO
import CoreGraphics
import CoreImage
import PDFKit
import UniformTypeIdentifiers

// Engine of the image tools: reading an image upright, writing it back, and Rogner (images and PDF pages).
// Compiles with swiftc alone (plus Forma/Shared, ToolError and VisionTools) for the benchmarks.

enum ImageToolError: LocalizedError {
    case unreadable(String)
    case unwritable(String)
    case locked(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): "« \(name) » n'est pas une image lisible."
        case .unwritable(let name): "Impossible d'écrire « \(name) »."
        case .locked(let name): "« \(name) » est protégé par un mot de passe. Déverrouillez-le d'abord."
        }
    }
}

/// An input that gives no result without being an error (image without a subject…): the run goes on.
struct ToolSkip: Error, LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

enum ImageToolIO {
    struct Loaded {
        /// Upright (orientation applied), full size.
        var image: CGImage
        /// Properties of the first image, orientation reset to 1.
        var props: [CFString: Any]
        var frameCount: Int
        var type: String?
    }

    /// Reads the main image of a file, upright, at full size (or at most `maxSide` pixels on its long side). The main
    /// image is the first frame of an animation or the first page of a TIFF, the largest size of an .icns or an .ico,
    /// and the primary image of any other container.
    static func load(_ url: URL, maxSide: Int? = nil) throws -> Loaded {
        try autoreleasepool {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(src) > 0 else { throw ImageToolError.unreadable(url.lastPathComponent) }
            return try load(src, index: mainIndex(src), maxSide: maxSide, url: url)
        }
    }

    /// Reads image `index` of an open source, upright, at full size (or at most `maxSide` pixels on its long side).
    static func load(_ src: CGImageSource, index: Int, maxSide: Int? = nil, url: URL) throws -> Loaded {
        var props = (CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [CFString: Any]) ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let longest = max(w, h)
        let limit = maxSide.map { min($0, longest) } ?? longest
        var image: CGImage?
        if orientation != 1 || limit < longest || FileDetection.classify(url) == .raw || longest == 0 {
            image = CGImageSourceCreateThumbnailAtIndex(src, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, limit),
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        }
        if image == nil {
            image = CGImageSourceCreateImageAtIndex(src, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        guard let image else { throw ImageToolError.unreadable(url.lastPathComponent) }
        props[kCGImagePropertyOrientation] = 1
        props[kCGImagePropertyPixelWidth] = nil
        props[kCGImagePropertyPixelHeight] = nil
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            // The source's tiling no longer fits a cropped image: the HEIC writer then fails.
            tiff[kCGImagePropertyTIFFTileWidth] = nil
            tiff[kCGImagePropertyTIFFTileLength] = nil
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        return Loaded(image: image, props: props, frameCount: CGImageSourceGetCount(src),
                      type: CGImageSourceGetType(src) as String?)
    }

    /// What the images of an open source are (see `ImageFrames`).
    static func frames(_ src: CGImageSource) -> ImageFrames {
        let count = CGImageSourceGetCount(src)
        guard count > 1 else { return .single }
        let keys = Set(((CGImageSourceCopyProperties(src, nil) as? [String: Any]) ?? [:]).keys)
        return ImageFrames.kind(type: CGImageSourceGetType(src) as String?, count: count, fileKeys: keys)
    }

    /// Index of the image that stands for the whole file: the largest of an icon's sizes, the primary image of a
    /// container, the first frame or page otherwise.
    static func mainIndex(_ src: CGImageSource) -> Int {
        let count = CGImageSourceGetCount(src)
        switch frames(src) {
        case .sizes:
            func area(_ i: Int) -> Int {
                let p = (CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]) ?? [:]
                return (p[kCGImagePropertyPixelWidth] as? Int ?? 0) * (p[kCGImagePropertyPixelHeight] as? Int ?? 0)
            }
            return (0..<count).max { area($0) < area($1) } ?? 0
        case .single:
            let primary = CGImageSourceGetPrimaryImageIndex(src)
            return (0..<count).contains(primary) ? primary : 0
        case .animation, .pages:
            return 0
        }
    }

    /// Size in pixels (upright) without decoding.
    static func pixelSize(_ url: URL) -> CGSize? { PDFTools.imagePixelSize(url) }

    /// UTI to write for an output extension.
    static func type(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": UTType.jpeg.identifier
        case "heic": "public.heic"
        case "heics": "public.heics"
        case "tiff", "tif": UTType.tiff.identifier
        case "gif": UTType.gif.identifier
        case "bmp": UTType.bmp.identifier
        case "avif": "public.avif"
        case "jp2": "public.jpeg-2000"
        default: UTType.png.identifier
        }
    }

    /// Formats written with a quality setting.
    static let lossyTypes: Set<String> = ["public.jpeg", "public.heic", "public.heics", "public.avif", "public.jpeg-2000"]

    /// Writes one image. Lossy formats get a high quality (these tools change the geometry, not the compression).
    static func write(_ image: CGImage, props: [CFString: Any] = [:], type: String, quality: Double = 0.95, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil) else {
            throw ImageToolError.unwritable(url.lastPathComponent)
        }
        var p = props
        if Self.lossyTypes.contains(type) { p[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, p as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ImageToolError.unwritable(url.lastPathComponent) }
    }

    /// An RGBA bitmap of `image` (straight 8-bit, row 0 at the top), at most `maxSide` on its long side.
    /// Returns the pixels, their size, and the scale from the image to the bitmap.
    static func rgba(_ image: CGImage, maxSide: Int? = nil) -> (pixels: [UInt8], width: Int, height: Int, scale: Double)? {
        let longest = max(image.width, image.height)
        let scale = maxSide.map { min(1, Double($0) / Double(max(1, longest))) } ?? 1
        let w = max(1, Int((Double(image.width) * scale).rounded())), h = max(1, Int((Double(image.height) * scale).rounded()))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = scale < 1 ? .medium : .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (pixels, w, h, Double(w) / Double(max(1, image.width))) : nil
    }
}

// MARK: - Rogner

enum Cropper {
    /// What a crop did to one file, for the history note and the CLI.
    struct Outcome {
        var size: CGSize        // pixels (image) or points of the first page (PDF)
        var cropped: CGSize
        var pages = 0
        var untouchedPages = 0
        /// Frames of an animation (all cropped the same way).
        var frames = 0
    }

    // MARK: Images

    /// The area to keep in an upright image of `size`, top-left origin. `pixels` is needed for auto-trim (an RGBA
    /// bitmap of the image, any scale), `salient` for the smart anchor. Nil when the options would leave nothing.
    static func keptRect(size: CGSize, options o: CropOptions, trimmed: CGRect?, salient: CGRect?) -> CGRect? {
        switch o.mode {
        case .aspectRatio:
            guard let ratio = o.aspectRatio else { return nil }
            return CropGeometry.aspect(size, ratio: ratio, anchor: o.anchor, salient: salient)
        case .margins:
            return CropGeometry.marginsCrop(size, edges: o.edges, trimmed: o.autoTrim ? trimmed : nil)
        }
    }

    /// Content box of an upright image for auto-trim, in its pixels (top-left origin).
    static func trimBox(_ image: CGImage, fuzz: Int) -> CGRect? {
        guard let bmp = ImageToolIO.rgba(image) else { return nil }
        return EdgeDetection.contentBox(rgba: bmp.pixels, width: bmp.width, height: bmp.height, fuzz: fuzz)
    }

    /// Extension of the cropped file: `ToolNaming.croppedExtension`, except for an AVIF sequence, which macOS cannot
    /// write: it becomes an animated PNG, like an animated WebP.
    static func outputExtension(_ input: URL) -> String {
        let ext = ToolNaming.croppedExtension(input)
        guard ext == "avif", let src = CGImageSourceCreateWithURL(input as CFURL, nil),
              ImageToolIO.frames(src) == .animation else { return ext }
        return "png"
    }

    /// Crops one image into `output` (format from its extension). An animation keeps every frame and its timing, a
    /// multi-page TIFF every page; an .icns or an .ico gives its largest image.
    static func cropImage(_ input: URL, options o: CropOptions, to output: URL) throws -> Outcome {
        try autoreleasepool {
            guard let src = CGImageSourceCreateWithURL(input as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(src) > 0 else { throw ImageToolError.unreadable(input.lastPathComponent) }
            switch ImageToolIO.frames(src) {
            case .animation: return try cropAnimation(src, input, options: o, to: output)
            case .pages: return try cropPages(src, input, options: o, to: output)
            case .single, .sizes: return try cropSingle(src, input, options: o, to: output)
            }
        }
    }

    /// The area to keep in one upright picture, in whole pixels inside it.
    private static func keptPixels(in image: CGImage, options o: CropOptions, trimmed: CGRect?, salient: CGRect?,
                             what: @autoclosure () -> String) throws -> CGRect {
        let size = CGSize(width: image.width, height: image.height)
        guard let rect = keptRect(size: size, options: o, trimmed: trimmed, salient: salient)?.integral
            .intersection(CGRect(origin: .zero, size: size)), rect.width >= 1, rect.height >= 1 else {
            throw ToolError("Les marges sont plus grandes que \(what()).")
        }
        return rect
    }

    private static func cropSingle(_ src: CGImageSource, _ input: URL, options o: CropOptions, to output: URL) throws -> Outcome {
        let loaded = try ImageToolIO.load(src, index: ImageToolIO.mainIndex(src), url: input)
        let image = loaded.image
        let size = CGSize(width: image.width, height: image.height)
        let trimmed = o.mode == .margins && o.autoTrim ? trimBox(image, fuzz: o.clampedFuzz) : nil
        let salient = o.mode == .aspectRatio && o.anchor == .smart ? VisionTools.salientRect(image) : nil
        let rect = try keptPixels(in: image, options: o, trimmed: trimmed, salient: salient, what: "l'image « \(input.lastPathComponent) »")
        if rect.size == size, o.mode == .margins { throw ToolSkip("Aucun bord à rogner") }
        guard let piece = image.cropping(to: rect) else { throw ImageToolError.unreadable(input.lastPathComponent) }
        try ImageToolIO.write(piece, props: loaded.props, type: ImageToolIO.type(forExtension: output.pathExtension), to: output)
        return Outcome(size: size, cropped: rect.size)
    }

    /// Every frame of an animation, cropped by the same rectangle, with its timing. Auto-trim and the smart anchor look
    /// at the frames together: what any frame shows stays (an animation that starts almost blank keeps what comes next).
    private static func cropAnimation(_ src: CGImageSource, _ input: URL, options o: CropOptions, to output: URL) throws -> Outcome {
        let count = CGImageSourceGetCount(src)
        let first = try ImageToolIO.load(src, index: 0, url: input).image
        let size = CGSize(width: first.width, height: first.height)
        let trimmed = o.mode == .margins && o.autoTrim ? animationTrimBox(src, url: input, fuzz: o.clampedFuzz) : nil
        let salient = o.mode == .aspectRatio && o.anchor == .smart ? animationSalientRect(src, url: input) : nil
        let rect = try keptPixels(in: first, options: o, trimmed: trimmed, salient: salient, what: "l'image « \(input.lastPathComponent) »")
        if rect.size == size, o.mode == .margins { throw ToolSkip("Aucun bord à rogner") }

        let type = ImageFrames.animationWriterType(forExtension: output.pathExtension)
        guard let dest = CGImageDestinationCreateWithURL(output as CFURL, type as CFString, count, nil) else {
            throw ImageToolError.unwritable(output.lastPathComponent)
        }
        let file = (CGImageSourceCopyProperties(src, nil) as? [String: Any]) ?? [:]
        CGImageDestinationSetProperties(dest, AnimationTiming.file(file, writer: type) as CFDictionary)
        for i in 0..<count {
            try autoreleasepool {
                let frame = try ImageToolIO.load(src, index: i, url: input)
                guard frame.image.width == first.width, frame.image.height == first.height, let piece = frame.image.cropping(to: rect) else {
                    throw ToolError("Les images de l'animation « \(input.lastPathComponent) » n'ont pas toutes la même taille.")
                }
                var props = AnimationTiming.frame(frame.props.reduce(into: [String: Any]()) { $0[$1.key as String] = $1.value }, writer: type)
                if ImageToolIO.lossyTypes.contains(type) { props[kCGImageDestinationLossyCompressionQuality as String] = 0.95 }
                CGImageDestinationAddImage(dest, piece, props as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(dest) else { throw ImageToolError.unwritable(output.lastPathComponent) }
        return Outcome(size: size, cropped: rect.size, frames: count)
    }

    /// Every page of a multi-page TIFF, each one cropped by its own rectangle (its margins, its blank border, its
    /// salient area), like the pages of a PDF.
    private static func cropPages(_ src: CGImageSource, _ input: URL, options o: CropOptions, to output: URL) throws -> Outcome {
        let count = CGImageSourceGetCount(src)
        let type = ImageToolIO.type(forExtension: output.pathExtension)
        guard let dest = CGImageDestinationCreateWithURL(output as CFURL, type as CFString, count, nil) else {
            throw ImageToolError.unwritable(output.lastPathComponent)
        }
        var outcome = Outcome(size: .zero, cropped: .zero, pages: count)
        for i in 0..<count {
            try autoreleasepool {
                let page = try ImageToolIO.load(src, index: i, url: input)
                let size = CGSize(width: page.image.width, height: page.image.height)
                let trimmed = o.mode == .margins && o.autoTrim ? trimBox(page.image, fuzz: o.clampedFuzz) : nil
                let salient = o.mode == .aspectRatio && o.anchor == .smart ? VisionTools.salientRect(page.image) : nil
                let rect = try keptPixels(in: page.image, options: o, trimmed: trimmed, salient: salient,
                                    what: "la page \(i + 1) de « \(input.lastPathComponent) »")
                if rect.size == size { outcome.untouchedPages += 1 }
                guard let piece = rect.size == size ? page.image : page.image.cropping(to: rect) else {
                    throw ImageToolError.unreadable(input.lastPathComponent)
                }
                var props = page.props
                if ImageToolIO.lossyTypes.contains(type) { props[kCGImageDestinationLossyCompressionQuality] = 0.95 }
                CGImageDestinationAddImage(dest, piece, props as CFDictionary)
                if i == 0 { outcome.size = size; outcome.cropped = rect.size }
            }
        }
        if outcome.untouchedPages == count, o.mode == .margins { throw ToolSkip("Aucun bord à rogner") }
        guard CGImageDestinationFinalize(dest) else { throw ImageToolError.unwritable(output.lastPathComponent) }
        return outcome
    }

    /// The content boxes of every frame together (top-left origin), for auto-trim. Nil when every frame is blank.
    static func animationTrimBox(_ src: CGImageSource, url: URL, fuzz: Int) -> CGRect? {
        var box: CGRect?
        var size = CGSize.zero
        for i in 0..<CGImageSourceGetCount(src) {
            let whole: Bool = autoreleasepool {
                guard let frame = try? ImageToolIO.load(src, index: i, url: url).image else { return false }
                size = CGSize(width: frame.width, height: frame.height)
                if let b = trimBox(frame, fuzz: fuzz) { box = box.map { $0.union(b) } ?? b }
                return box.map { $0.size == size } ?? false
            }
            if whole { break }   // nothing left to trim: the other frames cannot change it
        }
        return box
    }

    /// The salient areas of up to 8 frames spread over the animation, together: the smart anchor keeps what draws the
    /// eye anywhere in it.
    static func animationSalientRect(_ src: CGImageSource, url: URL) -> CGRect? {
        let count = CGImageSourceGetCount(src)
        let samples = min(count, 8)
        var box: CGRect?
        for i in Set((0..<samples).map { $0 * count / samples }).sorted() {
            autoreleasepool {
                guard let frame = try? ImageToolIO.load(src, index: i, url: url).image,
                      let s = VisionTools.salientRect(frame) else { return }
                box = box.map { $0.union(s) } ?? s
            }
        }
        return box
    }

    // MARK: PDF

    /// Rendering resolution of the ink detection (6.5 ms a page at 36 dpi in the trials).
    static let inkDPI: CGFloat = 36
    /// Paper kept around the ink, in points.
    static let inkPadding: CGFloat = 2

    /// Crops every page of a PDF by changing its crop box only: text, links and bookmarks stay.
    static func cropPDF(_ input: URL, options o: CropOptions, to output: URL, progress: (Double) -> Void = { _ in },
                        shouldStop: () -> Bool = { false }) throws -> Outcome {
        try autoreleasepool { try cropPDFNow(input, options: o, to: output, progress: progress, shouldStop: shouldStop) }
    }

    private static func cropPDFNow(_ input: URL, options o: CropOptions, to output: URL, progress: (Double) -> Void,
                                   shouldStop: () -> Bool) throws -> Outcome {
        guard let doc = PDFDocument(url: input) else { throw ImageToolError.unreadable(input.lastPathComponent) }
        if doc.isLocked { throw ImageToolError.locked(input.lastPathComponent) }
        guard doc.pageCount > 0 else { throw ToolError("« \(input.lastPathComponent) » n'a aucune page.") }
        var outcome = Outcome(size: .zero, cropped: .zero, pages: doc.pageCount)
        let edges = CropEdges(top: CropGeometry.points(mm: o.edges.top), bottom: CropGeometry.points(mm: o.edges.bottom),
                              left: CropGeometry.points(mm: o.edges.left), right: CropGeometry.points(mm: o.edges.right))
        for i in 0..<doc.pageCount {
            if shouldStop() { throw CancellationError() }
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .cropBox)
            let visual = CropGeometry.visualSize(box, rotation: page.rotation)
            var rect: CGRect?
            switch o.mode {
            case .aspectRatio:
                if let ratio = o.aspectRatio {
                    // Rendered at 72 dpi, one pixel is one point of the page as the reader sees it.
                    let salient = o.anchor == .smart ? render(page, dpi: 72).flatMap(VisionTools.salientRect) : nil
                    let v = CropGeometry.aspect(visual, ratio: ratio, anchor: o.anchor, salient: salient, integral: false)
                    rect = CropGeometry.pageRect(visual: v, box: box, rotation: page.rotation)
                }
            case .margins:
                if let kept = CropGeometry.margins(visual, edges) {
                    var r = CropGeometry.pageRect(visual: kept, box: box, rotation: page.rotation)
                    if o.autoTrim, let ink = inkRect(page, fuzz: o.clampedFuzz) {
                        let padded = ink.insetBy(dx: -inkPadding, dy: -inkPadding)
                        let both = r.intersection(padded)
                        if !both.isNull, both.width >= 1, both.height >= 1 { r = both }
                    }
                    rect = r
                }
            }
            if let rect, rect.width >= 1, rect.height >= 1, rect != box {
                page.setBounds(rect, for: .cropBox)
            } else {
                outcome.untouchedPages += 1
            }
            if i == 0 {
                outcome.size = visual
                outcome.cropped = CropGeometry.visualSize(page.bounds(for: .cropBox), rotation: page.rotation)
            }
            progress(Double(i + 1) / Double(doc.pageCount) * 0.8)
        }
        if outcome.untouchedPages == doc.pageCount, o.mode == .margins {
            throw ToolSkip(o.autoTrim && o.edges.isZero ? "Aucun bord à rogner" : "Marges plus grandes que les pages")
        }
        guard doc.write(to: output) else { throw ImageToolError.unwritable(output.lastPathComponent) }
        progress(1)
        return outcome
    }

    /// The page as the reader sees it (rotation applied), `dpi` points per inch: for saliency. Pixels = points at 72.
    static func render(_ page: PDFPage, dpi: CGFloat) -> CGImage? {
        let box = page.bounds(for: .cropBox)
        let size = CropGeometry.visualSize(box, rotation: page.rotation)
        let scale = dpi / 72
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard w > 0, h > 0, w * h < 40_000_000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        // PDFKit draws the page turned by its rotation, in a box of its visual size.
        page.draw(with: .cropBox, to: ctx)
        return ctx.makeImage()
    }

    /// The ink of a page in page space (crop box coordinates), found by rendering it grey at 36 dpi without its
    /// rotation, together with the annotations shown on it (a signature, a note, a stamp…): Core Graphics draws the
    /// page's content only, and a trim must not hide them.
    static func inkRect(_ page: PDFPage, fuzz: Int) -> CGRect? {
        let box = page.bounds(for: .cropBox)
        let marks = annotationRect(page)?.intersection(box)
        guard let ink = contentInkRect(page, fuzz: fuzz) else { return marks.flatMap { $0.isNull || $0.isEmpty ? nil : $0 } }
        guard let marks, !marks.isNull, !marks.isEmpty else { return ink }
        return ink.union(marks)
    }

    /// The annotations a reader shows on the page, together, in page space.
    static func annotationRect(_ page: PDFPage) -> CGRect? {
        page.annotations
            .filter { CropGeometry.annotationCountsAsInk(type: $0.type, hidden: !$0.shouldDisplay) }
            .map(\.bounds)
            .filter { !$0.isNull && !$0.isEmpty && $0.width.isFinite && $0.height.isFinite }
            .reduce(CGRect?.none) { partial, r in partial.map { $0.union(r) } ?? r }
    }

    /// The ink of the page's own content (without its annotations), in page space.
    private static func contentInkRect(_ page: PDFPage, fuzz: Int) -> CGRect? {
        let box = page.bounds(for: .cropBox)
        let scale = inkDPI / 72
        let w = Int((box.width * scale).rounded(.up)), h = Int((box.height * scale).rounded(.up))
        guard w > 0, h > 0, let ref = page.pageRef else { return nil }
        var px = [UInt8](repeating: 255, count: w * h)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.clip(to: box)
            ctx.drawPDFPage(ref)
            return true
        }
        guard drawn, let b = EdgeDetection.inkBox(gray: px, width: w, height: h, fuzz: fuzz) else { return nil }
        return CGRect(x: box.minX + b.minX / scale, y: box.minY + (CGFloat(h) - b.maxY) / scale,
                      width: b.width / scale, height: b.height / scale)
    }
}

extension URL {
    /// Size of a file, or of everything inside a folder.
    var totalSize: Int64 {
        let fm = FileManager.default
        var folder: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &folder) else { return 0 }
        guard folder.boolValue else { return ((try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0 }
        let e = FileManager.default.enumerator(at: self, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        var total: Int64 = 0
        while let u = e?.nextObject() as? URL {
            total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }
}
