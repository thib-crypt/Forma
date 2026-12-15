import Foundation
import Testing

@Suite("Réglages · nommage")
struct NamingTokenTests {
    let v = NamingTokens.Values(original: "IMG_4021", date: Date(timeIntervalSince1970: 0), camera: "iPhone", iso: 64,
                                width: 4032, height: 3024, format: "webp", index: 1)

    @Test func sequencePadsAndStarts() {
        #expect(NamingTokens.render("{sequence:3}", v) == "001")
        #expect(NamingTokens.render("{sequence:3+10}", v) == "010")
        var third = v; third.index = 3
        #expect(NamingTokens.render("{sequence:3+10}", third) == "012")
        #expect(NamingTokens.render("{sequence}", third) == "3")
        var big = v; big.index = 1234
        #expect(NamingTokens.render("{sequence:2}", big) == "1234")
        #expect(NamingTokens.render("photo_{sequence:4}", v) == "photo_0001")
    }

    @Test func isoAndOtherTokens() {
        #expect(NamingTokens.render("{original}_{iso}", v) == "IMG_4021_64")
        #expect(NamingTokens.render("{original}-{width}x{height}", v) == "IMG_4021-4032x3024")
        #expect(NamingTokens.render("{index}", v) == "001")
        #expect(NamingTokens.render("{original}_converti", v) == "IMG_4021_converti")
    }

    @Test func missingAndUnknownTokens() {
        var noISO = v; noISO.iso = nil
        #expect(NamingTokens.render("{original}_{iso}", noISO) == "IMG_4021")
        #expect(NamingTokens.render("{nope}{original}", v) == "IMG_4021")
        #expect(NamingTokens.render("{camera}", NamingTokens.Values(original: "a")) == "a")
        #expect(NamingTokens.render("", v) == "IMG_4021")
        #expect(NamingTokens.render("a/b:c", v) == "a-b-c")
    }

    @Test func overwriteDetection() {
        #expect(NamingTokens.reproducesOriginal("{original}"))
        #expect(NamingTokens.reproducesOriginal(""))
        #expect(NamingTokens.reproducesOriginal(" {original} "))
        #expect(NamingTokens.reproducesOriginal("{original}_{camera}"))       // no camera: same name
        #expect(NamingTokens.reproducesOriginal("{camera}"))
        #expect(!NamingTokens.reproducesOriginal("{original}_converti"))
        #expect(!NamingTokens.reproducesOriginal("{original}_compressé"))
        #expect(!NamingTokens.reproducesOriginal("{original}-{sequence:3}"))
        #expect(!NamingTokens.reproducesOriginal("{date}_{original}"))
        #expect(!NamingTokens.reproducesOriginal("{original}@2x"))
    }

    @Test func example() {
        #expect(NamingTokens.example("{original}_converti", ext: "webp") == "IMG_4021_converti.webp")
        #expect(NamingTokens.example("{date}", ext: "jpg") == "2026-12-15.jpg")
    }
}

@Suite("Réglages · règles de format")
struct FormatRuleTests {
    let rules: [(input: String, output: String)] = [("heic", "JPEG"), ("png", FormatRules.keep)]

    @Test func outcome() {
        #expect(FormatRules.outcome(for: "HEIC", rules: rules) == .format("JPEG"))
        #expect(FormatRules.outcome(for: "png", rules: rules) == .keep)
        #expect(FormatRules.outcome(for: "tiff", rules: rules) == .none)
    }

    @Test func initialOverride() {
        let last = ["jpg": "WEBP", "mp4": "MOV"]
        // A rule wins (applied when the file runs: nothing set on the row).
        #expect(FormatRules.initialOverride(ext: "heic", isImage: true, rules: rules, droppedImageTarget: "PNG", lastUsed: last) == nil)
        // « Convertir les images déposées en » a fixed format.
        #expect(FormatRules.initialOverride(ext: "jpg", isImage: true, rules: rules, droppedImageTarget: "AVIF", lastUsed: last) == "AVIF")
        // Selon le format d'entrée: the last format used for that extension.
        #expect(FormatRules.initialOverride(ext: "JPG", isImage: true, rules: rules, droppedImageTarget: "", lastUsed: last) == "WEBP")
        #expect(FormatRules.initialOverride(ext: "mp4", isImage: false, rules: rules, droppedImageTarget: "AVIF", lastUsed: last) == "MOV")
        #expect(FormatRules.initialOverride(ext: "gif", isImage: true, rules: rules, droppedImageTarget: "", lastUsed: last) == nil)
    }
}

@Suite("Réglages · migration des préférences")
struct PreferencesMigrationTests {
    /// The image settings of Forma 1.5 with its single watermark.
    func legacyImage(path: String?, position: String = "bottomRight", enabled: Bool = true) -> [String: Any] {
        var wm: [String: Any] = ["enabled": enabled, "opacity": 0.5, "relativeSize": 0.2, "margin": 0.04,
                                 "position": position, "applyToVideos": true]
        if let path { wm["imagePath"] = path }
        return ["preset": "balanced", "metadata": "keepEssential", "watermark": wm, "copyright": "© Moi", "copyrightEnabled": true]
    }

    @Test func singleWatermarkBecomesTheLibrary() throws {
        let stored: [String: Any] = ["processing": ["image": legacyImage(path: "/tmp/logo.png")], "lastMode": "convert"]
        let up = PreferencesMigration.upgrade(stored)
        let processing = try #require(up["processing"] as? [String: Any])
        let library = try #require(processing["watermarks"] as? [[String: Any]])
        #expect(library.count == 1)
        let data = try JSONSerialization.data(withJSONObject: library[0])
        let preset = try JSONDecoder().decode(WatermarkPreset.self, from: data)
        #expect(preset.imagePath == "/tmp/logo.png")
        #expect(preset.name == "logo")
        #expect(preset.anchor == .bottomTrailing && !preset.tiled)
        #expect(preset.opacity == 0.5 && preset.scale == 0.2 && preset.scaleBase == .width)
        #expect(preset.marginUnit == .percent && abs(preset.marginX - 4) < 1e-9 && abs(preset.marginY - 4) < 1e-9)
        #expect(preset.applyToVideos)
        // The image settings point to it, and keep everything else.
        let image = try #require(processing["image"] as? [String: Any])
        let wm = try #require(image["watermark"] as? [String: Any])
        #expect(wm["activeID"] as? String == preset.id.uuidString)
        #expect(wm["enabled"] as? Bool == true)
        #expect(image["metadata"] as? String == "keepEssential")
        #expect(image["copyright"] as? String == "© Moi")
        #expect(up["lastMode"] as? String == "convert")
    }

    @Test func tiledAndPresetsAndIdempotence() throws {
        let stored: [String: Any] = [
            "processing": ["image": legacyImage(path: "/tmp/a.png", position: "tiled")],
            "imagePresets": [
                ["id": UUID().uuidString, "name": "Même", "value": legacyImage(path: "/tmp/a.png", position: "tiled")],
                ["id": UUID().uuidString, "name": "Autre", "value": legacyImage(path: "/tmp/b.png", position: "topLeft", enabled: false)],
                ["id": UUID().uuidString, "name": "Sans", "value": legacyImage(path: nil)],
            ],
        ]
        let up = PreferencesMigration.upgrade(stored)
        let processing = try #require(up["processing"] as? [String: Any])
        let library = try #require(processing["watermarks"] as? [[String: Any]])
        #expect(library.count == 2)    // identical watermarks count once
        let presets = try library.map { try JSONDecoder().decode(WatermarkPreset.self, from: JSONSerialization.data(withJSONObject: $0)) }
        #expect(presets[0].tiled)
        #expect(presets[1].anchor == .topLeading)
        let saved = try #require(up["imagePresets"] as? [[String: Any]])
        func active(_ d: [String: Any]?) -> String? { ((d?["watermark"]) as? [String: Any])?["activeID"] as? String }
        #expect(active(saved[0]["value"] as? [String: Any]) == presets[0].id.uuidString)
        #expect(active(saved[1]["value"] as? [String: Any]) == presets[1].id.uuidString)
        #expect(active(saved[2]["value"] as? [String: Any]) == nil)
        // A second run changes nothing.
        let again = PreferencesMigration.upgrade(up)
        #expect(((again["processing"] as? [String: Any])?["watermarks"] as? [[String: Any]])?.count == 2)
    }

    @Test func noWatermarkGivesAnEmptyLibrary() throws {
        let up = PreferencesMigration.upgrade(["processing": ["image": legacyImage(path: nil)]])
        let processing = try #require(up["processing"] as? [String: Any])
        #expect((processing["watermarks"] as? [Any])?.isEmpty == true)
    }

    @Test func scheduledJobsAreMigratedToo() throws {
        let up = PreferencesMigration.upgrade(["scheduledJobs": [["snapshot": ["image": legacyImage(path: "/tmp/c.png")]]]])
        let jobs = try #require(up["scheduledJobs"] as? [[String: Any]])
        let snap = try #require(jobs[0]["snapshot"] as? [String: Any])
        #expect((snap["watermarks"] as? [Any])?.count == 1)
    }

    @Test func arrayElementsGetNewKeys() throws {
        var stored: [String: Any] = ["imagePresets": [["name": "Vieux", "value": ["preset": "balanced", "nested": ["a": 1]]]]]
        PreferencesMigration.fillElements(&stored, key: "imagePresets", field: "value",
                                          defaults: ["preset": "high_quality", "trimBorders": false, "nested": ["a": 0, "b": 2]])
        let value = try #require((stored["imagePresets"] as? [[String: Any]])?.first?["value"] as? [String: Any])
        #expect(value["preset"] as? String == "balanced")       // stored value kept
        #expect(value["trimBorders"] as? Bool == false)          // new key filled
        #expect((value["nested"] as? [String: Any])?["b"] as? Int == 2)
        #expect((value["nested"] as? [String: Any])?["a"] as? Int == 1)
    }

    @Test func watermarkPresetDecodesTolerantly() throws {
        let p = try JSONDecoder().decode(WatermarkPreset.self, from: Data(#"{"name":"Logo","imagePath":"/x.png","scale":null}"#.utf8))
        #expect(p.name == "Logo" && p.scale == nil && p.anchor == .bottomTrailing && p.marginUnit == .pixels)
        let q = try JSONDecoder().decode(WatermarkPreset.self, from: Data(#"{"name":"Logo","imagePath":"/x.png","anchor":"bizarre"}"#.utf8))
        #expect(q.scale == 0.12 && q.anchor == .bottomTrailing)
        let back = try JSONDecoder().decode(WatermarkPreset.self, from: JSONEncoder().encode(p))
        #expect(back == p)
    }
}

@Suite("Réglages · filigranes, métadonnées, icônes, pochettes, rognage")
struct ImageOptionTests {
    @Test func watermarkGeometry() throws {
        var p = WatermarkPreset(name: "a", imagePath: "/a.png")
        p.anchor = .bottomTrailing; p.marginX = 20; p.marginY = 10; p.scale = 0.1; p.scaleBase = .height
        let f = try #require(p.frame(imageW: 1000, imageH: 500, markW: 200, markH: 100))
        #expect(f.h == 50 && f.w == 100)
        #expect(f.x == 880 && f.y == 440)
        p.anchor = .center; p.scale = nil
        let c = try #require(p.frame(imageW: 1000, imageH: 500, markW: 200, markH: 100))
        #expect(c.x == 400 && c.y == 200 && c.w == 200)
        p.anchor = .topLeading; p.marginUnit = .percent; p.marginX = 10; p.marginY = 5
        let t = try #require(p.frame(imageW: 1000, imageH: 500, markW: 200, markH: 100))
        #expect(t.x == 50 && t.y == 25)
        p.tiled = true
        #expect(p.frame(imageW: 1000, imageH: 500, markW: 200, markH: 100) == nil)
    }

    @Test func anchorsCoverTheGrid() {
        #expect(WatermarkAnchor.allCases.map(\.row) == [0, 0, 0, 1, 1, 1, 2, 2, 2])
        #expect(WatermarkAnchor.allCases.map(\.column) == [0, 1, 2, 0, 1, 2, 0, 1, 2])
    }

    @Test func metadataCategories() {
        #expect(MetadataFilter.category(dictionary: "{GPS}", key: "Latitude") == .location)
        #expect(MetadataFilter.category(dictionary: "{IPTC}", key: "City") == .location)
        #expect(MetadataFilter.category(dictionary: "{Exif}", key: "DateTimeOriginal") == .dateTime)
        #expect(MetadataFilter.category(dictionary: "{Exif}", key: "BodySerialNumber") == .identifiers)
        #expect(MetadataFilter.category(dictionary: "{MakerApple}", key: "17") == .identifiers)
        #expect(MetadataFilter.category(dictionary: "{TIFF}", key: "Copyright") == .copyright)
        #expect(MetadataFilter.category(dictionary: "{IPTC}", key: "Credit") == .copyright)
        #expect(MetadataFilter.category(dictionary: "{TIFF}", key: "Model") == .camera)
        #expect(MetadataFilter.category(dictionary: "{Exif}", key: "FNumber") == .camera)
        #expect(MetadataFilter.category(dictionary: "{TIFF}", key: "Orientation") == .orientation)

        let source: [String: Any] = [
            "{GPS}": ["Latitude": 48.8],
            "{Exif}": ["DateTimeOriginal": "2026:01:01 10:00:00", "FNumber": 1.8, "BodySerialNumber": "X1"],
            "{TIFF}": ["Make": "Apple", "Copyright": "© A"],
            "PixelWidth": 100,
        ]
        let essential = MetadataFilter.filter(source, keep: MetadataMode.keepEssential.keptCategories(custom: []))
        #expect(essential["{GPS}"] == nil && essential["PixelWidth"] == nil)
        #expect((essential["{Exif}"] as? [String: Any])?.keys.sorted() == ["DateTimeOriginal", "FNumber"])
        #expect((essential["{TIFF}"] as? [String: Any])?.count == 2)
        let onlyPlace = MetadataFilter.filter(source, keep: [.location])
        #expect(onlyPlace.keys.sorted() == ["{GPS}"])
        #expect(MetadataMode.stripAll.keptCategories(custom: [.camera]).isEmpty)
        #expect(MetadataMode.custom.keptCategories(custom: [.camera]) == [.camera])
        #expect(MetadataMode.keepAll.keptCategories(custom: []).count == 8)
    }

    @Test func iconSizePick() {
        let widths = [16, 32, 128, 512, 1024, 256]
        #expect(IconExtractSize.largest.pick(widths) == 4)
        #expect(IconExtractSize.px256.pick(widths) == 5)
        #expect(IconExtractSize.px64.pick(widths) == 2)        // next larger size
        #expect(IconExtractSize.px1024.pick([16, 32]) == 1)    // none larger: the largest
        #expect(IconExtractSize.all.pick(widths) == nil)
    }

    @Test func coverArtNames() {
        let names = CoverArtNames.parse(" cover.jpg, folder.jpg\nfront ")
        #expect(names == ["cover.jpg", "folder.jpg", "front"])
        #expect(CoverArtNames.find(in: ["Folder.JPG", "cover.png", "a.mp3"], names: names) == "Folder.JPG")
        #expect(CoverArtNames.find(in: ["front.png"], names: names) == "front.png")
        #expect(CoverArtNames.find(in: ["back.jpg"], names: names) == nil)
        #expect(CoverArtNames.find(in: ["Cover.PNG"], names: names) == "Cover.PNG")
        let defaults = CoverArtNames.names(from: CoverArtNames.defaultList)
        #expect(CoverArtNames.find(in: ["AlbumArt.jpg", "x.mp3"], names: defaults) == "AlbumArt.jpg")
        #expect(CoverArtNames.find(in: ["AlbumArt.jpg"], names: CoverArtNames.names(from: "front.jpg")) == nil)
    }

    /// A white 20 × 10 picture with a dark 6 × 4 block at (8, 3), and a few near-white pixels.
    func picture(noise: UInt8 = 0) -> [UInt8] {
        var px = [UInt8](repeating: 255, count: 20 * 10 * 4)
        for y in 3..<7 { for x in 8..<14 { let o = (y * 20 + x) * 4; px[o] = 20; px[o + 1] = 30; px[o + 2] = 40 } }
        if noise > 0 { let o = (1 * 20 + 1) * 4; px[o] = 255 - noise }
        return px
    }

    @Test func edgeTrim() {
        let px = picture()
        let r = px.withUnsafeBytes { EdgeTrimScanner.contentRect(pixels: $0, width: 20, height: 10, bytesPerRow: 80, fuzzPercent: 5) }
        #expect(r == EdgeTrimScanner.Rect(x: 8, y: 3, width: 6, height: 4))
        // A slightly different pixel is border at 5 %, content at 0 %.
        let noisy = picture(noise: 6)
        let tolerant = noisy.withUnsafeBytes { EdgeTrimScanner.contentRect(pixels: $0, width: 20, height: 10, bytesPerRow: 80, fuzzPercent: 5) }
        #expect(tolerant == EdgeTrimScanner.Rect(x: 8, y: 3, width: 6, height: 4))
        let strict = noisy.withUnsafeBytes { EdgeTrimScanner.contentRect(pixels: $0, width: 20, height: 10, bytesPerRow: 80, fuzzPercent: 0) }
        #expect(strict == EdgeTrimScanner.Rect(x: 1, y: 1, width: 13, height: 6))
        // A plain picture has nothing to trim.
        let plain = [UInt8](repeating: 200, count: 20 * 10 * 4)
        #expect(plain.withUnsafeBytes { EdgeTrimScanner.contentRect(pixels: $0, width: 20, height: 10, bytesPerRow: 80, fuzzPercent: 5) } == nil)
    }
}

@Suite("Réglages · fusion tolérante")
struct PreferencesMergeTests {
    struct Box: Codable, Equatable {
        var destination: RequestDestination = .standard
        var nested = Inner()
        struct Inner: Codable, Equatable { var a = 1; var b = "x" }
    }

    func object<T: Encodable>(_ v: T) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) as? [String: Any])
    }

    func merged(_ stored: [String: Any]) throws -> Box {
        let m = PreferencesMigration.merge(try object(Box()), stored)
        return try JSONDecoder().decode(Box.self, from: JSONSerialization.data(withJSONObject: m))
    }

    @Test func anotherEnumCaseReplacesTheDefault() throws {
        for d in [RequestDestination.alongside, .clipboard, .folder("/x")] {
            #expect(try merged(object(Box(destination: d))).destination == d)
        }
    }

    @Test func nestedObjectsStillMerge() throws {
        let b = try merged(["nested": ["a": 5]])
        #expect(b.nested == Box.Inner(a: 5, b: "x"))
        #expect(b.destination == .standard)
    }
}
