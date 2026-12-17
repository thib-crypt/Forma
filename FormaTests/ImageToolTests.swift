import Foundation
import CoreGraphics
import Testing

@Suite("Outils image · rogner")
struct CropToolTests {
    @Test func aspectRatioParsing() {
        #expect(AspectRatio("16:9") == AspectRatio(16, 9))
        #expect(AspectRatio(" 4 x 5 ") == AspectRatio(4, 5))
        #expect(AspectRatio("3/2")?.label == "3:2")
        #expect(AspectRatio("16×9")?.swapped == AspectRatio(9, 16))
        for bad in ["", "16", "16:0", "1.5:1", "a:b", "0:9", "16:9:1", "20000:1"] { #expect(AspectRatio(bad) == nil) }
    }

    @Test func defaultsFollowTheReference() {
        let o = CropOptions()
        #expect(o.mode == .margins)
        #expect(o.ratio == "16:9")
        #expect(o.anchor == .center)
        #expect(o.fuzz == 5)
        // Nothing to crop yet: the run waits for a margin or auto-trim.
        #expect(o.problem != nil)
    }

    @Test func toleranceRange() {
        var o = CropOptions()
        #expect(CropOptions.fuzzRange == 0...50)
        o.fuzz = 80; #expect(o.clampedFuzz == 50)
        o.fuzz = -3; #expect(o.clampedFuzz == 0)
        #expect(EdgeDetection.threshold(fuzz: 0) == 0)
        #expect(EdgeDetection.threshold(fuzz: 50) == 128)
        #expect(EdgeDetection.threshold(fuzz: 5) == 13)
    }

    @Test func problems() {
        var o = CropOptions()
        o.autoTrim = true
        #expect(o.problem == nil)
        o.autoTrim = false
        o.edges.top = 10
        #expect(o.problem == nil)
        o.edges.left = -1
        #expect(o.problem != nil)
        o.mode = .aspectRatio
        o.ratio = "nope"
        #expect(o.problem != nil)
        o.ratio = "1:1"
        #expect(o.problem == nil)
    }

    @Test func largestRatioRectangleAndAnchors() {
        let size = CGSize(width: 4000, height: 3000)
        let r = AspectRatio(16, 9)
        #expect(CropGeometry.aspect(size, ratio: r, anchor: .center) == CGRect(x: 0, y: 375, width: 4000, height: 2250))
        #expect(CropGeometry.aspect(size, ratio: r, anchor: .top) == CGRect(x: 0, y: 0, width: 4000, height: 2250))
        #expect(CropGeometry.aspect(size, ratio: r, anchor: .bottom) == CGRect(x: 0, y: 750, width: 4000, height: 2250))
        // Left and right only matter when the width is cut.
        #expect(CropGeometry.aspect(size, ratio: r, anchor: .left).minX == 0)
        let square = AspectRatio(1, 1)
        #expect(CropGeometry.aspect(size, ratio: square, anchor: .left) == CGRect(x: 0, y: 0, width: 3000, height: 3000))
        #expect(CropGeometry.aspect(size, ratio: square, anchor: .right) == CGRect(x: 1000, y: 0, width: 3000, height: 3000))
        #expect(CropGeometry.aspect(size, ratio: square, anchor: .top) == CGRect(x: 500, y: 0, width: 3000, height: 3000))
    }

    @Test func smartAnchorCentresOnTheSalientAreaWithinTheImage() {
        let size = CGSize(width: 4000, height: 3000)
        let square = AspectRatio(1, 1)
        // Subject on the right: the crop slides right but stays inside.
        let right = CropGeometry.aspect(size, ratio: square, anchor: .smart, salient: CGRect(x: 3500, y: 1000, width: 400, height: 400))
        #expect(right == CGRect(x: 1000, y: 0, width: 3000, height: 3000))
        let middle = CropGeometry.aspect(size, ratio: square, anchor: .smart, salient: CGRect(x: 1600, y: 1000, width: 400, height: 400))
        #expect(middle == CGRect(x: 300, y: 0, width: 3000, height: 3000))
        // Nothing salient: centred.
        #expect(CropGeometry.aspect(size, ratio: square, anchor: .smart, salient: nil).minX == 500)
    }

    @Test func marginsThenTrim() {
        let size = CGSize(width: 1000, height: 800)
        let edges = CropEdges(top: 10, bottom: 20, left: 30, right: 40)
        #expect(CropGeometry.margins(size, edges) == CGRect(x: 30, y: 10, width: 930, height: 770))
        #expect(CropGeometry.margins(size, CropEdges(top: 500, bottom: 300)) == nil)
        let trimmed = CGRect(x: 0, y: 100, width: 600, height: 600)
        #expect(CropGeometry.marginsCrop(size, edges: edges, trimmed: trimmed) == CGRect(x: 30, y: 100, width: 570, height: 600))
        #expect(CropGeometry.marginsCrop(size, edges: edges, trimmed: nil) == CGRect(x: 30, y: 10, width: 930, height: 770))
    }

    @Test func millimetres() {
        #expect(abs(CropGeometry.points(mm: 25.4) - 72) < 1e-9)
        #expect(abs(CropGeometry.millimetres(points: CropGeometry.points(mm: 15)) - 15) < 1e-9)
    }

    @Test func pageSpaceRoundTripForEveryRotation() {
        let box = CGRect(x: 10, y: 20, width: 600, height: 800)
        let visual = CGRect(x: 15, y: 40, width: 100, height: 200)
        for rotation in [0, 90, 180, 270, -90, 450] {
            let page = CropGeometry.pageRect(visual: visual, box: box, rotation: rotation)
            #expect(box.contains(page))
            #expect(CropGeometry.visualRect(page: page, box: box, rotation: rotation) == visual)
        }
        // Upright: top-left visual origin ↔ bottom-left page origin.
        #expect(CropGeometry.pageRect(visual: visual, box: box, rotation: 0) == CGRect(x: 25, y: 580, width: 100, height: 200))
        #expect(CropGeometry.visualSize(box, rotation: 90) == CGSize(width: 800, height: 600))
    }

    // MARK: Edge detection on synthetic bitmaps

    private func bitmap(_ w: Int, _ h: Int, fill: (UInt8, UInt8, UInt8, UInt8)) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) { p[i * 4] = fill.0; p[i * 4 + 1] = fill.1; p[i * 4 + 2] = fill.2; p[i * 4 + 3] = fill.3 }
        return p
    }

    private func paint(_ p: inout [UInt8], _ w: Int, _ r: CGRect, _ c: (UInt8, UInt8, UInt8, UInt8)) {
        for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) {
            let i = (y * w + x) * 4
            p[i] = c.0; p[i + 1] = c.1; p[i + 2] = c.2; p[i + 3] = c.3
        } }
    }

    @Test func contentBoxOnAWhiteBorder() {
        var p = bitmap(100, 80, fill: (255, 255, 255, 255))
        paint(&p, 100, CGRect(x: 20, y: 10, width: 50, height: 30), (200, 30, 30, 255))
        #expect(EdgeDetection.contentBox(rgba: p, width: 100, height: 80, fuzz: 5) == CGRect(x: 20, y: 10, width: 50, height: 30))
    }

    @Test func toleranceDecidesWhatIsBorder() {
        var p = bitmap(60, 60, fill: (250, 250, 250, 255))
        // A near-white halo (8 levels darker) around a dark square.
        paint(&p, 60, CGRect(x: 10, y: 10, width: 40, height: 40), (242, 242, 242, 255))
        paint(&p, 60, CGRect(x: 20, y: 20, width: 20, height: 20), (0, 0, 0, 255))
        #expect(EdgeDetection.contentBox(rgba: p, width: 60, height: 60, fuzz: 1) == CGRect(x: 10, y: 10, width: 40, height: 40))
        #expect(EdgeDetection.contentBox(rgba: p, width: 60, height: 60, fuzz: 5) == CGRect(x: 20, y: 20, width: 20, height: 20))
    }

    @Test func borderColourIsTheOneMostCornersShare() {
        var p = bitmap(50, 50, fill: (0, 0, 255, 255))
        paint(&p, 50, CGRect(x: 0, y: 0, width: 1, height: 1), (255, 0, 0, 255))   // one odd corner
        paint(&p, 50, CGRect(x: 20, y: 20, width: 5, height: 5), (255, 255, 0, 255))
        #expect(EdgeDetection.contentBox(rgba: p, width: 50, height: 50, fuzz: 5) == CGRect(x: 0, y: 0, width: 25, height: 25))
    }

    @Test func transparentBorderAndBlankImages() {
        var p = bitmap(40, 40, fill: (0, 0, 0, 0))
        #expect(EdgeDetection.contentBox(rgba: p, width: 40, height: 40, fuzz: 5) == nil)
        paint(&p, 40, CGRect(x: 5, y: 6, width: 7, height: 8), (0, 0, 0, 255))
        #expect(EdgeDetection.contentBox(rgba: p, width: 40, height: 40, fuzz: 5) == CGRect(x: 5, y: 6, width: 7, height: 8))
    }

    @Test func inkOnPaper() {
        var g = [UInt8](repeating: 255, count: 100 * 100)
        #expect(EdgeDetection.inkBox(gray: g, width: 100, height: 100, fuzz: 5) == nil)
        for y in 30..<40 { for x in 12..<70 { g[y * 100 + x] = 40 } }
        g[90 * 100 + 90] = 250   // paper noise, under the tolerance
        #expect(EdgeDetection.inkBox(gray: g, width: 100, height: 100, fuzz: 5) == CGRect(x: 12, y: 30, width: 58, height: 10))
    }

    @Test func outputNames() {
        let jpg = URL(fileURLWithPath: "/tmp/Vacances été.jpeg")
        #expect(ToolNaming.cropped(jpg) == "Vacances été_rogné")
        #expect(ToolNaming.croppedExtension(jpg) == "jpg")
        #expect(ToolNaming.croppedExtension(URL(fileURLWithPath: "/tmp/a.PDF")) == "pdf")
        #expect(ToolNaming.croppedExtension(URL(fileURLWithPath: "/tmp/a.webp")) == "png")
        #expect(ToolNaming.croppedExtension(URL(fileURLWithPath: "/tmp/a.CR3")) == "png")
    }
}

@Suite("Outils image · détourer, agrandir, vectoriser")
struct ImageToolOptionTests {
    @Test func cutoutNamesAndColours() {
        let u = URL(fileURLWithPath: "/tmp/photo.HEIC")
        #expect(ToolNaming.cutout(u) == "photo_détouré")
        var o = RemoveBackgroundOptions()
        #expect(o.format == .png && o.backgroundRGB == nil && !o.cropToSubject)
        o.background = "#FF8000"
        #expect(o.backgroundRGB.map { [$0.r, $0.g, $0.b] } == [1, 128.0 / 255, 0])
        #expect(HexColor.parse("12ab9F") != nil)
        #expect(HexColor.parse("#12ab9") == nil)
        #expect(HexColor.string(r: 1, g: 0, b: 0) == "#FF0000")
    }

    @Test func upscaleFactorLimitsAndNames() {
        #expect(UpscaleFactor(scale: 4) == .x4)
        #expect(UpscaleFactor(scale: nil) == .x2)
        #expect(UpscaleFactor(scale: 3) == .x2)
        #expect(UpscaleFactor.x4.maxInputPixels >= 4032 * 3024)
        #expect(UpscaleFactor.x2.maxInputPixels == 50_000_000)
        #expect(UpscaleNaming.pattern("{original}@2x", factor: 4) == "{original}@4x")
        #expect(UpscaleNaming.pattern("{original}@2x", factor: 2) == "{original}@2x")
        #expect(UpscaleNaming.pattern("{original}_x2", factor: 4) == "{original}_x4")
        #expect(UpscaleNaming.pattern("{original}-grand", factor: 4) == "{original}-grand")
        #expect(UpscaleNaming.pattern("", factor: 4) == "{original}@4x")
    }

    @Test func vectorizeStylesMapToPresets() {
        #expect(VectorizeStyle.allCases.map(\.preset) == ["poster", "photo", "bw"])
        #expect(VectorizeStyle(cli: "BW") == .blackWhite)
        #expect(VectorizeStyle(cli: "poster") == .logo)
        #expect(VectorizeStyle(cli: "sepia") == nil)
        var o = VectorizeOptions()
        #expect(o.style == .logo)
        let a = URL(fileURLWithPath: "/tmp/a.png"), b = URL(fileURLWithPath: "/tmp/b.png")
        o.styles[a.path] = .photo
        #expect(o.style(for: a) == .photo && o.style(for: b) == .logo)
        #expect(o.forStorage.styles.isEmpty)
        #expect(VectorizeOptions.arguments(input: "i.png", output: "o.svg", style: .blackWhite)
                == ["--input", "i.png", "--output", "o.svg", "--preset", "bw"])
        #expect(ToolNaming.vectorized(URL(fileURLWithPath: "/tmp/logo.final.png")) == "logo.final")
    }

    @Test func optionsRoundTrip() throws {
        var crop = CropOptions()
        crop.mode = .aspectRatio; crop.ratio = "9:16"; crop.anchor = .smart; crop.edges.left = 12.5
        #expect(try JSONDecoder().decode(CropOptions.self, from: JSONEncoder().encode(crop)) == crop)
        var icons = AppIconsOptions()
        icons.windows = false; icons.shape = .continuous
        #expect(try JSONDecoder().decode(AppIconsOptions.self, from: JSONEncoder().encode(icons)) == icons)
    }
}

@Suite("Outils image · icônes d'app")
struct AppIconTests {
    @Test func icnsSizesGoTo1024() {
        #expect(IconSizes.iconset.count == 10)
        #expect(IconSizes.icns == [16, 32, 64, 128, 256, 512, 1024])
        #expect(IconSizes.iconset.map(\.name).contains("icon_512x512@2x.png"))
        #expect(IconSizes.iconset.first { $0.name == "icon_16x16@2x.png" }?.pixels == 32)
        #expect(IconSizes.ico == [16, 24, 32, 48, 64, 128, 256])
    }

    @Test func icoDirectory() throws {
        let fake = IconSizes.ico.map { (side: $0, png: Data(repeating: UInt8($0 % 251), count: $0)) }
        let data = try #require(ICOFile.build(fake))
        #expect(ICOFile.sides(data) == IconSizes.ico)
        // Header: reserved 0, type 1 (icon), count.
        #expect(Array(data.prefix(6)) == [0, 0, 1, 0, UInt8(IconSizes.ico.count), 0])
        // 256 is stored as 0 in the one-byte width.
        let lastEntry = 6 + 16 * (IconSizes.ico.count - 1)
        #expect(data[lastEntry] == 0 && data[lastEntry + 1] == 0)
        #expect(data.count == 6 + 16 * fake.count + fake.reduce(0) { $0 + $1.png.count })
        #expect(ICOFile.build([]) == nil)
        #expect(ICOFile.build([(side: 512, png: Data([1]))]) == nil)
    }

    @Test func iOSContentsJSON() throws {
        let json = try #require(JSONSerialization.jsonObject(with: IconSizes.iOSContentsJSON()) as? [String: Any])
        let images = try #require(json["images"] as? [[String: String]])
        #expect(images.count == 1)
        #expect(images[0]["filename"] == IconSizes.iOSFileName)
        #expect(images[0]["idiom"] == "universal")
        #expect(images[0]["platform"] == "ios")
        #expect(images[0]["size"] == "1024x1024")
        #expect((json["info"] as? [String: Any])?["author"] as? String == "xcode")
    }

    @Test func optionsAndFolder() {
        var o = AppIconsOptions()
        #expect(o.macOS && o.windows && o.iOS && o.shape == .none && o.hasTarget)
        o.macOS = false; o.windows = false; o.iOS = false
        #expect(!o.hasTarget)
        #expect(ToolNaming.appIconsFolder(URL(fileURLWithPath: "/tmp/Logo.png")) == "Logo (icônes d'app)")
        #expect(IconSizes.recommendedSource == 1024)
    }

    @Test func continuousShapeStaysInsideItsSquare() {
        let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
        let pts = IconGeometry.continuousSquare(in: rect)
        #expect(pts.count > 100)
        #expect(pts.allSatisfy { rect.insetBy(dx: -0.01, dy: -0.01).contains($0) })
        // The corner is cut (no point at the very corner), the edge middles are reached.
        #expect(!pts.contains { abs($0.x - rect.minX) < 1 && abs($0.y - rect.minY) < 1 })
        #expect(pts.contains { abs($0.x - rect.minX) < 0.5 && abs($0.y - rect.midY) < 200 })
    }
}

@Suite("Outils image · cache de l'aperçu de Rogner")
struct FileVersionTests {
    /// The crop preview cache is keyed on the file as it is on disk: the same file gives the same key, a file
    /// rewritten or touched gives another one, a missing file none.
    @Test func keyFollowsTheFileOnDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("forma-version-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("photo.png")
        try Data(repeating: 1, count: 100).write(to: file)
        let first = try #require(FileVersion(file))
        #expect(FileVersion(file) == first)
        #expect(FileVersion(URL(fileURLWithPath: folder.path + "/./photo.png")) == first)
        // Same size, later date.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: file.path)
        let touched = try #require(FileVersion(file))
        #expect(touched != first && touched.key != first.key)
        // Replaced by another file of another size, with the same date.
        try Data(repeating: 2, count: 150).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: touched.modified!], ofItemAtPath: file.path)
        #expect(FileVersion(file)?.key != touched.key)
        try FileManager.default.removeItem(at: file)
        #expect(FileVersion(file) == nil)
    }
}
