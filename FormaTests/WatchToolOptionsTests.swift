import Foundation
import Testing

@Suite("Dossiers surveillés · outils et options")
struct WatchToolOptionsTests {
    @Test("Les outils de fichiers se surveillent, pas les pages d'un PDF ni les liens")
    func watchable() {
        let expected: Set<ToolID> = [.crop, .removeBackground, .vectorize, .appIcons, .transcribe, .combineVideos, .mergeAudio,
                                     .splitChapters, .slideshow, .combinePDFs, .splitPDF, .imagesToPDF]
        #expect(Set(ToolID.allCases.filter(\.isWatchable)) == expected)
        #expect(!ToolID.organizePages.isWatchable)
        #expect(!ToolID.videoDownload.isWatchable)
        #expect(!ToolID.convert.isWatchable)
    }

    @Test("Proportions de Rogner : passe l'outil en « Proportions », « Celles de l'outil » rend tout")
    func cropRatio() {
        let o = WatchToolOptions.settingCropRatio("4:5", in: nil)
        #expect(o?["ratio"] == .string("4:5"))
        #expect(o?["mode"] == .string("aspectRatio"))
        #expect(WatchToolOptions.anchorApplies(o))
        let anchored = WatchToolOptions.setting("anchor", "top", in: o)
        #expect(anchored?["anchor"] == .string("top"))
        #expect(WatchToolOptions.settingCropRatio("", in: anchored) == nil)
        #expect(WatchToolOptions.settingCropRatio("pas un ratio", in: ["quality": .int(80)]) == ["quality": .int(80)])
        #expect(!WatchToolOptions.anchorApplies(nil))
        #expect(WatchToolOptions.cropRatios.allSatisfy { AspectRatio($0) != nil })
    }

    @Test("Une option à « celle de l'outil » est retirée ; rien de propre : nil")
    func settingText() {
        let o = WatchToolOptions.setting("format", "srt", in: nil)
        #expect(o == ["format": .string("srt")])
        #expect(WatchToolOptions.setting("format", "", in: o) == nil)
        #expect(WatchToolOptions.setting("style", nil, in: ["format": .string("vtt")]) == ["format": .string("vtt")])
    }

    @Test("Les clés montrées existent dans les options des outils")
    func keysExist() throws {
        func keys<T: Encodable>(_ v: T) throws -> Set<String> {
            let data = try JSONEncoder().encode(v)
            return Set((try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).keys)
        }
        #expect(Set(WatchToolOptions.keys(for: .crop)).isSubset(of: try keys(CropOptions())))
        #expect(Set(WatchToolOptions.keys(for: .vectorize)).isSubset(of: try keys(VectorizeOptions())))
        #expect(WatchToolOptions.keys(for: .transcribe) == ["format"])
        #expect(WatchToolOptions.keys(for: .convert).isEmpty)
    }
}
