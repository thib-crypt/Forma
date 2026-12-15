import Foundation

// Which tools a watched folder can run, and the few options of each that its editor shows (Foundation only, tested).

extension ToolID {
    /// Tools a watched folder can run: those with a runner that work on files (not the pages of one PDF, not links).
    var isWatchable: Bool { engine == .runner && shape != .pages && shape != .links }
}
