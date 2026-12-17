import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing

// Diaporama 4b: finding the screen of a device mockup. Every mockup here is drawn by the test with CoreGraphics and
// written as a PNG, then read back by `DeviceMockup` like a file the user chose.

/// A rectangle given from the top-left corner, as the detector reports it.
private struct TopLeft {
    var x: Double, y: Double, w: Double, h: Double
    func cg(_ height: Int) -> CGRect { CGRect(x: x, y: Double(height) - y - h, width: w, height: h) }
}

private func roundedPath(_ r: CGRect, _ radius: Double) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

private func srgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

/// Draws a mockup of `w × h` pixels and writes it as a PNG in a fresh folder.
private func mockupPNG(_ name: String, _ w: Int, _ h: Int, draw: (CGContext) -> Void) throws -> URL {
    let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    draw(ctx)
    let image = try #require(ctx.makeImage())
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FormaMockupTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("\(name).png")
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, nil)
    #expect(CGImageDestinationFinalize(dest))
    return url
}

/// A phone: transparent around it, a dark body with rounded corners, and a screen that is cut out (transparent) or
/// painted in one colour, with a camera pill drawn on it.
private func phone(_ name: String, w: Int = 400, h: Int = 800, body: TopLeft, bodyRadius: Double = 60,
                   screen: TopLeft, screenRadius: Double, screenColor: CGColor? = nil, opaqueBackground: CGColor? = nil,
                   camera: Bool = true) throws -> URL {
    try mockupPNG(name, w, h) { ctx in
        if let bg = opaqueBackground {
            ctx.setFillColor(bg)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        ctx.setFillColor(srgb(0.16, 0.16, 0.18))
        ctx.addPath(roundedPath(body.cg(h), bodyRadius))
        ctx.fillPath()
        if let screenColor {
            ctx.setFillColor(screenColor)
            ctx.addPath(roundedPath(screen.cg(h), screenRadius))
            ctx.fillPath()
        } else {
            ctx.setBlendMode(.clear)
            ctx.addPath(roundedPath(screen.cg(h), screenRadius))
            ctx.fillPath()
            ctx.setBlendMode(.normal)
        }
        if camera {
            let pill = TopLeft(x: screen.x + screen.w / 2 - 40, y: screen.y + 14, w: 80, h: 22)
            ctx.setFillColor(srgb(0, 0, 0))
            ctx.addPath(roundedPath(pill.cg(h), 11))
            ctx.fillPath()
        }
    }
}

/// Alpha of one pixel of an image (top-left origin).
private func alpha(_ image: CGImage, _ x: Int, _ y: Int) -> UInt8 {
    let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setBlendMode(.copy)
    ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    return ctx.data!.assumingMemoryBound(to: UInt8.self)[3]
}

@Suite("Diaporama · écran d'une maquette")
struct MockupScreenTests {
    @Test func transparentScreenIsFound() throws {
        let url = try phone("transparent", body: TopLeft(x: 20, y: 20, w: 360, h: 760),
                            screen: TopLeft(x: 40, y: 60, w: 320, h: 680), screenRadius: 40)
        let m = try DeviceMockup.load(url)
        #expect(m.width == 400 && m.height == 800)
        #expect(m.fill == .transparent)
        #expect(abs(m.screen.x - 40) <= 1 && abs(m.screen.y - 60) <= 1)
        #expect(abs(m.screen.width - 320) <= 2 && abs(m.screen.height - 680) <= 2)
        #expect(abs(m.screen.cornerRadius - 40) <= 6)
        // The camera drawn on the glass stays on the mockup; the screen is clear around it.
        #expect(alpha(m.image, 200, 400) == 0)
        #expect(alpha(m.image, 200, 85) == 255)
        #expect(alpha(m.image, 25, 400) == 255)
    }

    @Test func plainScreenIsFoundAndCleared() throws {
        // No transparency at all: white around the phone, a green screen with sharp corners.
        let url = try phone("vert", body: TopLeft(x: 30, y: 30, w: 340, h: 740), screen: TopLeft(x: 50, y: 80, w: 300, h: 600),
                            screenRadius: 0, screenColor: srgb(0, 1, 0), opaqueBackground: srgb(1, 1, 1), camera: false)
        let m = try DeviceMockup.load(url)
        guard case .plain(let r, let g, let b)? = m.fill else { Issue.record("plain screen expected, got \(String(describing: m.fill))"); return }
        #expect(r < 30 && g > 225 && b < 30)
        #expect(m.screen == MockupScreen(x: 50, y: 80, width: 300, height: 600, cornerRadius: 0))
        // The green is cleared, with its edge; the body and the white around stay.
        #expect(alpha(m.image, 200, 380) == 0)
        #expect(alpha(m.image, 50, 80) == 0)
        #expect(alpha(m.image, 40, 380) == 255)
        #expect(alpha(m.image, 5, 5) == 255)
    }

    @Test func roundedCornersAreMeasured() throws {
        for radius in [0.0, 24, 60, 110] {
            let url = try phone("coins-\(Int(radius))", body: TopLeft(x: 20, y: 20, w: 360, h: 760),
                                screen: TopLeft(x: 44, y: 64, w: 312, h: 672), screenRadius: radius, camera: false)
            let m = try DeviceMockup.load(url)
            #expect(abs(m.screen.cornerRadius - radius) <= max(4, radius * 0.12), "radius \(radius) → \(m.screen.cornerRadius)")
        }
        // With round corners, the corner of the bounds is not part of the screen; its middle is.
        let url = try phone("pilule", body: TopLeft(x: 20, y: 20, w: 360, h: 760), screen: TopLeft(x: 44, y: 64, w: 312, h: 672),
                            screenRadius: 90, camera: false)
        let d = try #require(Self.detection(url))
        let b = d.bounds
        func clip(_ x: Int, _ y: Int) -> UInt8 { d.clip[(y - b.y) * b.w + (x - b.x)] }
        #expect(clip(44, 64) == 0)
        #expect(clip(44 + 156, 64 + 336) == 255)
        #expect(clip(44 + 156, 64) == 255)
        #expect(d.fillRatio > 0.95 && d.fillRatio < 1)
    }

    @Test func mockupWithoutScreenIsRefused() throws {
        // A body with nothing cut out.
        let solid = try mockupPNG("plein", 300, 600) { ctx in
            ctx.setFillColor(srgb(0.2, 0.2, 0.2))
            ctx.addPath(roundedPath(CGRect(x: 20, y: 20, width: 260, height: 560), 40))
            ctx.fillPath()
        }
        #expect(throws: DeviceMockupError.screenNotFound("plein.png")) { try DeviceMockup.load(solid) }
        #expect(Self.detection(solid) == nil)
        // A screen that runs off the picture is not closed by the device.
        let open = try phone("ouvert", body: TopLeft(x: 20, y: 20, w: 360, h: 800), screen: TopLeft(x: 40, y: 60, w: 320, h: 760),
                             screenRadius: 0, camera: false)
        #expect(Self.detection(open) == nil)
        // A round screen (a watch) is not a screen for the slideshow.
        let round = try mockupPNG("rond", 400, 400) { ctx in
            ctx.setFillColor(srgb(0.2, 0.2, 0.2))
            ctx.fillEllipse(in: CGRect(x: 20, y: 20, width: 360, height: 360))
            ctx.setBlendMode(.clear)
            ctx.fillEllipse(in: CGRect(x: 60, y: 60, width: 280, height: 280))
        }
        #expect(Self.detection(round) == nil)
        // Too small to be a screen.
        let tiny = try phone("minuscule", body: TopLeft(x: 20, y: 20, w: 360, h: 760), screen: TopLeft(x: 190, y: 390, w: 12, h: 12),
                             screenRadius: 0, camera: false)
        #expect(Self.detection(tiny) == nil)
    }

    @Test func transparentScreenWinsOverPlainAreas() throws {
        // A tablet: transparent screen, and a large plain grey panel under it on the body that is not a screen.
        let url = try mockupPNG("tablette", 600, 500) { ctx in
            ctx.setFillColor(srgb(0.1, 0.1, 0.1))
            ctx.addPath(roundedPath(CGRect(x: 10, y: 10, width: 580, height: 480), 30))
            ctx.fillPath()
            ctx.setFillColor(srgb(0.6, 0.6, 0.6))
            ctx.fill(CGRect(x: 30, y: 30, width: 540, height: 170))
            ctx.setBlendMode(.clear)
            ctx.fill(CGRect(x: 40, y: 220, width: 520, height: 250))
        }
        let m = try DeviceMockup.load(url)
        #expect(m.fill == .transparent)
        #expect(m.screen == MockupScreen(x: 40, y: 30, width: 520, height: 250, cornerRadius: 0))
    }

    @Test func noisyPlainScreenIsFound() throws {
        // A plain magenta screen with a little noise, as after JPEG compression.
        let w = 300, h = 520
        var px = [UInt8](repeating: 255, count: w * h * 4)
        var seed: UInt32 = 7
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let inBody = x >= 20 && x < 280 && y >= 20 && y < 500
                let inScreen = x >= 40 && x < 260 && y >= 50 && y < 470
                seed = seed &* 1_103_515_245 &+ 12345
                let n = Int((seed >> 16) % 13) - 6
                if inScreen {
                    px[i] = UInt8(clamping: 230 + n); px[i + 1] = UInt8(clamping: 20 + n); px[i + 2] = UInt8(clamping: 200 + n)
                } else if inBody {
                    px[i] = 30; px[i + 1] = 30; px[i + 2] = 34
                }
            }
        }
        let d = try #require(MockupScreenDetector.detect(rgba: px, width: w, height: h))
        #expect(d.screen.rect == SlideshowRect(x: 40, y: 50, w: 220, h: 420))
        #expect(!d.cut.isEmpty)
    }

    @Test func screenSetByHandIsCutOut() throws {
        // A plain screen whose colour is close to the body: set by hand.
        let url = try phone("main", body: TopLeft(x: 20, y: 20, w: 360, h: 760), screen: TopLeft(x: 40, y: 60, w: 320, h: 680),
                            screenRadius: 30, screenColor: srgb(0.2, 0.2, 0.22), camera: false)
        let manual = MockupScreen(x: 40, y: 60, width: 320, height: 680, cornerRadius: 30)
        let m = try DeviceMockup.load(url, manualScreen: manual)
        #expect(!m.detected)
        #expect(m.screen == manual)
        #expect(alpha(m.image, 200, 400) == 0)
        #expect(alpha(m.image, 30, 400) == 255)
        // Outside the mockup: refused.
        #expect(throws: DeviceMockupError.screenOutside("main.png")) {
            try DeviceMockup.load(url, manualScreen: MockupScreen(x: 500, y: 900, width: 100, height: 100))
        }
    }

    @Test func manualScreenParsing() {
        #expect(MockupScreen.parse("60,58,1060,2300,120") == MockupScreen(x: 60, y: 58, width: 1060, height: 2300, cornerRadius: 120))
        #expect(MockupScreen.parse("10, 20, 300, 400") == MockupScreen(x: 10, y: 20, width: 300, height: 400, cornerRadius: 0))
        #expect(MockupScreen.parse("10,20,300") == nil)
        #expect(MockupScreen.parse("10,20,4,400") == nil)
        #expect(MockupScreen.parse("-1,20,300,400") == nil)
        #expect(MockupScreen(x: -10, y: 5, width: 100, height: 50, cornerRadius: 80).clamped(toWidth: 60, height: 40)
                == MockupScreen(x: 0, y: 5, width: 60, height: 35, cornerRadius: 18))
    }

    @Test func mockupLayoutPutsThePictureOnTheScreen() {
        let canvas = CGSize(width: 1920, height: 1080)
        let mockup = SlideshowMockup(width: 1000, height: 2000, screen: MockupScreen(x: 101, y: 151, width: 799, height: 1699, cornerRadius: 90))
        for fit in SlideshowFit.allCases {
            let l = SlideshowGeometry.layout(media: CGSize(width: 4000, height: 3000), canvas: canvas, fit: fit, marginPercent: 5,
                                             cornerPercent: 30, device: .mockup, mockup: mockup)
            let body = try! #require(l.body)
            #expect(l.mockup)
            // The mockup keeps its shape, inside the margin, centred.
            #expect(body.h == 972 && abs(body.w - 486) <= 2)
            #expect(body.y == 54 && abs(body.x + body.w / 2 - 960) <= 2)
            // The screen is even and covers the scaled screen.
            let s = l.screen
            #expect([s.x, s.y, s.w, s.h].allSatisfy { $0 % 2 == 0 })
            let scale = Double(body.h) / 2000
            #expect(Double(s.x) <= Double(body.x) + 101 * scale && Double(s.x + s.w) >= Double(body.x) + 900 * scale)
            #expect(Double(s.y) <= Double(body.y) + 151 * scale && Double(s.y + s.h) >= Double(body.y) + 1850 * scale)
            #expect(abs(l.screenRadius - 90 * scale) < 1)
            let p = l.picture
            if fit == .fill {
                #expect(p.visibleW == s.w && p.visibleH == s.h && p.x == s.x && p.y == s.y)
            } else {
                #expect(p.visibleW == s.w && p.visibleH < s.h && p.y > s.y)
            }
        }
        // Without its picture, a mockup device leaves the picture on its own.
        let alone = SlideshowGeometry.layout(media: canvas, canvas: canvas, fit: .fit, marginPercent: 0, cornerPercent: 0, device: .mockup)
        #expect(alone.body == nil && !alone.mockup)
    }

    @Test func aMockupLongerThan8192PixelsKeepsItsScreenInFilePixels() throws {
        // 1000 × 10000: read at 820 × 8192. The screen set by hand (and the one found) are in pixels of the file, like
        // the window's sheet and --mockup-screen.
        let url = try phone("grande", w: 1000, h: 10000, body: TopLeft(x: 50, y: 100, w: 900, h: 9800), bodyRadius: 120,
                            screen: TopLeft(x: 100, y: 1000, w: 800, h: 8000), screenRadius: 0, camera: false)
        let manual = MockupScreen(x: 100, y: 1000, width: 800, height: 8000)
        let m = try DeviceMockup.load(url, manualScreen: manual)
        #expect(m.width == 1000 && m.height == 10000)
        #expect(m.image.height == 8192)
        #expect(m.screen == manual)
        // Cleared where the screen is, kept on the body (pixels of the picture read).
        let k = Double(m.image.height) / 10000
        #expect(alpha(m.image, Int(500 * k), Int(5000 * k)) == 0)
        #expect(alpha(m.image, Int(75 * k), Int(5000 * k)) == 255)
        #expect(alpha(m.image, Int(500 * k), Int(600 * k)) == 255)

        let found = try DeviceMockup.load(url)
        #expect(found.width == 1000 && found.height == 10000)
        #expect(abs(found.screen.x - 100) <= 3 && abs(found.screen.y - 1000) <= 3)
        #expect(abs(found.screen.width - 800) <= 4 && abs(found.screen.height - 8000) <= 4)

        // On the frame, the screen's shape lies where the layout puts the pictures.
        let canvas = CGSize(width: 1080, height: 1920)
        for mockup in [m, found] {
            let l = SlideshowGeometry.layout(media: CGSize(width: 1080, height: 1920), canvas: canvas, fit: .fill, marginPercent: 0,
                                             cornerPercent: 0, device: .mockup, mockup: mockup.geometry)
            let body = try #require(l.body)
            let placed = try #require(mockup.placed(canvas: canvas, body: body))
            let s = l.screen
            #expect(gray(placed.clip, s.x + 6, s.y + 6) > 200)
            #expect(gray(placed.clip, s.x + s.w - 6, s.y + s.h - 6) > 200)
            #expect(gray(placed.clip, s.x - 6, s.y + s.h / 2) < 50)
            #expect(gray(placed.clip, s.x + s.w / 2, s.y - 6) < 50)
            #expect(gray(placed.clip, s.x + s.w / 2, s.y + s.h + 6) < 50)
        }
    }

    /// Value of one pixel of a DeviceGray image (top-left origin).
    private func gray(_ image: CGImage, _ x: Int, _ y: Int) -> UInt8 {
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return ctx.data!.assumingMemoryBound(to: UInt8.self)[0]
    }

    private static func detection(_ url: URL) -> MockupScreenDetection? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
        return MockupScreenDetector.detect(rgba: bytes, width: image.width, height: image.height)
    }
}
