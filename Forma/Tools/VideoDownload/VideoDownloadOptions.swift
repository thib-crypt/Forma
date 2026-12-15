import Foundation

/// Options of « Télécharger une vidéo », kept in `Preferences.tools.videoDownload` (the bottom bar's choices).
/// The transcript's format is the one of « Transcrire » (shared, as in the reference app).
struct VideoDownloadOptions: Codable, Equatable, Sendable {
    /// Quality given to new links (each link can then have its own).
    var quality: DownloadQuality = .best
    /// Blank = the Downloads folder.
    var destinationPath = ""
    /// Saves a transcript next to each video: the site's subtitles, otherwise a transcription on this Mac.
    var includeTranscript = false

    var destination: URL {
        destinationPath.isEmpty
            ? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            : URL(fileURLWithPath: (destinationPath as NSString).expandingTildeInPath, isDirectory: true)
    }
}
