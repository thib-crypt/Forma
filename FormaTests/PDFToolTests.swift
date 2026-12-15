import Foundation
import Testing

@Suite("Outils PDF · plages de pages")
struct PageRangeTests {
    @Test func blankMeansOnePerPage() throws {
        #expect(try PageRanges.parse("", pageCount: 3) == [PageRange(1, 1), PageRange(2, 2), PageRange(3, 3)])
        #expect(try PageRanges.parse("  , ; ", pageCount: 2).count == 2)
    }

    @Test func rangesSinglesAndOpenEnds() throws {
        let r = try PageRanges.parse("1-3, 5, 8-", pageCount: 10)
        #expect(r == [PageRange(1, 3), PageRange(5, 5), PageRange(8, 10)])
        #expect(r.map(\.label) == ["1-3", "5", "8-10"])
        #expect(r[0].indices == [0, 1, 2])
        #expect(try PageRanges.parse("-2", pageCount: 10) == [PageRange(1, 2)])
    }

    @Test func toleratesSpacesDashesAndSemicolons() throws {
        #expect(try PageRanges.parse(" 2 – 4 ; 6 —7 ", pageCount: 9) == [PageRange(2, 4), PageRange(6, 7)])
    }

    @Test func endPastTheLastPageIsCut() throws {
        #expect(try PageRanges.parse("4-99", pageCount: 6) == [PageRange(4, 6)])
    }

    @Test func invalidTokensAreNamed() {
        for bad in ["a", "3-1", "0", "1-2-3", "-", "1,,x"] {
            #expect(throws: PageRangeError.self) { try PageRanges.parse(bad, pageCount: 10) }
        }
        #expect(throws: PageRangeError.invalid("3-1")) { try PageRanges.parse("1, 3-1", pageCount: 10) }
        #expect(throws: PageRangeError.pageMissing(12, pageCount: 10)) { try PageRanges.parse("12-", pageCount: 10) }
        #expect(throws: PageRangeError.emptyDocument) { try PageRanges.parse("", pageCount: 0) }
    }

    @Test func syntaxCheckWithoutADocument() {
        #expect(PageRanges.isValidSyntax(""))
        #expect(PageRanges.isValidSyntax("1-3, 5, 8-"))
        #expect(!PageRanges.isValidSyntax("1-a"))
    }

    @Test func errorMessagesAreFrench() {
        #expect(PageRangeError.pageMissing(12, pageCount: 10).localizedDescription.contains("n'existe pas"))
        #expect(PageRangeError.invalid("x").localizedDescription.contains("« x »"))
    }
}

@Suite("Outils PDF · noms des sorties")
struct ToolNamingTests {
    let report = URL(fileURLWithPath: "/tmp/forma-tests/Rapport annuel.pdf")

    @Test func translatedDefaultNames() {
        #expect(ToolNaming.combinedPDF(first: report) == "Rapport annuel (combiné)")
        #expect(ToolNaming.splitPDF(report, range: PageRange(1, 3)) == "Rapport annuel-1-3")
        #expect(ToolNaming.splitPDF(report, range: PageRange(5, 5)) == "Rapport annuel-5")
        #expect(ToolNaming.organizedPDF(report) == "Rapport annuel (modifié)")
        #expect(ToolNaming.imagesPDF(first: URL(fileURLWithPath: "/tmp/IMG_0001.HEIC")) == "IMG_0001")
    }

    @Test func customNames() {
        #expect(ToolNaming.custom("   ", ext: "pdf") == nil)
        #expect(ToolNaming.custom("Livre.PDF", ext: "pdf") == "Livre")
        #expect(ToolNaming.custom(" a/b:c ", ext: "pdf") == "a-b-c")
        #expect(ToolNaming.custom("..cachée", ext: "pdf") == "cachée")
    }

    @Test func collisionsGetANumber() {
        let onDisk: Set = ["a.pdf", "a 2.pdf"]
        #expect(ToolNaming.unique("a", ext: "pdf") { onDisk.contains($0) } == "a 3.pdf")
        #expect(ToolNaming.unique("b", ext: "pdf") { onDisk.contains($0) } == "b.pdf")
        // Names handed out earlier in the same run count as taken, case-insensitively.
        #expect(ToolNaming.unique("B", ext: "pdf", reserved: ["b.pdf"]) { _ in false } == "B 2.pdf")
    }
}

@Suite("Historique · décodage tolérant")
struct HistoryCodecTests {
    @Test func oldRowsHoldAPipelineMode() {
        #expect(HistoryCodec.tool(from: "convert") == .convert)
        #expect(HistoryCodec.tool(from: "compress") == .compress)
        #expect(HistoryCodec.tool(from: "upscale") == .upscale)
        #expect(HistoryCodec.tool(from: "COMPRESS") == .compress)
    }

    @Test func toolIDsRoundTrip() {
        for tool in ToolID.allCases { #expect(HistoryCodec.tool(from: tool.rawValue) == tool) }
    }

    @Test func unknownOrMissingValuesStillLoad() {
        #expect(HistoryCodec.tool(from: "teleport") == .convert)
        #expect(HistoryCodec.tool(from: "") == .convert)
        #expect(HistoryCodec.tool(from: nil) == .convert)
    }

    @Test func inputsColumn() {
        #expect(HistoryCodec.encodeInputs([]) == nil)
        #expect(HistoryCodec.encodeInputs(["/a.pdf"]) == nil)
        let text = HistoryCodec.encodeInputs(["/a.pdf", "/b é.pdf"])
        #expect(text != nil)
        #expect(HistoryCodec.decodeInputs(text) == ["/a.pdf", "/b é.pdf"])
        #expect(HistoryCodec.decodeInputs(nil) == [])
        #expect(HistoryCodec.decodeInputs("") == [])
        #expect(HistoryCodec.decodeInputs("{not json") == [])
        #expect(HistoryCodec.decodeInputs(#"["/a.pdf", ""]"#) == ["/a.pdf"])
    }
}
