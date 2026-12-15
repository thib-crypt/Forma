import Foundation
import Testing

// Lot 9: the tools in the Finder menu, the Share panel and the menu bar tiles (`forma finder menu <fichiers>` prints the
// same nodes).

private func urls(_ names: [String]) -> [URL] { names.map { URL(fileURLWithPath: "/tmp/forma-tests/" + $0) } }

private func nodes(_ names: String..., config: MenuConfig = MenuConfig()) -> [MenuNode] {
    MenuBuilder.build(MenuBuilder.summarize(urls(names)), config: config, place: .items)
}

/// "Forma › Combiner des PDF" → entry, for every actionable entry.
private func entries(_ nodes: [MenuNode]) -> [String: MenuEntry] {
    Dictionary(nodes.flatMap(\.entries).map { ($0.path.joined(separator: " › "), $0.entry) }, uniquingKeysWith: { a, _ in a })
}

/// The tool entries only (what the « Outils » section adds).
private func toolTitles(_ nodes: [MenuNode]) -> Set<String> {
    Set(entries(nodes).filter { $0.value.tool != nil }.keys)
}

/// The PDF tools of lot 2: exact lists for them; the tools of later lots (Rogner takes PDF too…) add their own entries.
private let pdfTools: Set<ToolID> = [.combinePDFs, .splitPDF, .organizePages, .imagesToPDF]

private func pdfToolTitles(_ nodes: [MenuNode]) -> Set<String> {
    Set(entries(nodes).filter { $0.value.tool.map(pdfTools.contains) ?? false }.keys)
}

/// Every tool entry of a selection takes all of its kinds.
private func toolsTake(_ names: String...) -> Bool {
    let sel = MenuBuilder.summarize(urls(names))
    return MenuBuilder.tools(for: sel).allSatisfy { t in sel.kinds.allSatisfy(t.accepts.contains) && sel.exts.allSatisfy { t.takes(URL(fileURLWithPath: "x." + $0)) } }
}

private func dropConfig() -> MenuConfig {
    var c = MenuConfig()
    c.drop = DropMenuConfig(finder: true, share: true, expiry: .never, host: "drop.example.com")
    return c
}

@Suite("Lot 9 · outils dans le menu du Finder")
struct ToolMenuTests {

    @Test func onePDF() {
        let e = entries(nodes("rapport.pdf"))
        #expect(pdfToolTitles(nodes("rapport.pdf")) == ["Forma › Diviser un PDF", "Forma › Organiser les pages…"])
        #expect(toolsTake("rapport.pdf"))
        #expect(e["Forma › Diviser un PDF"]?.action == .tool)
        #expect(e["Forma › Diviser un PDF"]?.tool == .splitPDF)
        // Organiser needs its window: the entry opens its page with the PDF.
        #expect(e["Forma › Organiser les pages…"]?.action == .open)
        #expect(e["Forma › Organiser les pages…"]?.tool == .organizePages)
        // The other entries of a PDF are still there.
        #expect(e["Forma › Convertir en PNG"]?.action == .process)
    }

    @Test func twoPDFs() {
        #expect(pdfToolTitles(nodes("a.pdf", "b.pdf")) == ["Forma › Combiner des PDF", "Forma › Diviser un PDF"])
        #expect(toolsTake("a.pdf", "b.pdf"))
        #expect(entries(nodes("a.pdf", "b.pdf"))["Forma › Combiner des PDF"]?.tool == .combinePDFs)
        // PostScript has the PDF's kind but no PDF tool takes it.
        #expect(pdfToolTitles(nodes("a.pdf", "logo.eps")).isEmpty)
        #expect(toolsTake("a.pdf", "logo.eps"))
    }

    @Test func images() {
        #expect(pdfToolTitles(nodes("scan 1.jpg")) == ["Forma › Images en PDF"])
        #expect(pdfToolTitles(nodes("scan 1.jpg", "scan 2.png", "scan 10.heic")) == ["Forma › Images en PDF"])
        #expect(toolsTake("scan 1.jpg", "scan 2.png", "scan 10.heic"))
        #expect(entries(nodes("a.jpg"))["Forma › Images en PDF"]?.action == .tool)
    }

    @Test func mixedSelection() {
        // No PDF tool takes images and PDF together, and no tool takes images, videos and audio.
        #expect(pdfToolTitles(nodes("a.jpg", "b.pdf")).isEmpty)
        #expect(toolsTake("a.jpg", "b.pdf"))
        #expect(toolTitles(nodes("a.jpg", "b.mov", "c.mp3")).isEmpty)
        // …but it still has its conversions.
        #expect(entries(nodes("a.jpg", "b.pdf"))["Forma › Convertir chaque type avec ses réglages par défaut"] != nil)
        // Whatever the tools of the build, a mixed selection only gets tools that take every kind in it.
        let sel = MenuBuilder.summarize(urls(["a.jpg", "b.pdf"]))
        for t in MenuBuilder.tools(for: sel) { #expect(sel.kinds.allSatisfy(t.accepts.contains)) }
    }

    @Test func otherSelectionsHaveNoTools() {
        #expect(pdfToolTitles(nodes("clip.mov")).isEmpty)
        #expect(toolsTake("clip.mov"))                           // Transcrire… once built
        #expect(toolTitles(nodes("a.pdf", "notes.zip")).isEmpty) // something unsupported
        let folder = URL(fileURLWithPath: "/tmp/forma-tests/Scans", isDirectory: true)
        #expect(MenuBuilder.tools(for: MenuBuilder.summarize([folder])).isEmpty)
    }

    @Test func toolEntriesCarryTheirRequest() {
        let paths = ["/tmp/forma-tests/b.pdf", "/tmp/forma-tests/a.pdf"]
        let combine = MenuEntry(action: .tool, tool: .combinePDFs)
        let r = MenuBuilder.request(for: combine, paths: paths, source: .finder)
        #expect(r.action == .tool && r.tool == .combinePDFs && r.paths == paths && r.drop == nil)
        let organize = MenuBuilder.request(for: MenuEntry(action: .open, tool: .organizePages), paths: [paths[0]], source: .finder)
        #expect(organize.action == .open && organize.tool == .organizePages)
        // A menu variant's options travel with the request.
        let variant = MenuEntry(action: .tool, tool: .crop, toolOptions: ["ratio": .string("9:16")])
        #expect(MenuBuilder.request(for: variant, paths: paths, source: .finder).toolOptions == ["ratio": .string("9:16")])
    }

    @Test func dropAfterATool() {
        #expect(!toolTitles(nodes("a.pdf", "b.pdf")).contains { $0.contains("Drop") })
        let e = entries(nodes("a.pdf", "b.pdf", config: dropConfig()))
        let entry = e["Forma › Envoyer sur Drop après… › Combiner des PDF"]
        #expect(entry?.action == .tool)
        #expect(entry?.drop == DropOptions())
        let r = MenuBuilder.request(for: entry!, paths: ["/tmp/a.pdf", "/tmp/b.pdf"], source: .finder)
        #expect(r.action == .tool && r.tool == .combinePDFs && r.drop == DropOptions())
        // Only tools that run in the background can be followed by Drop.
        #expect(entries(nodes("a.pdf", config: dropConfig()))["Forma › Envoyer sur Drop après… › Organiser les pages"] == nil)
        // Hidden when Drop is off for the Finder.
        var off = dropConfig(); off.drop?.finder = false
        #expect(!entries(nodes("a.pdf", "b.pdf", config: off)).keys.contains { $0.contains("Drop après") })
    }

    @Test func whichToolsRunWithoutTheirWindow() {
        #expect(ToolID.imagesToPDF.runsInBackground)
        #expect(ToolID.combinePDFs.runsInBackground)
        #expect(ToolID.splitPDF.runsInBackground)
        #expect(ToolID.compress.runsInBackground)
        #expect(!ToolID.organizePages.runsInBackground)
        #expect(ToolID.organizePages.opensWithFiles)
        #expect(!ToolID.videoDownload.runsInBackground)
        // A tool that is not built yet never runs anywhere.
        for t in ToolID.allCases where t.engine == nil { #expect(!t.runsInBackground && !t.opensWithFiles) }
        // The rule comes from the shape, so the tools of the next lots fit in without code.
        for t in ToolID.allCases where t.engine != nil {
            #expect(t.runsInBackground == (t.shape == .perFile || t.shape == .assemble))
        }
        #expect(ToolID.combinePDFs.minimumMenuInputs == 2)
        #expect(ToolID.imagesToPDF.minimumMenuInputs == 1)
        #expect(ToolID.organizePages.maximumMenuInputs == 1)
    }

    @Test func cropVariantsAreAspectRatios() {
        let v = ToolID.crop.menuVariants
        #expect(v.map { $0.options["ratio"] } == [.string("1:1"), .string("9:16"), .string("16:9")])
        #expect(v.allSatisfy { $0.options["mode"] == .string("aspectRatio") && $0.options["anchor"] == .string("smart") })
        #expect(ToolID.combinePDFs.menuVariants.isEmpty)
    }
}

@Suite("Lot 9 · menu Partager")
struct ShareRequestTests {
    @Test func backgroundToolBecomesAToolRequest() {
        let r = ExternalRequest.share(.tool(.combinePDFs, options: nil), destination: .clipboard, drop: DropOptions(expiry: .week))
        #expect(r.source == .share && r.action == .tool && r.tool == .combinePDFs)
        #expect(r.destination == .clipboard)
        #expect(r.drop == DropOptions(expiry: .week))
        #expect(r.toolOptions == nil)
    }

    @Test func variantOptionsAreSent() {
        let r = ExternalRequest.share(.tool(.imagesToPDF, options: ["pageSize": .string("a4")]), destination: .alongside, drop: nil)
        #expect(r.toolOptions == ["pageSize": .string("a4")])
        #expect(r.drop == nil)
    }

    @Test func windowToolOpensItsPage() {
        let r = ExternalRequest.share(.tool(.organizePages, options: nil), destination: .clipboard, drop: DropOptions())
        #expect(r.action == .open && r.tool == .organizePages)
        #expect(r.drop == nil && r.destination == nil)
    }

    @Test func otherChoicesKeepTheirBehaviour() {
        let convert = ExternalRequest.share(.process(.convert, target: "WEBP", preset: .balanced), destination: .alongside, drop: nil)
        #expect(convert.action == .process && convert.mode == .convert && convert.target == "WEBP" && convert.overrides == nil)
        let compress = ExternalRequest.share(.process(.compress, target: "WEBP", preset: .webOptimized), destination: .alongside, drop: nil)
        #expect(compress.target == nil && compress.overrides?.preset == .webOptimized)
        let id = UUID()
        let recipe = ExternalRequest.share(.recipe(id), destination: .folder("/tmp/x"), drop: DropOptions())
        #expect(recipe.action == .recipe && recipe.recipe == id && recipe.drop == DropOptions() && recipe.destination == .folder("/tmp/x"))
        let upload = ExternalRequest.share(.upload, destination: .alongside, drop: nil)
        #expect(upload.action == .upload && upload.drop == DropOptions())
    }

    @Test func toolRequestRoundTripsThroughTheInbox() throws {
        var r = ExternalRequest.share(.tool(.imagesToPDF, options: ["quality": .int(60)]), destination: .alongside, drop: DropOptions(expiry: .day))
        r.paths = ["/tmp/a.jpg", "/tmp/b.jpg"]
        r.stagedDirectory = "/tmp/Inbox/x/files"
        let back = try RequestCodec.decode(RequestCodec.encode(r))
        #expect(back.action == .tool && back.tool == .imagesToPDF)
        #expect(back.toolOptions == ["quality": .int(60)])
        #expect(back.drop == DropOptions(expiry: .day))
        #expect(back.stagedDirectory == r.stagedDirectory)
    }

    @Test func shareToolsAreTheFinderTools() {
        // The panel builds a SelectionSummary from the shared items and asks MenuBuilder, like the Finder.
        var sel = SelectionSummary()
        sel.counts = [.document: 2]
        sel.exts = ["pdf"]
        #expect(MenuBuilder.tools(for: sel).filter(pdfTools.contains) == [.combinePDFs, .splitPDF])
        sel.counts = [.document: 1]
        #expect(MenuBuilder.tools(for: sel).filter(pdfTools.contains) == [.splitPDF, .organizePages])
        sel.unsupported = 1
        #expect(MenuBuilder.tools(for: sel).isEmpty)
    }
}
