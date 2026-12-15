import Foundation

/// Where burned-in subtitles sit in the picture.
enum SubtitlePosition: String, Codable, CaseIterable, Identifiable, Sendable {
    case top, center, bottom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .top: "En haut"
        case .center: "Au centre"
        case .bottom: "En bas"
        }
    }

    /// Alignment for ffmpeg's `force_style`, which libass reads in the old SSA numbering (checked by burning a frame):
    /// 2 bottom centre, 6 top centre, 10 middle centre. The keypad numbers of ASS (8, 5) would land top-left or
    /// middle-left.
    var ssaAlignment: Int {
        switch self {
        case .top: 6
        case .center: 10
        case .bottom: 2
        }
    }
}

/// The look of subtitles burned into a video (Réglages › Vidéo): size, colour, position.
/// The size is in the units of subtitles converted from SRT/VTT, where the picture is 288 units high.
struct SubtitleStyle: Codable, Equatable, Sendable {
    var fontSize = 24
    var colorHex = "#FFFFFF"
    var position: SubtitlePosition = .bottom

    static let sizeRange = 12...72
    /// Height of the picture in the units of `fontSize`.
    static let referenceHeight = 288.0

    /// Red, green, blue (0…255) of `colorHex`; white when it does not read.
    var rgb: (r: Int, g: Int, b: Int) { Self.rgb(colorHex) ?? (255, 255, 255) }

    static func rgb(_ hex: String) -> (r: Int, g: Int, b: Int)? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = Int(s, radix: 16) else { return nil }
        return ((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF)
    }

    static func hex(r: Int, g: Int, b: Int) -> String {
        String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }

    /// For ffmpeg's `subtitles` filter: `force_style='…'`. ASS colours are &HAABBGGRR (alpha 00 = opaque).
    var forceStyle: String {
        let c = rgb
        let size = min(Self.sizeRange.upperBound, max(Self.sizeRange.lowerBound, fontSize))
        return String(format: "FontSize=%d,PrimaryColour=&H00%02X%02X%02X,Alignment=%d", size, c.b, c.g, c.r, position.ssaAlignment)
    }
}
