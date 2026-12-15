import Foundation
import Testing

@Suite("Requêtes externes · outils")
struct ExternalRequestTests {
    @Test func toolRequestRoundTrips() throws {
        var r = ExternalRequest.tool(.imagesToPDF, source: .service, paths: ["/tmp/b.png", "/tmp/a.png"],
                                     options: ["pageSize": .string("a4"), "quality": .int(70), "nested": .object(["on": .bool(true)])])
        r.destination = .folder("/tmp/out")
        let data = try RequestCodec.encode(r)
        let back = try RequestCodec.decode(data)
        #expect(back.action == .tool)
        #expect(back.tool == .imagesToPDF)
        #expect(back.source == .service)
        #expect(back.paths == r.paths)
        #expect(back.toolOptions == r.toolOptions)
        #expect(back.destination == .folder("/tmp/out"))
        #expect(back.id == r.id)
    }

    @Test func toolOptionsAreAPlainJSONObject() throws {
        let r = ExternalRequest.tool(.splitPDF, source: .cli, paths: ["/a.pdf"], options: ["pageRange": .string("1-3, 5")])
        let json = try #require(String(data: RequestCodec.encode(r), encoding: .utf8))
        #expect(json.contains("\"toolOptions\" : {"))
        #expect(json.contains("\"pageRange\" : \"1-3, 5\""))
        #expect(json.contains("\"tool\" : \"splitPDF\""))
    }

    /// A request written by Forma 1.5 (before tools): every field it had, none of the new ones.
    @Test func olderRequestsStillDecode() throws {
        let old = """
        {"action":"process","date":"2026-11-17T10:00:00Z","id":"6B7A3C2E-5D0F-4C34-9C7E-0A6A3F1B2C3D","mode":"compress",
         "overrides":{"preset":"web_optimized"},"paths":["/Users/x/a.jpg"],"source":"finder","target":"WEBP"}
        """
        let r = try RequestCodec.decode(Data(old.utf8))
        #expect(r.action == .process)
        #expect(r.mode == .compress)
        #expect(r.target == "WEBP")
        #expect(r.overrides?.preset == .webOptimized)
        #expect(r.tool == nil && r.toolOptions == nil)
        #expect(r.id.uuidString == "6B7A3C2E-5D0F-4C34-9C7E-0A6A3F1B2C3D")
    }

    @Test func minimalRequestTakesDefaults() throws {
        let r = try RequestCodec.decode(Data(#"{"source":"cli","paths":["/a.pdf"]}"#.utf8))
        #expect(r.action == .process)
        #expect(r.mode == .convert)
        #expect(r.paths == ["/a.pdf"])
    }

    /// Written by a newer Forma: what this version does not know degrades instead of failing the whole request.
    @Test func newerValuesDegrade() throws {
        let newer = #"{"source":"spotlight","action":"teleport","tool":"hologram","paths":["/a.png"],"kinds":["image","smell"]}"#
        let r = try RequestCodec.decode(Data(newer.utf8))
        #expect(r.source == .cli)
        #expect(r.action == .open)
        #expect(r.tool == nil)
        #expect(r.kinds == [.image])
    }

    @Test func pipelineToolsBecomeOrdinaryRequests() {
        let r = ExternalRequest.tool(.compress, source: .url, paths: ["/a.png"], options: ["preset": .string("web-optimized")]).normalized
        #expect(r.action == .process && r.mode == .compress && r.tool == nil)
        #expect(r.overrides?.preset == .webOptimized)
        let c = ExternalRequest.tool(.convert, source: .cli, paths: ["/a.png"], options: ["to": .string("webp")]).normalized
        #expect(c.action == .process && c.mode == .convert && c.target == "webp")
        let pdf = ExternalRequest.tool(.combinePDFs, source: .cli, paths: ["/a.pdf"]).normalized
        #expect(pdf.action == .tool && pdf.tool == .combinePDFs)
    }

    @Test func toolLinks() throws {
        let url = try #require(URL(string: "forma://tool/combine-pdfs?path=/a.pdf&path=/b%20c.pdf&outputName=Rapport&dest=clipboard"))
        let r = try #require(ExternalRequest(toolLink: url))
        #expect(r.action == .tool && r.tool == .combinePDFs && r.source == .url)
        #expect(r.paths == ["/a.pdf", "/b c.pdf"])
        #expect(r.toolOptions == ["outputName": .string("Rapport")])
        #expect(r.destination == .clipboard)

        let typed = try #require(ExternalRequest(toolLink: URL(string: "forma://tool/imagesToPDF?file=/a.png&quality=70&pageSize=a4&options=%7B%22customWidthMM%22%3A100.5%7D")!))
        #expect(typed.toolOptions == ["quality": .int(70), "pageSize": .string("a4"), "customWidthMM": .double(100.5)])

        #expect(ExternalRequest(toolLink: URL(string: "forma://tool/combinePDFs")!) == nil)          // no file
        #expect(ExternalRequest(toolLink: URL(string: "forma://tool/nope?path=/a.pdf")!) == nil)     // unknown tool
        #expect(ExternalRequest(toolLink: URL(string: "forma://tool/splitPDF?path=relative.pdf")!) == nil)
    }

    @Test func toolNames() {
        #expect(ToolID.resolve("combine-pdfs") == .combinePDFs)
        #expect(ToolID.resolve("IMAGES_TO_PDF") == .imagesToPDF)
        #expect(ToolID.resolve("split pdf") == .splitPDF)
        #expect(ToolID.resolve("removeBackground") == .removeBackground)
        #expect(ToolID.resolve("") == nil)
        #expect(ToolID.resolve("pdf") == nil)
    }

    @Test func typedValues() {
        #expect(JSONValue(parsing: "70") == .int(70))
        #expect(JSONValue(parsing: "0.85") == .double(0.85))
        #expect(JSONValue(parsing: "oui") == .bool(true))
        #expect(JSONValue(parsing: "a4") == .string("a4"))
        #expect(JSONValue(parsing: "1-3, 5") == .string("1-3, 5"))
        #expect(JSONValue(parsing: "[1,2]") == .array([.int(1), .int(2)]))
    }
}

@Suite("Ordre du Finder")
struct FinderOrderTests {
    @Test func numbersCompareAsNumbers() {
        let urls = ["scan 10.png", "Scan 1.png", "scan 2.png", "a.png"].map { URL(fileURLWithPath: "/d/" + $0) }
        #expect(FinderOrder.sorted(urls).map(\.lastPathComponent) == ["a.png", "Scan 1.png", "scan 2.png", "scan 10.png"])
    }

    @Test func folderBeforeItsSubfolders() {
        let urls = ["/d/sub/a.png", "/d/z.png", "/d/b.png"].map { URL(fileURLWithPath: $0) }
        #expect(FinderOrder.sorted(urls).map(\.path) == ["/d/b.png", "/d/z.png", "/d/sub/a.png"])
    }
}

@Suite("Valeurs extérieures hors limites")
struct OutOfRangeInputTests {
    @Test func infiniteNumbersStayText() {
        #expect(JSONValue(parsing: "1.0e999") == .string("1.0e999"))
        let options: [String: JSONValue] = ["q": .double(.infinity)]
        #expect(options.jsonData == nil)   // no exception
    }

    @Test func captionTimesAreBounded() {
        #expect(CaptionReader.seconds("00:00:inf") == nil)
        #expect(CaptionReader.seconds("00:00:1e400") == nil)
        #expect(CaptionWriter.timestamp(.infinity, vtt: false) == "00:00:00,000")
        #expect(CaptionWriter.timestamp(.nan, vtt: true) == "00:00:00.000")
        #expect(CaptionWriter.timestamp(61.5, vtt: false) == "00:01:01,500")
    }

    @Test func marginsLargerThanTheImageCropNothing() {
        #expect(CropGeometry.margins(CGSize(width: 100, height: 100), CropEdges(top: 0, bottom: 0, left: 80, right: 80)) == nil)
        #expect(CropGeometry.margins(CGSize(width: 100, height: 100), CropEdges(top: 10, bottom: 10, left: 10, right: 10))
                == CGRect(x: 10, y: 10, width: 80, height: 80))
    }
}

@Suite("Liens forma:// · options")
struct UntrustedToolOptionsTests {
    @Test func pathsAndPlacesAreDropped() {
        let given: [String: JSONValue] = [
            "destinationPath": .string("~/Library/LaunchAgents"), "mockupPath": .string("/etc/x.png"),
            "password": .string("x"), "overwrite": .bool(true), "outputName": .string("../../x"),
            "pageRange": .string("1-3"), "quality": .int(80), "ratio": .string("9:16"),
            "styles": .object(["a": .string("/tmp/y")]),
        ]
        let kept = ToolRequestTrust.untrustedOptions(given)
        #expect(Set(kept.keys) == ["pageRange", "quality", "ratio"])
    }
}
