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
