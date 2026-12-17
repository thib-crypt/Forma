import Foundation
import CoreGraphics
import ImageIO
import Testing

// Fixes from the second review of the image tools (Rogner, Supprimer l'arrière-plan, Agrandir, Vectoriser, Icônes
// d'app): files with several images, animation timing, WebP limit, names, inputs the tools cannot read.

@Suite("Outils image · fichiers à plusieurs images")
struct ImageFramesTests {
    @Test func kindOfEachContainer() {
        #expect(ImageFrames.kind(type: "com.compuserve.gif", count: 4) == .animation)
        #expect(ImageFrames.kind(type: "public.png", count: 4) == .animation)          // APNG
        #expect(ImageFrames.kind(type: "org.webmproject.webp", count: 4) == .animation)
        #expect(ImageFrames.kind(type: "public.heics", count: 4) == .animation)
        #expect(ImageFrames.kind(type: "public.avis", count: 4) == .animation)
        #expect(ImageFrames.kind(type: "public.heic", count: 2, fileKeys: ["{HEICS}"]) == .animation)
        #expect(ImageFrames.kind(type: "public.avif", count: 2, fileKeys: ["{AVIS}", "FileSize"]) == .animation)
        // Several images that are not frames: the primary one stands for the file.
        #expect(ImageFrames.kind(type: "public.heic", count: 2) == .single)
        #expect(ImageFrames.kind(type: "public.jpeg", count: 2) == .single)
        #expect(ImageFrames.kind(type: "public.tiff", count: 3) == .pages)
        #expect(ImageFrames.kind(type: "com.apple.icns", count: 10) == .sizes)
        #expect(ImageFrames.kind(type: "com.microsoft.ico", count: 7) == .sizes)
        // One image is always one picture.
        for t in ["com.compuserve.gif", "public.tiff", "com.apple.icns", "public.png"] {
            #expect(ImageFrames.kind(type: t, count: 1) == .single)
        }
        #expect(ImageFrames.kind(type: nil, count: 3) == .single)
    }

    @Test func animationsAreWrittenInAFormatThatAnimates() {
        #expect(ImageFrames.animationWriterType(forExtension: "gif") == "com.compuserve.gif")
        #expect(ImageFrames.animationWriterType(forExtension: "HEIC") == "public.heics")
        #expect(ImageFrames.animationWriterType(forExtension: "heics") == "public.heics")
        #expect(ImageFrames.animationWriterType(forExtension: "png") == "public.png")
        // What the reader gives for a cropped WebP or AVIF sequence.
        #expect(ToolNaming.croppedExtension(URL(fileURLWithPath: "/tmp/a.webp")) == "png")
        #expect(ToolNaming.croppedExtension(URL(fileURLWithPath: "/tmp/a.heics")) == "heics")
        #expect(ToolNaming.croppedExtension(URL(fileURLWithPath: "/tmp/a.avifs")) == "png")
    }
}

@Suite("Outils image · durée des images d'une animation")
struct AnimationTimingTests {
    @Test func namesAreImageIOs() {
        #expect(AnimationTiming.dictionaries == [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary,
                                                 kCGImagePropertyWebPDictionary, kCGImagePropertyHEICSDictionary,
                                                 kCGImagePropertyAVISDictionary].map { $0 as String })
        #expect(AnimationTiming.frameKeys == [kCGImagePropertyAPNGDelayTime as String, kCGImagePropertyAPNGUnclampedDelayTime as String])
        for k in [kCGImagePropertyGIFDelayTime, kCGImagePropertyWebPDelayTime, kCGImagePropertyHEICSDelayTime] {
            #expect(k as String == "DelayTime")
        }
        for k in [kCGImagePropertyAPNGLoopCount, kCGImagePropertyGIFLoopCount, kCGImagePropertyWebPLoopCount,
                  kCGImagePropertyHEICSLoopCount] {
            #expect(k as String == AnimationTiming.loopKey)
        }
    }

    @Test func webPDelaysGoToTheAPNGDictionary() {
        let source: [String: Any] = ["PixelWidth": 200, "PixelHeight": 100, "{WebP}": ["DelayTime": 0.5, "UnclampedDelayTime": 0.5]]
        let p = AnimationTiming.frame(source, writer: "public.png")
        #expect(p["{WebP}"] == nil)
        #expect(p["PixelWidth"] == nil && p["PixelHeight"] == nil)
        let png = p["{PNG}"] as? [String: Any]
        #expect(png?["DelayTime"] as? Double == 0.5)
        #expect(png?["UnclampedDelayTime"] as? Double == 0.5)
        // A PNG frame keeps what its own dictionary holds.
        let apng = AnimationTiming.frame(["{PNG}": ["DelayTime": 0.2, "Gamma": 0.45]], writer: "public.png")
        #expect((apng["{PNG}"] as? [String: Any])?["Gamma"] as? Double == 0.45)
        #expect((apng["{PNG}"] as? [String: Any])?["DelayTime"] as? Double == 0.2)
        // A writer that does not animate gets the properties as they are, without the size.
        let tiff = AnimationTiming.frame(source, writer: "public.tiff")
        #expect(tiff["{WebP}"] != nil && tiff["PixelWidth"] == nil)
    }

    @Test func onlyTheLoopCountCrossesToTheFile() {
        let webp: [String: Any] = ["FileSize": 324, "{WebP}": ["LoopCount": 0, "CanvasPixelWidth": 200, "FrameInfo": [["DelayTime": 0.5]]]]
        let file = AnimationTiming.file(webp, writer: "public.png")
        #expect(file.count == 1)
        #expect((file["{PNG}"] as? [String: Any])?.count == 1)
        #expect((file["{PNG}"] as? [String: Any])?["LoopCount"] as? Int == 0)
        #expect(AnimationTiming.file(["{HEICS}": ["LoopCount": 3]], writer: "com.compuserve.gif").count == 1)
        #expect(AnimationTiming.file(["FileSize": 1], writer: "public.png").isEmpty)
        #expect(AnimationTiming.file(webp, writer: "public.tiff").isEmpty)
    }

    /// A GIF (0.5 s a frame, 3 loops) written again as an APNG with the translated properties plays at the same pace.
    @Test func gifToAPNGKeepsItsPace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("forma-timing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let gif = folder.appendingPathComponent("a.gif"), apng = folder.appendingPathComponent("a.png")
        let frames = try (0..<3).map { i in try #require(Self.picture(shade: Double(i) / 3)) }
        let g = try #require(CGImageDestinationCreateWithURL(gif as CFURL, "com.compuserve.gif" as CFString, 3, nil))
        CGImageDestinationSetProperties(g, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 3]] as CFDictionary)
        for f in frames { CGImageDestinationAddImage(g, f, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.5]] as CFDictionary) }
        #expect(CGImageDestinationFinalize(g))

        let src = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        let d = try #require(CGImageDestinationCreateWithURL(apng as CFURL, "public.png" as CFString, 3, nil))
        let file = (CGImageSourceCopyProperties(src, nil) as? [String: Any]) ?? [:]
        CGImageDestinationSetProperties(d, AnimationTiming.file(file, writer: "public.png") as CFDictionary)
        for i in 0..<3 {
            let props = (CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [String: Any]) ?? [:]
            CGImageDestinationAddImage(d, try #require(CGImageSourceCreateImageAtIndex(src, i, nil)),
                                       AnimationTiming.frame(props, writer: "public.png") as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(d))

        let out = try #require(CGImageSourceCreateWithURL(apng as CFURL, nil))
        #expect(CGImageSourceGetCount(out) == 3)
        for i in 0..<3 {
            let png = (CGImageSourceCopyPropertiesAtIndex(out, i, nil) as? [String: Any])?["{PNG}"] as? [String: Any]
            #expect(abs((png?["DelayTime"] as? Double ?? 0) - 0.5) < 0.01)
        }
        let loops = ((CGImageSourceCopyProperties(out, nil) as? [String: Any])?["{PNG}"] as? [String: Any])?["LoopCount"] as? Int
        #expect(loops == 3)
    }

    static func picture(shade: Double) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: 16, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: shade, green: 0.5, blue: 1 - shade, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 8))
        return ctx.makeImage()
    }
}

@Suite("Outils image · agrandir, icônes, couleurs, PDF")
struct ImageToolReviewFixTests {
    @Test func webPLimitIsCheckedBeforeTheWork() {
        // 4100 × 900 px: ×4 gives 16 400 px, over WebP's 16 383; ×2 fits.
        #expect(UpscaleFactor.webPMaxSide == 16_383)
        #expect(UpscaleFactor.x4.exceedsWebP(width: 4100, height: 900))
        #expect(!UpscaleFactor.x2.exceedsWebP(width: 4100, height: 900))
        #expect(!UpscaleFactor.x4.exceedsWebP(width: 4095, height: 4095))
        #expect(UpscaleFactor.x4.exceedsWebP(width: 900, height: 4096))
        #expect(UpscaleFactor.x2.exceedsWebP(width: 8192, height: 10))
        #expect(UpscaleFactor.x4.webPRefusal(width: 4100, height: 900).contains("×2"))
        #expect(!UpscaleFactor.x2.webPRefusal(width: 8200, height: 900).contains("ou ×2"))
    }

    @Test func factorReadFromTheResultsName() {
        #expect(UpscaleNaming.factor(inName: "photo@4x") == 4)
        #expect(UpscaleNaming.factor(inName: "photo@2x") == 2)
        #expect(UpscaleNaming.factor(inName: "photo_x4") == 4)
        #expect(UpscaleNaming.factor(inName: "photo@4x 2") == 4)        // a free name after a collision
        #expect(UpscaleNaming.factor(inName: "logo@2x@4x") == 4)        // the last mark wins
        #expect(UpscaleNaming.factor(inName: "logo@4x-grand") == 4)
        #expect(UpscaleNaming.factor(inName: "photo") == nil)
        #expect(UpscaleNaming.factor(inName: "img_x20") == nil)
        #expect(UpscaleNaming.factor(inName: "photo@4xmas") == nil)
        // The marks the naming writes are the marks read back.
        for k in [2, 4] {
            let name = UpscaleNaming.pattern("", factor: k).replacingOccurrences(of: "{original}", with: "vacances")
            #expect(UpscaleNaming.factor(inName: name) == k)
        }
    }

    @Test func iconsGoIntoTheOutputFolderOnlyWhenAsked() throws {
        var o = AppIconsOptions()
        #expect(!o.intoOutputFolder)
        // A watched folder, the Finder or the Share menu: an output folder, one image, not asked.
        #expect(!o.writesIntoOutputFolder(hasOutputFolder: true, inputs: 1))
        o.intoOutputFolder = true
        #expect(o.writesIntoOutputFolder(hasOutputFolder: true, inputs: 1))
        #expect(!o.writesIntoOutputFolder(hasOutputFolder: false, inputs: 1))
        #expect(!o.writesIntoOutputFolder(hasOutputFolder: true, inputs: 2))
        #expect(try JSONDecoder().decode(AppIconsOptions.self, from: JSONEncoder().encode(o)) == o)
    }

    @Test func backgroundColourIsNormalised() {
        for typed in ["0x00FF00", "00ff00", "#00FF00", "#0f0", " 0X00ff00 "] {
            #expect(HexColor.normalized(typed) == "#00FF00")
        }
        #expect(HexColor.normalized("#0x00FF00") == nil)   // what the CLI used to store
        var o = RemoveBackgroundOptions()
        o.background = HexColor.normalized("0x00FF00") ?? ""
        #expect(o.backgroundRGB?.g == 1)
    }

    @Test func pdfAnnotationsThatCountAsInk() {
        for shown in ["Square", "FreeText", "Ink", "Stamp", "Widget", "Text", "Highlight", "Circle"] {
            #expect(CropGeometry.annotationCountsAsInk(type: shown, hidden: false))
            #expect(!CropGeometry.annotationCountsAsInk(type: shown, hidden: true))
        }
        #expect(!CropGeometry.annotationCountsAsInk(type: "Link", hidden: false))
        #expect(!CropGeometry.annotationCountsAsInk(type: "Popup", hidden: false))
        #expect(CropGeometry.annotationCountsAsInk(type: nil, hidden: false))
    }

    @Test func imageToolsRefuseWhatOnlyImageMagickReads() {
        let tools: [ToolID] = [.crop, .removeBackground, .vectorize, .appIcons]
        for name in ["logo.svg", "logo.svgz", "a.qoi", "a.xcf", "a.psb"] {
            let url = URL(fileURLWithPath: "/tmp/\(name)")
            for t in tools { #expect(!t.takes(url), "\(t.rawValue) prend \(name)") }
            #expect(ToolID.convert.takes(url))
        }
        #expect(ToolID.upscale.takes(URL(fileURLWithPath: "/tmp/logo.svg")))   // the pipeline reads it with ImageMagick
        for name in ["a.png", "a.heic", "a.jpg", "a.webp", "a.tiff", "a.gif", "a.dng"] {
            for t in tools { #expect(t.takes(URL(fileURLWithPath: "/tmp/\(name)"))) }
        }
        #expect(ToolID.crop.takes(URL(fileURLWithPath: "/tmp/a.pdf")))
    }
}

@Suite("Dossiers surveillés · résultats en dossier")
struct WatchOutputsTests {
    @Test func filesInsideAResultFolderAreRecordedToo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("forma-outputs-\(UUID().uuidString)")
        let icons = root.appendingPathComponent("logo (icônes d'app)")
        let set = icons.appendingPathComponent("AppIcon.appiconset")
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for f in [icons.appendingPathComponent("AppIcon.icns"), icons.appendingPathComponent("AppIcon.ico"),
                  set.appendingPathComponent("AppIcon-1024.png"), set.appendingPathComponent("Contents.json"),
                  icons.appendingPathComponent(".DS_Store")] {
            try Data([1, 2, 3]).write(to: f)
        }
        let single = root.appendingPathComponent("photo_rogné.png")
        try Data([1]).write(to: single)

        let names = Set(WatchOutputs.files([icons, single]).map { $0.path.replacingOccurrences(of: root.path + "/", with: "") })
        #expect(names == ["logo (icônes d'app)", "logo (icônes d'app)/AppIcon.icns", "logo (icônes d'app)/AppIcon.ico",
                          "logo (icônes d'app)/AppIcon.appiconset/AppIcon-1024.png",
                          "logo (icônes d'app)/AppIcon.appiconset/Contents.json", "photo_rogné.png"])
        // A result that is gone is still listed (nothing to look inside).
        #expect(WatchOutputs.files([root.appendingPathComponent("parti.png")]).count == 1)
    }
}
