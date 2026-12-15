import Foundation

struct SplitChaptersOptions: Codable, Equatable, Sendable {
    /// `.keep` copies the chapters without re-encoding; another format converts them.
    var format: AudioOutputFormat = .keep
}
