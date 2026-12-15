import Foundation

/// What the Share panel was asked to do. Pure, like the request it makes, so the tests check it without the extension.
enum ShareChoice: Hashable, Sendable {
    case process(ProcessMode, target: String?, preset: CompressionPreset?)
    case recipe(UUID)
    /// A sidebar tool (the same entries as the Finder menu), with the options of a menu variant if one was picked.
    case tool(ToolID, options: [String: JSONValue]?)
    /// The items as they are, to Drop.
    case upload
}

extension ExternalRequest {
    /// The request the Share panel hands to Forma. `drop` sends the results to Drop (for `.upload`, the items themselves).
    /// A tool that runs without its window becomes a `.tool` request (background, HUD); one that needs its window
    /// (Organiser les pages) opens its page with the items.
    static func share(_ choice: ShareChoice, destination: RequestDestination, drop: DropOptions?) -> ExternalRequest {
        var r = ExternalRequest(source: .share)
        switch choice {
        case .process(let mode, let target, let preset):
            r.mode = mode
            r.target = mode == .convert ? target : nil
            if mode == .compress, let preset { r.overrides = RequestOverrides(preset: preset) }
        case .recipe(let id):
            r.action = .recipe
            r.recipe = id
        case .tool(let tool, let options):
            r.action = tool.runsInBackground ? .tool : .open
            r.tool = tool
            if tool.runsInBackground { r.toolOptions = options }
        case .upload:
            r.action = .upload
            r.drop = drop ?? DropOptions()
        }
        if r.action != .open {
            r.destination = destination
            if r.action != .upload { r.drop = drop }
        }
        return r
    }
}
