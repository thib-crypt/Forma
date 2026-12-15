import Foundation
import Testing

@Suite("Outils · barre latérale")
struct ToolIDTests {
    @Test func seventeenToolsInFiveSections() {
        #expect(ToolID.allCases.count == 17)
        #expect(ToolSection.allCases.map { $0.tools.count } == [4, 4, 3, 2, 4])
        #expect(ToolSection.general.title == nil)
        #expect(ToolSection.allCases.compactMap(\.title) == ["Image", "Vidéo", "Audio", "PDF"])
    }

    @Test func sidebarOrder() {
        #expect(ToolSection.general.tools == [.convert, .compress, .crop, .transcribe])
        #expect(ToolSection.image.tools == [.removeBackground, .upscale, .vectorize, .appIcons])
        #expect(ToolSection.pdf.tools == [.combinePDFs, .splitPDF, .organizePages, .imagesToPDF])
        // Sections are contiguous: allCases walks them in order.
        #expect(ToolID.allCases == ToolSection.allCases.flatMap(\.tools))
    }

    @Test func availableToolsComeFromTheRegistry() {
        #expect(ToolID.available == [.convert, .compress, .crop, .transcribe, .removeBackground, .upscale, .vectorize, .appIcons,
                                     .combineVideos, .slideshow, .videoDownload, .mergeAudio, .splitChapters,
                                     .combinePDFs, .splitPDF, .organizePages, .imagesToPDF])
        #expect(ToolID.available.map(\.shortcutDigit) == [1, 2, 3, 4, 5, 6, 7, 8, 9] + Array(repeating: nil, count: 8))
        // Availability is exactly "has an engine": the pipeline for the three modes, a runner for the PDF tools.
        for tool in ToolID.allCases { #expect(tool.isAvailable == (tool.engine != nil)) }
        for mode in ProcessMode.allCases { #expect(ToolID(mode).engine == .pipeline(mode)) }
        #expect(ToolSection.pdf.tools.allSatisfy { $0.engine == .runner })
        #expect([ToolID.combineVideos, .slideshow, .mergeAudio, .splitChapters].allSatisfy { $0.engine == .runner })
        #expect([ToolID.crop, .removeBackground, .vectorize, .appIcons].allSatisfy { $0.engine == .runner })
        #expect(ToolID.transcribe.engine == .runner)
        #expect(ToolID.videoDownload.engine == .runner)
    }

    @Test func bridgeToProcessMode() {
        for mode in ProcessMode.allCases { #expect(ToolID(mode).processMode == mode) }
        #expect(ToolID.upscale.section == .image)
        #expect(ToolID.vectorize.processMode == nil)
    }

    @Test func paletteSearchIgnoresCaseAndAccents() {
        #expect(ToolID.upscale.matches("agr"))
        #expect(ToolID.transcribe.matches("SOUS-TITRES"))
        #expect(ToolID.removeBackground.matches("detourer"))
        #expect(ToolID.compress.matches(""))
        #expect(!ToolID.convert.matches("chapitres"))
    }

    @Test func unknownToolDecodesAsConvert() throws {
        let decoded = try JSONDecoder().decode([ToolID].self, from: Data(#"["upscale","futureTool"]"#.utf8))
        #expect(decoded == [.upscale, .convert])
    }

    @Test func toolsTakeTheirKinds() {
        let photo = URL(fileURLWithPath: "/tmp/forma-tests/photo.jpg")
        let pdf = URL(fileURLWithPath: "/tmp/forma-tests/doc.pdf")
        let song = URL(fileURLWithPath: "/tmp/forma-tests/song.mp3")
        #expect(ToolID.upscale.takes(photo))
        #expect(!ToolID.upscale.takes(pdf))
        #expect(!ToolID.upscale.takes(song))
        #expect(ToolID.convert.takes(song))
        #expect(ToolID.combinePDFs.takes(pdf))
        // The PDF tools take PDF files only, not the PostScript sources of the same kind.
        let eps = URL(fileURLWithPath: "/tmp/forma-tests/logo.eps")
        #expect(ToolID.convert.takes(eps))
        #expect(!ToolID.splitPDF.takes(eps))
        #expect(!ToolID.organizePages.takes(photo))
        #expect(ToolID.imagesToPDF.takes(photo))
        #expect(!ToolID.imagesToPDF.takes(pdf))
        let clip = URL(fileURLWithPath: "/tmp/forma-tests/clip.mov")
        let book = URL(fileURLWithPath: "/tmp/forma-tests/livre.m4b")
        #expect(ToolID.combineVideos.takes(clip) && !ToolID.combineVideos.takes(song))
        #expect(ToolID.slideshow.takes(clip) && ToolID.slideshow.takes(photo) && !ToolID.slideshow.takes(song))
        #expect(ToolID.mergeAudio.takes(song) && ToolID.splitChapters.takes(book) && !ToolID.splitChapters.takes(clip))
    }
}
