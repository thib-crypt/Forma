import Foundation

struct CombineVideosOptions: Codable, Equatable, Sendable {
    /// Blank = `<first> (combiné).<ext>`.
    var outputName = ""
    var format: VideoOutputFormat = .keep
}
