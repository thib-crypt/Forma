import Foundation

struct MergeAudioOptions: Codable, Equatable, Sendable {
    /// Blank = `<first> (fusionné).<ext>`.
    var outputName = ""
    var format: AudioOutputFormat = .keep
    /// One chapter per file, titled from its tags or its name: with M4B, an audiobook.
    var addChapters = false
}
