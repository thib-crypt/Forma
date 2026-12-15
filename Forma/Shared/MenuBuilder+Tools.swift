import Foundation

extension MenuBuilder {
    /// The sidebar tools that suit a selection, in sidebar order: tools with a runner that take every selected file, with
    /// as many files as they need. Shared by the Finder menu and the Share panel. A new tool with a runner appears here
    /// by itself.
    static func tools(for sel: SelectionSummary) -> [ToolID] {
        guard sel.folders == 0, sel.unsupported == 0, sel.fileCount > 0 else { return [] }
        return ToolID.allCases.filter { t in
            t.engine == .runner && (t.runsInBackground || t.opensWithFiles)
                && sel.kinds.allSatisfy(t.accepts.contains)
                && sel.exts.allSatisfy { t.takes(URL(fileURLWithPath: "x." + $0)) }
                && sel.fileCount >= t.minimumMenuInputs
                && sel.fileCount <= (t.maximumMenuInputs ?? .max)
        }
    }

    /// The tools section of the Finder menu: one entry per tool (Images en PDF, Combiner des PDF, Diviser un PDF…), sent
    /// as a `RequestAction.tool` request that the app runs in the background with the tool's saved options. A tool that
    /// needs its window (Organiser les pages) opens it with the files (« … »). With Drop configured, « Envoyer sur Drop
    /// après… » runs a tool then sends its results.
    static func toolNodes(_ sel: SelectionSummary, config: MenuConfig) -> [MenuNode] {
        let tools = tools(for: sel)
        var nodes = tools.map(toolNode)
        let background = tools.filter(\.runsInBackground)
        if let d = config.drop, d.finder, !background.isEmpty {
            nodes.append(.submenu(title: "Envoyer sur Drop après…", symbol: "arrow.up.circle", children: background.map { t in
                .item(title: t.label, symbol: t.symbol, entry: MenuEntry(action: .tool, drop: DropOptions(), tool: t))
            }))
        }
        return nodes
    }

    static func toolNode(_ t: ToolID) -> MenuNode {
        guard t.runsInBackground else {
            return .item(title: t.label + "…", symbol: t.symbol, entry: MenuEntry(action: .open, tool: t))
        }
        let variants = t.menuVariants
        guard !variants.isEmpty else { return .item(title: t.label, symbol: t.symbol, entry: MenuEntry(action: .tool, tool: t)) }
        var children: [MenuNode] = [.item(title: "Avec ses réglages", symbol: nil, entry: MenuEntry(action: .tool, tool: t))]
        children += variants.map { v in
            .item(title: v.title, symbol: nil, entry: MenuEntry(action: .tool, tool: t, toolOptions: v.options))
        }
        return .submenu(title: t.label, symbol: t.symbol, children: children)
    }
}

/// A ready-made set of options offered next to a tool in the menus (« Rogner › 9:16 »).
struct ToolMenuVariant: Hashable, Sendable {
    var title: String
    var options: [String: JSONValue]
}

extension ToolID {
    /// Whether the tool runs on files without its window, with its saved options: from the Finder, the Share panel, a
    /// menu bar tile or a recipe step. Tools that need choices on screen (the pages of a PDF, the links to download) open
    /// their page instead. A new tool gets this from its shape; add a case here only for an exception.
    var runsInBackground: Bool {
        guard engine != nil else { return false }
        switch shape {
        case .perFile, .assemble: return true
        case .pages, .links: return false
        }
    }

    /// A tool that needs its window but starts from the selected files (Organiser les pages): the menus open it.
    var opensWithFiles: Bool { engine != nil && shape == .pages }

    /// Files a selection needs for the tool to make sense in a menu (combining one PDF does nothing).
    var minimumMenuInputs: Int {
        switch self {
        case .combinePDFs, .combineVideos, .mergeAudio, .slideshow: 2
        default: 1
        }
    }

    /// Files a selection may have at most for the tool in a menu (Organiser les pages works on one PDF).
    var maximumMenuInputs: Int? { shape == .pages ? 1 : nil }

    /// Ready-made options offered in the menus, besides the tool's saved options.
    var menuVariants: [ToolMenuVariant] {
        switch self {
        case .crop:
            // Proportions kept around what draws the eye (`CropOptions`: mode, ratio "L:H", anchor).
            [("Carré 1:1", "1:1"), ("Portrait 9:16", "9:16"), ("Paysage 16:9", "16:9")].map { title, ratio in
                ToolMenuVariant(title: title, options: ["mode": .string("aspectRatio"), "ratio": .string(ratio), "anchor": .string("smart")])
            }
        default: []
        }
    }
}
