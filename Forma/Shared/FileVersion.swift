import Foundation

/// A file as it is on disk now: its path, modification date and size. A cache keyed on it sees a file that changed
/// as a new one. Read from the file system each time (never from the URL's cached resource values, which go stale
/// once a file is replaced).
struct FileVersion: Hashable, Sendable {
    let path: String
    let modified: Date?
    let size: Int64

    /// Nil when the file cannot be read (gone, no access).
    init?(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        self.path = path
        modified = attrs[.modificationDate] as? Date
        size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
    }

    /// A text key, for an `NSCache`.
    var key: String { "\(path)|\(modified?.timeIntervalSinceReferenceDate ?? 0)|\(size)" }
}
