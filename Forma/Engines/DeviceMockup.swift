import Foundation
import CoreGraphics
import ImageIO

/// Diaporama 4b: a mockup picture chosen by the user (the PNG of a phone, a tablet…, whose screen is transparent or one
/// plain colour), ready to draw: the mockup to lay over the pictures, a plain screen cleared from it, and the exact
/// shape of its screen. The screen is found by `MockupScreenDetector` or set by hand.
///
/// Compiles with `Forma/Shared` only (CoreGraphics and ImageIO), for the tests and the benchmarks.
final class DeviceMockup: @unchecked Sendable {
    let url: URL
    /// Size of the mockup file in pixels (orientation applied), whatever size it was read at.
    let width: Int
    let height: Int
    /// The mockup as it is drawn over the pictures (sRGB, premultiplied): a plain screen is transparent here. At most
    /// `maximumSide` pixels long, so maybe smaller than `width × height`.
    let image: CGImage
    /// The screen, in pixels of the file (like the window's sheet and `--mockup-screen`).
    let screen: MockupScreen
    /// nil: the screen was set by hand.
    let fill: MockupScreenFill?
    /// Where pictures show (DeviceGray, white = picture), covering `clipBounds` of `image` (its pixels).
    let clip: CGImage
    let clipBounds: SlideshowRect

    var geometry: SlideshowMockup { SlideshowMockup(width: width, height: height, screen: screen) }
    var detected: Bool { fill != nil }

    /// Longest side read (a larger mockup is scaled down to this).
    static let maximumSide = 8192
    /// Pixels searched for the screen; a larger mockup is searched at a reduced size, then scaled back.
    static let detectionPixels = 8_000_000

    private init(url: URL, width: Int, height: Int, image: CGImage, screen: MockupScreen, fill: MockupScreenFill?,
                 clip: CGImage, clipBounds: SlideshowRect) {
        self.url = url
        self.width = width
        self.height = height
        self.image = image
        self.screen = screen
        self.fill = fill
        self.clip = clip
        self.clipBounds = clipBounds
    }

    // MARK: Loading

    /// Reads the mockup and finds its screen, or uses `manualScreen` (pixels of the file) when given. A mockup longer
    /// than `maximumSide` is read smaller: the screen set by hand is brought to that size, and the screen returned is
    /// always in pixels of the file.
    static func load(_ url: URL, manualScreen: MockupScreen? = nil) throws -> DeviceMockup {
        let (picture, fileSize) = try read(url)
        let w = picture.width, h = picture.height
        // Pixels of the picture read per pixel of the file (1, or less for a very large mockup).
        let readScale = Double(w) / Double(max(1, fileSize.width))
        guard let ctx = rgbaContext(w, h) else { throw DeviceMockupError.unreadable(url.lastPathComponent) }
        ctx.draw(picture, in: CGRect(x: 0, y: 0, width: w, height: h))

        if let manualScreen {
            guard let fileScreen = manualScreen.clamped(toWidth: fileSize.width, height: fileSize.height),
                  let s = (readScale == 1 ? fileScreen : resized(fileScreen, by: readScale)).clamped(toWidth: w, height: h) else {
                throw DeviceMockupError.screenOutside(url.lastPathComponent)
            }
            // Clear the rounded screen (whatever is drawn there), and clip pictures to it, 1 px larger.
            let r = flip(s.rect, height: h)
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            ctx.addPath(rounded(r, s.cornerRadius))
            ctx.fillPath()
            ctx.restoreGState()
            let bounds = grown(s.rect, by: MockupScreenDetector.clipGrowth, width: w, height: h)
            guard let gray = grayContext(bounds.w, bounds.h), let image = ctx.makeImage() else {
                throw DeviceMockupError.unreadable(url.lastPathComponent)
            }
            gray.setFillColor(gray: 1, alpha: 1)
            let local = CGRect(x: s.x - bounds.x, y: bounds.h - (s.y - bounds.y) - s.height, width: s.width, height: s.height)
            gray.addPath(rounded(local.insetBy(dx: -1, dy: -1), s.cornerRadius + 1))
            gray.fillPath()
            guard let clip = gray.makeImage() else { throw DeviceMockupError.unreadable(url.lastPathComponent) }
            return DeviceMockup(url: url, width: fileSize.width, height: fileSize.height, image: image, screen: fileScreen, fill: nil,
                                clip: clip, clipBounds: bounds)
        }

        let found = try detect(picture, full: ctx, name: url.lastPathComponent)
        let d = found.detection, scale = found.scale
        let bounds = scaled(d.bounds, by: 1 / scale, width: w, height: h)
        guard let clip = grayImage(d.clip, width: d.bounds.w, height: d.bounds.h) else { throw DeviceMockupError.unreadable(url.lastPathComponent) }
        if !d.cut.isEmpty, let cut = grayImage(d.cut, width: d.bounds.w, height: d.bounds.h) {
            // A plain screen: clear it (and its blended edge) so the pictures under it show.
            ctx.saveGState()
            ctx.clip(to: flip(bounds, height: h), mask: cut)
            ctx.setBlendMode(.clear)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.restoreGState()
        }
        guard let image = ctx.makeImage() else { throw DeviceMockupError.unreadable(url.lastPathComponent) }
        // Detection pixels → pixels of the file.
        var s = d.screen
        let toFile = scale * readScale
        if toFile != 1 {
            let r = scaled(s.rect, by: 1 / toFile, width: fileSize.width, height: fileSize.height)
            s = MockupScreen(x: r.x, y: r.y, width: r.w, height: r.h, cornerRadius: (s.cornerRadius / toFile).rounded())
        }
        return DeviceMockup(url: url, width: fileSize.width, height: fileSize.height, image: image, screen: s, fill: d.fill,
                            clip: clip, clipBounds: bounds)
    }

    /// The screen of a mockup as the detector sees it, in the mockup's pixels (for the window: what was found).
    static func screen(of url: URL) throws -> (screen: MockupScreen, width: Int, height: Int, fill: MockupScreenFill) {
        let m = try load(url)
        return (m.screen, m.width, m.height, m.fill ?? .transparent)
    }

    private static func detect(_ picture: CGImage, full: CGContext, name: String) throws -> (detection: MockupScreenDetection, scale: Double) {
        let w = picture.width, h = picture.height
        var scale = 1.0
        var ctx = full
        if w * h > detectionPixels {
            scale = (Double(detectionPixels) / Double(w * h)).squareRoot()
            let sw = max(1, Int(Double(w) * scale)), sh = max(1, Int(Double(h) * scale))
            guard let small = rgbaContext(sw, sh) else { throw DeviceMockupError.unreadable(name) }
            small.interpolationQuality = .medium
            small.draw(picture, in: CGRect(x: 0, y: 0, width: sw, height: sh))
            ctx = small
            scale = Double(sw) / Double(w)
        }
        guard let data = ctx.data else { throw DeviceMockupError.unreadable(name) }
        let cw = ctx.width, ch = ctx.height, row = ctx.bytesPerRow
        // Rows of a bitmap context may be padded: pack them for the detector.
        var packed: [UInt8]
        if row == cw * 4 {
            packed = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: cw * ch * 4))
        } else {
            packed = [UInt8](repeating: 0, count: cw * ch * 4)
            let src = data.assumingMemoryBound(to: UInt8.self)
            packed.withUnsafeMutableBufferPointer { dst in
                for y in 0..<ch { (dst.baseAddress! + y * cw * 4).update(from: src + y * row, count: cw * 4) }
            }
        }
        guard let d = MockupScreenDetector.detect(rgba: packed, width: cw, height: ch) else {
            throw DeviceMockupError.screenNotFound(name)
        }
        return (d, scale)
    }

    /// The mockup, upright, at most `maximumSide` pixels long, and the size of the file (upright too).
    private static func read(_ url: URL) throws -> (image: CGImage, fileSize: (width: Int, height: Int)) {
        let name = url.lastPathComponent
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0
        else { throw DeviceMockupError.unreadable(name) }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: min(max(w, h), maximumSide),
                                     kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { throw DeviceMockupError.unreadable(name) }
        let turned = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return (image, turned ? (h, w) : (w, h))
    }

    // MARK: Drawing

    /// The mockup and its screen on a frame of `canvas` pixels, the mockup at `body` (top-left origin): drawn once per
    /// slideshow, then laid on every picture.
    func placed(canvas: CGSize, body: SlideshowRect) -> PlacedMockup? {
        let cw = Int(canvas.width), ch = Int(canvas.height)
        guard let layer = Self.rgbaContext(cw, ch), let mask = Self.grayContext(cw, ch) else { return nil }
        let bodyRect = Self.flip(body, height: ch)
        layer.interpolationQuality = .high
        layer.draw(image, in: bodyRect)
        // `clipBounds` is in pixels of `image`, which may be smaller than the file.
        let sx = Double(body.w) / Double(image.width), sy = Double(body.h) / Double(image.height)
        let c = clipBounds
        let clipRect = CGRect(x: bodyRect.minX + Double(c.x) * sx, y: bodyRect.maxY - Double(c.y + c.h) * sy,
                              width: Double(c.w) * sx, height: Double(c.h) * sy)
        mask.setFillColor(gray: 0, alpha: 1)
        mask.fill(CGRect(x: 0, y: 0, width: cw, height: ch))
        mask.interpolationQuality = .high
        mask.draw(clip, in: clipRect)
        guard let l = layer.makeImage(), let m = mask.makeImage() else { return nil }
        return PlacedMockup(layer: l, clip: m)
    }

    // MARK: Helpers

    static func rgbaContext(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func grayContext(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    }

    /// A DeviceGray image from 0/255 bytes, row by row from the top.
    static func grayImage(_ bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard bytes.count >= width * height, let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Top-left rectangle → CoreGraphics (y from the bottom) in a picture `height` pixels high.
    static func flip(_ r: SlideshowRect, height: Int) -> CGRect {
        CGRect(x: r.x, y: height - r.y - r.h, width: r.w, height: r.h)
    }

    static func rounded(_ r: CGRect, _ radius: Double) -> CGPath {
        let c = max(0, min(radius, r.width / 2, r.height / 2))
        return CGPath(roundedRect: r, cornerWidth: c, cornerHeight: c, transform: nil)
    }

    private static func grown(_ r: SlideshowRect, by g: Int, width: Int, height: Int) -> SlideshowRect {
        let x0 = max(0, r.x - g), y0 = max(0, r.y - g)
        return SlideshowRect(x: x0, y: y0, w: min(width, r.x + r.w + g) - x0, h: min(height, r.y + r.h + g) - y0)
    }

    /// A screen of the file in pixels of the picture read smaller (`f` < 1), rounded outwards.
    static func resized(_ s: MockupScreen, by f: Double) -> MockupScreen {
        let x0 = Int((Double(s.x) * f).rounded(.down)), y0 = Int((Double(s.y) * f).rounded(.down))
        let x1 = Int((Double(s.x + s.width) * f).rounded(.up)), y1 = Int((Double(s.y + s.height) * f).rounded(.up))
        return MockupScreen(x: x0, y: y0, width: x1 - x0, height: y1 - y0, cornerRadius: (s.cornerRadius * f).rounded())
    }

    /// A rectangle of the reduced picture, back in the mockup's pixels (rounded outwards).
    private static func scaled(_ r: SlideshowRect, by f: Double, width: Int, height: Int) -> SlideshowRect {
        guard f != 1 else { return r }
        let x0 = max(0, Int((Double(r.x) * f).rounded(.down))), y0 = max(0, Int((Double(r.y) * f).rounded(.down)))
        let x1 = min(width, Int((Double(r.x + r.w) * f).rounded(.up))), y1 = min(height, Int((Double(r.y + r.h) * f).rounded(.up)))
        return SlideshowRect(x: x0, y: y0, w: max(1, x1 - x0), h: max(1, y1 - y0))
    }
}

/// A mockup drawn once on the slideshow's frame: the layer laid over every picture and the screen's shape (DeviceGray,
/// white where the picture shows), both frame-sized.
final class PlacedMockup: @unchecked Sendable {
    let layer: CGImage
    let clip: CGImage
    init(layer: CGImage, clip: CGImage) {
        self.layer = layer
        self.clip = clip
    }
}

enum DeviceMockupError: LocalizedError, Equatable {
    case unreadable(String)
    case screenNotFound(String)
    case screenOutside(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name):
            "La maquette « \(name) » n'a pas pu être lue comme une image."
        case .screenNotFound(let name):
            "Forma ne trouve pas l'écran de la maquette « \(name) ». Il faut une image dont l'écran est transparent ou d'une seule couleur, entouré par l'appareil. Sinon, réglez l'écran à la main."
        case .screenOutside(let name):
            "L'écran réglé à la main sort de la maquette « \(name) »."
        }
    }
}

/// Mockups already read, by file (path and date) and screen: the window shows what was found and the run reuses it,
/// without reading the picture again. Keeps the last few.
enum MockupLibrary {
    private struct Key: Hashable {
        var path: String
        var modified: Date?
        var size: Int
        var manual: MockupScreen?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var entries: [(key: Key, result: Result<DeviceMockup, Error>)] = []
    private static let capacity = 3

    static func load(_ url: URL, manualScreen: MockupScreen?) throws -> DeviceMockup {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let key = Key(path: url.standardizedFileURL.path, modified: values?.contentModificationDate, size: values?.fileSize ?? -1,
                      manual: manualScreen)
        if let hit = lock.withLock({ entries.first { $0.key == key }?.result }) { return try hit.get() }
        let result = Result { try DeviceMockup.load(url, manualScreen: manualScreen) }
        lock.withLock {
            entries.removeAll { $0.key == key }
            entries.insert((key, result), at: 0)
            if entries.count > capacity { entries.removeLast(entries.count - capacity) }
        }
        return try result.get()
    }
}
