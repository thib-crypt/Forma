import Foundation
import Testing

@Suite("Vidéo · style des sous-titres incrustés")
struct SubtitleStyleTests {
    @Test func subtitleStyleForFFmpeg() {
        #expect(SubtitleStyle().forceStyle == "FontSize=24,PrimaryColour=&H00FFFFFF,Alignment=2")
        let s = SubtitleStyle(fontSize: 300, colorHex: "#FF8000", position: .top)
        #expect(s.forceStyle == "FontSize=72,PrimaryColour=&H000080FF,Alignment=6")
        #expect(SubtitleStyle.rgb("#abc")! == (170, 187, 204))
        #expect(SubtitleStyle.rgb("vert") == nil)
        #expect(SubtitleStyle.hex(r: 255, g: 128, b: 0) == "#FF8000")
        #expect(SubtitlePosition.center.ssaAlignment == 10)
    }
}
