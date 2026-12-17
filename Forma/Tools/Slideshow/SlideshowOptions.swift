import Foundation

/// Options of « Diaporama ». Defaults are the reference app's (3 s per image, 16:9, 1080p, fit, black, sound kept,
/// H.264, no device).
struct SlideshowOptions: Codable, Equatable, Sendable {
    /// Blank = `<first> (diaporama).mp4`.
    var outputName = ""
    var secondsPerImage = 3.0
    var aspect: SlideshowAspect = .r16x9
    var customAspectWidth = 16
    var customAspectHeight = 9
    var resolution: SlideshowResolution = .p1080
    var fit: SlideshowFit = .fit
    /// Inset on every edge, 0–40 % of the frame.
    var marginPercent = 0.0
    /// 0–50 % of each picture's short side (50 makes a pill).
    var cornerRadiusPercent = 0.0
    var backgroundHex = "#000000"
    var keepSound = true
    var codec: SlideshowCodec = .h264
    /// 4b: each picture on the screen of a drawn phone (finish and camera as chosen).
    var device: SlideshowDevice = .none
    var deviceFinish: SlideshowDeviceFinish = .black
    var phoneStyle: SlideshowPhoneStyle = .island
    /// 4b: the mockup picture used when `device` is `.mockup` (its screen is found in it, or set by hand below).
    var mockupPath = ""
    /// The mockup's screen set by hand, in its pixels; nil = found automatically. Cleared when another mockup is chosen.
    var mockupScreen: MockupScreen?
    /// Part of each video to show, by path. Set by the window's trim sheet or the CLI's --trim; never saved.
    /// A key made by `trimKey(position:path:)` sets one place of the list only (the CLI takes a video twice).
    var trims: [String: MediaTrim] = [:]

    /// `3:/chemin/clip.mov`: the trim of the video at this place in the inputs (0 for the first input).
    static func trimKey(position: Int, path: String) -> String { "\(position):\(path)" }

    static let secondsRange = 0.1...600.0

    var clampedSeconds: Double { min(max(secondsPerImage, Self.secondsRange.lowerBound), Self.secondsRange.upperBound) }

    /// What the bottom bar's options button says: "1080p · 16:9 · 3 s".
    var summary: String {
        let shape = aspect == .custom ? "\(customAspectWidth):\(customAspectHeight)" : aspect == .auto ? "auto" : aspect.label
        let res = resolution == .matchLargest ? "taille d'origine" : resolution.label.replacingOccurrences(of: " (4K)", with: "")
        let secs = clampedSeconds == clampedSeconds.rounded() ? "\(Int(clampedSeconds)) s" : MediaFormatting.shortSeconds(clampedSeconds)
        let frame = device == .phone ? " · téléphone" : device == .mockup ? " · maquette" : ""
        return "\(res) · \(shape) · \(secs)" + frame
    }
}
