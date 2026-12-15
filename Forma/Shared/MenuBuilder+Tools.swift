import Foundation

extension MenuBuilder {
    /// Sidebar tools that take the whole selection (Images en PDF, Combiner des PDF, Diviser un PDF…), one entry each,
    /// sent as a `RequestAction.tool` request: the app runs them in the background with the tool's saved options.
    /// A new tool with a runner appears here by itself.
    static func toolNodes(_ kind: MediaKind, _ sel: SelectionSummary) -> [MenuNode] {
        guard sel.folders == 0, sel.unsupported == 0 else { return [] }
        return ToolID.allCases.filter { t in
            t.engine == .runner && (t.shape == .perFile || t.shape == .assemble) && t.accepts.contains(kind)
                && sel.exts.allSatisfy { t.takes(URL(fileURLWithPath: "x." + $0)) }
                && sel.fileCount >= t.minimumMenuInputs
        }.map { .item(title: $0.label, symbol: $0.symbol, entry: MenuEntry(action: .tool, tool: $0)) }
    }
}

extension ToolID {
    /// Files a selection needs for the tool to make sense in the Finder menu (combining one PDF does nothing).
    var minimumMenuInputs: Int {
        switch self {
        case .combinePDFs, .combineVideos, .mergeAudio, .slideshow: 2
        default: 1
        }
    }
}
