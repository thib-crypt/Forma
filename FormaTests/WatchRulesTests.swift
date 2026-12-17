import Foundation
import Testing

@Suite("Dossiers surveillés · règles")
struct WatchRulesTests {
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/watch/" + name) }
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test("Arrivées à moins de 10 s : un seul lot, dans l'ordre du Finder")
    func batchesChain() {
        let arrivals = [(url("scan 10.jpg"), t0), (url("scan 2.jpg"), t0.addingTimeInterval(4)),
                        (url("scan 1.jpg"), t0.addingTimeInterval(12))]
        let b = WatchBatching.batches(arrivals, window: 10)
        #expect(b.count == 1)
        #expect(b[0].map(\.lastPathComponent) == ["scan 1.jpg", "scan 2.jpg", "scan 10.jpg"])
    }

    @Test("Un écart de 10 s ou plus ouvre un nouveau lot")
    func batchesSplit() {
        let arrivals = [(url("b.jpg"), t0.addingTimeInterval(10)), (url("a.jpg"), t0), (url("c.jpg"), t0.addingTimeInterval(25))]
        let b = WatchBatching.batches(arrivals, window: 10)
        #expect(b.map { $0.map(\.lastPathComponent) } == [["a.jpg"], ["b.jpg"], ["c.jpg"]])
        #expect(WatchBatching.batches([], window: 10).isEmpty)
    }

    @Test("Filtres : type, taille minimale et maximale")
    func filters() {
        var o = WatchedFolderOptions()
        let images: Set<MediaKind> = [.image]
        #expect(WatchFilter.check(kind: .image, bytes: 10, allowed: images, options: o) == .accept)
        #expect(WatchFilter.check(kind: nil, bytes: 10, allowed: images, options: o) == .unsupported)
        #expect(WatchFilter.check(kind: .video, bytes: 10, allowed: images, options: o) == .wrongKind)
        o.kinds = [.audio]
        #expect(WatchFilter.check(kind: .video, bytes: 10, allowed: Set(MediaKind.allCases), options: o) == .wrongKind)
        #expect(WatchFilter.check(kind: .audio, bytes: 10, allowed: Set(MediaKind.allCases), options: o) == .accept)
        o.kinds = nil
        o.minSizeKB = 100
        o.maxSizeMB = 2
        #expect(WatchFilter.check(kind: .image, bytes: 99 * 1024, allowed: images, options: o) == .tooSmall)
        #expect(WatchFilter.check(kind: .image, bytes: 100 * 1024, allowed: images, options: o) == .accept)
        #expect(WatchFilter.check(kind: .image, bytes: 2 * 1024 * 1024 + 1, allowed: images, options: o) == .tooLarge)
        o.minSizeKB = 0
        o.maxSizeMB = 0
        #expect(WatchFilter.check(kind: .image, bytes: 1, allowed: images, options: o) == .accept)
    }

    @Test("Registre : déjà traité tant que ni la taille ni la date ne changent")
    func ledger() {
        var l = WatchLedger()
        let id = UUID()
        let m = Date(timeIntervalSince1970: 500)
        #expect(!l.contains(id, path: "/a", size: 10, modified: m))
        l.mark(id, path: "/a", size: 10, modified: m)
        #expect(l.contains(id, path: "/a", size: 10, modified: m))
        #expect(!l.contains(id, path: "/a", size: 11, modified: m))
        #expect(!l.contains(id, path: "/a", size: 10, modified: m.addingTimeInterval(5)))
        #expect(!l.contains(UUID(), path: "/a", size: 10, modified: m))
        l.scanned.insert(id.uuidString)
        l.forget(id)
        #expect(!l.contains(id, path: "/a", size: 10, modified: m))
        #expect(!l.scanned.contains(id.uuidString))
    }

    @Test("Registre : les vieilles entrées et les dossiers retirés s'effacent")
    func ledgerPrune() {
        var l = WatchLedger()
        let kept = UUID(), gone = UUID()
        let now = Date()
        l.mark(kept, path: "/new", size: 1, modified: now, at: now)
        l.mark(kept, path: "/old", size: 1, modified: now, at: now.addingTimeInterval(-WatchLedger.ttl - 10))
        l.mark(gone, path: "/x", size: 1, modified: now, at: now)
        l.prune(keeping: [kept], now: now)
        #expect(l.count(kept) == 1)
        #expect(l.count(gone) == 0)
    }

    @Test("Registre : « Tout retraiter » et l'expiration gardent les résultats écrits dans le dossier")
    func ledgerKeepsOutputs() throws {
        var l = WatchLedger()
        let id = UUID()
        let now = Date(), old = now.addingTimeInterval(-WatchLedger.ttl - 10)
        l.mark(id, path: "/in.jpg", size: 1, modified: now, at: old)
        l.mark(id, path: "/in_compressé.jpg", size: 1, modified: now, at: old, output: true)
        l.prune(keeping: [id], now: now)
        #expect(l.count(id) == 1)
        l.mark(id, path: "/in.jpg", size: 1, modified: now)
        l.forget(id)
        #expect(!l.contains(id, path: "/in.jpg", size: 1, modified: now))
        #expect(l.contains(id, path: "/in_compressé.jpg", size: 1, modified: now))
        // A ledger saved before this field reads as inputs.
        let legacy = #"{"folders":{"\#(id.uuidString)":{"/a":{"size":1,"modified":0,"at":0}}},"scanned":[]}"#
        let decoded = try JSONDecoder().decode(WatchLedger.self, from: Data(legacy.utf8))
        #expect(decoded.count(id) == 1)
    }

    @Test("Options : un dossier enregistré avant n'en a pas, des options partielles gardent leurs défauts")
    func optionsDecoding() throws {
        let partial = #"{"prefix":"web-","tool":"imagesToPDF","kinds":["image","hologram"],"destination":"elsewhere","batchWindow":-3}"#
        let o = try JSONDecoder().decode(WatchedFolderOptions.self, from: Data(partial.utf8))
        #expect(o.schemaVersion == 1)
        #expect(o.prefix == "web-")
        #expect(o.tool == .imagesToPDF)
        #expect(o.kinds == [.image])
        #expect(o.destination == .subfolder)
        #expect(o.batchWindow == 10)
        #expect(o.resize.mode == WatchResize.appSettings)

        let future = #"{"schemaVersion":7,"tool":"teleport","resize":{"mode":"fit","width":800,"unknown":1},"deleteOriginals":true}"#
        let f = try JSONDecoder().decode(WatchedFolderOptions.self, from: Data(future.utf8))
        #expect(f.tool == nil)
        #expect(f.resize.mode == "fit" && f.resize.width == 800 && f.resize.height == 1080)
        #expect(f.deleteOriginals)

        var full = WatchedFolderOptions()
        full.toolOptions = ["pageSize": .string("a4"), "quality": .int(70)]
        full.imagePreset = "user:" + UUID().uuidString
        full.minSizeKB = 20
        let back = try JSONDecoder().decode(WatchedFolderOptions.self, from: JSONEncoder().encode(full))
        #expect(back == full)
        #expect(back.schemaVersion == WatchedFolderOptions.schema)
    }

    @Test("Tailles saisies à la main")
    func sizes() {
        #expect(ByteSizeText.kilobytes("500") == 500)
        #expect(ByteSizeText.kilobytes("500 Ko") == 500)
        #expect(ByteSizeText.kilobytes("2MB") == 2048)
        #expect(ByteSizeText.kilobytes("1,5 mo") == 1536)
        #expect(ByteSizeText.kilobytes("1g") == 1_048_576)
        #expect(ByteSizeText.kilobytes("beaucoup") == nil)
        #expect(ByteSizeText.kilobytes("3 To") == nil)
    }
}

@Suite("Dossiers surveillés · « Supprimer les originaux » de la 1.x")
struct WatchOriginalsMigrationTests {
    /// Two folders as Forma 1.5 saved them (no `options`), in preferences with or without the 2.0 `tools` key.
    func stored(globalDelete: Bool?, v2: Bool = false, extraFolder: String? = nil) throws -> [String: Any] {
        let output = globalDelete.map { #","deleteOriginals":\#($0)"# } ?? ""
        let folders = [
            #"{"id":"6F1C2B9E-0D7A-4C1F-9E55-2B7C1D3E4F50","path":"/Users/moi/Scans","enabled":true,"mode":"compress","imageTarget":"WEBP","videoTarget":"MP4","audioTarget":"M4A","includeSubfolders":false,"processExisting":false,"outputSubfolder":"Forma","processedCount":12}"#,
            #"{"id":"0B3D9A11-5E2C-4B8D-A6F7-8C9D0E1F2A3B","path":"/Users/moi/Captures","enabled":false,"mode":"convert","imageTarget":"JPEG","videoTarget":"MP4","audioTarget":"M4A","officeTarget":"PDFDOC","includeSubfolders":true,"processExisting":true,"outputSubfolder":"Convertis","processedCount":0}"#,
        ] + (extraFolder.map { [$0] } ?? [])
        let json = #"{"processing":{"output":{"destination":"alongside","replaceOriginals":false\#(output)}},"lastMode":"compress","watchedFolders":[\#(folders.joined(separator: ","))]\#(v2 ? #","tools":{"upscaleFactor":4}"# : "")}"#
        return try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    func canonical(_ value: Any?) throws -> Data { try JSONSerialization.data(withJSONObject: try #require(value), options: [.sortedKeys]) }

    /// The watched folders, and the global output settings (the other upgrades may add keys elsewhere).
    func watched(_ p: [String: Any]) throws -> Data { try canonical(p["watchedFolders"]) }
    func output(_ p: [String: Any]) throws -> Data { try canonical((p["processing"] as? [String: Any])?["output"]) }

    func folderOptions(_ p: [String: Any]) throws -> [WatchedFolderOptions?] {
        let folders = try #require(p["watchedFolders"] as? [[String: Any]])
        return try folders.map { f in
            guard let o = f["options"] else { return nil }
            return try JSONDecoder().decode(WatchedFolderOptions.self, from: JSONSerialization.data(withJSONObject: o))
        }
    }

    @Test("1.x, réglage global actif : chaque dossier met ses originaux à la Corbeille, le reste ne change pas")
    func legacyOn() throws {
        let before = try stored(globalDelete: true)
        let up = PreferencesMigration.upgrade(before)
        let options = try folderOptions(up)
        #expect(options.count == 2)
        for o in options {
            let o = try #require(o)
            #expect(o.deleteOriginals)
            #expect(o.schemaVersion == 1)
            // Everything else keeps the 1.x behaviour.
            var expected = WatchedFolderOptions(); expected.schemaVersion = 1; expected.deleteOriginals = true
            #expect(o == expected)
        }
        // The folders' own fields and the global setting stay as they were.
        var stripped = up
        stripped["watchedFolders"] = (up["watchedFolders"] as? [[String: Any]])?.map { f in var f = f; f["options"] = nil; return f }
        #expect(try watched(stripped) == watched(before))
        #expect(try output(up) == output(before))
    }

    @Test("1.x, réglage global inactif ou absent : rien ne change")
    func legacyOff() throws {
        for global in [false, nil] as [Bool?] {
            let before = try stored(globalDelete: global)
            let up = PreferencesMigration.upgrade(before)
            #expect(try watched(up) == watched(before))
            #expect(try folderOptions(up).allSatisfy { $0 == nil })
        }
    }

    @Test("Préférences de la 2.0 : jamais touchées, même avec le réglage global actif")
    func version2() throws {
        let own = #"{"id":"9A8B7C6D-5E4F-4A3B-8C2D-1E0F9A8B7C6D","path":"/Users/moi/Web","mode":"compress","imageTarget":"WEBP","videoTarget":"MP4","audioTarget":"M4A","includeSubfolders":false,"processExisting":false,"outputSubfolder":"Forma","processedCount":0,"enabled":true,"options":{"schemaVersion":2,"deleteOriginals":false,"prefix":"web-"}}"#
        let before = try stored(globalDelete: true, v2: true, extraFolder: own)
        let up = PreferencesMigration.upgrade(before)
        #expect(try watched(up) == watched(before))
        #expect(try folderOptions(up)[0] == nil && folderOptions(up)[2]?.deleteOriginals == false)
    }

    @Test("1.x : un dossier qui a déjà ses options garde son choix")
    func legacyWithOwnFolder() throws {
        let own = #"{"id":"9A8B7C6D-5E4F-4A3B-8C2D-1E0F9A8B7C6D","path":"/Users/moi/Web","mode":"compress","imageTarget":"WEBP","videoTarget":"MP4","audioTarget":"M4A","includeSubfolders":false,"processExisting":false,"outputSubfolder":"Forma","processedCount":0,"enabled":true,"options":{"schemaVersion":2,"deleteOriginals":false}}"#
        let up = PreferencesMigration.upgrade(try stored(globalDelete: true, extraFolder: own))
        let options = try folderOptions(up)
        #expect(options[0]?.deleteOriginals == true && options[1]?.deleteOriginals == true)
        #expect(options[2]?.deleteOriginals == false)
        #expect(options[2]?.schemaVersion == 2)
    }

    @Test("Deuxième passage : rien ne change")
    func idempotent() throws {
        for global in [true, false, nil] as [Bool?] {
            for v2 in [false, true] {
                let once = PreferencesMigration.upgrade(try stored(globalDelete: global, v2: v2))
                let twice = PreferencesMigration.upgrade(once)
                #expect(try canonical(twice) == canonical(once))
            }
        }
        // Once the folder was set by hand in 2.0 (here: originals kept) and the 2.0 preferences saved, nothing undoes it.
        var once = PreferencesMigration.upgrade(try stored(globalDelete: true))
        var folders = try #require(once["watchedFolders"] as? [[String: Any]])
        folders[0]["options"] = ["schemaVersion": 2, "deleteOriginals": false] as [String: Any]
        once["watchedFolders"] = folders
        once["tools"] = ["upscaleFactor": 4]
        let again = PreferencesMigration.upgrade(once)
        #expect(try folderOptions(again)[0]?.deleteOriginals == false)
        #expect(try canonical(again) == canonical(once))
    }
}
