import Foundation

// Pure parts of `RequestAction.tool` (Foundation only: shared with the extensions and the tests). The app side, which
// plans and runs these requests, is Integration/ToolJobs.swift.

extension ToolID {
    /// A tool named the way people type it: its id (`combinePDFs`), its CLI command (`combine-pdfs`) or any spelling
    /// that only differs in case, dashes, underscores or spaces.
    static func resolve(_ text: String) -> ToolID? {
        func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let k = key(text)
        guard !k.isEmpty else { return nil }
        return allCases.first { key($0.rawValue) == k } ?? allCases.first { $0.cliCommand.map(key) == k }
    }
}

/// Finder's « Nom » sort: numbers inside names compare as numbers (`scan 2` before `scan 10`), case and accents follow
/// the user's locale. Folders sort before their content so `a/b` stays after `a`.
enum FinderOrder {
    static func sorted(_ urls: [URL]) -> [URL] {
        urls.sorted { a, b in
            let pa = a.deletingLastPathComponent().path, pb = b.deletingLastPathComponent().path
            if pa != pb { return pa.localizedStandardCompare(pb) == .orderedAscending }
            let r = a.lastPathComponent.localizedStandardCompare(b.lastPathComponent)
            return r == .orderedSame ? a.path < b.path : r == .orderedAscending
        }
    }
}

extension ExternalRequest {
    /// Query items of a tool link that are not options of the tool.
    static let linkReservedKeys: Set<String> = ["path", "file", "dest", "reveal", "options"]

    /// `forma://tool/<outil>?path=/a.pdf&path=/b.pdf[&options={json}][&<option>=<valeur>…][&dest=clipboard]`
    ///
    /// For Raycast, Alfred, Copia and scripts. Each extra query item is an option of the tool (`pageRange=1-3`,
    /// `quality=70`, `pageSize=a4`); `options` holds them all as JSON. Paths must be absolute (`~` is expanded).
    /// Any web page can open such a link: the app treats it as untrusted (no Drop, no output folder).
    init?(toolLink url: URL) {
        guard url.scheme?.lowercased() == "forma", url.host()?.lowercased() == "tool",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let name = url.pathComponents.first { $0 != "/" } ?? ""
        guard let tool = ToolID.resolve(name) else { return nil }
        let items = comps.queryItems ?? []
        let paths = items.filter { $0.name == "path" || $0.name == "file" }.compactMap(\.value)
            .map { ($0 as NSString).expandingTildeInPath }
            .filter { $0.hasPrefix("/") || (tool.shape == .links && $0.lowercased().hasPrefix("http")) }
        guard !paths.isEmpty else { return nil }
        var options: [String: JSONValue] = [:]
        if let json = items.first(where: { $0.name == "options" })?.value, let data = json.data(using: .utf8),
           let given = [String: JSONValue](jsonData: data) {
            options = given
        }
        for item in items where !Self.linkReservedKeys.contains(item.name) {
            options[item.name] = JSONValue(parsing: item.value ?? "true")
        }
        self = .tool(tool, source: .url, paths: paths, options: options.isEmpty ? nil : options)
        if items.first(where: { $0.name == "dest" })?.value == "clipboard" { destination = .clipboard }
        if let v = items.first(where: { $0.name == "reveal" })?.value { reveal = JSONValue(parsing: v) == .bool(true) }
    }
}

/// What a public `forma://` link (which any web page can open) may pass to a tool.
enum ToolRequestTrust {
    /// Options of a public `forma://` link: never a place to write or read (`destinationPath`, `mockupPath`…), a
    /// password, or a path given as a value; the saved options are used for those.
    static func untrustedOptions(_ options: [String: JSONValue]) -> [String: JSONValue] {
        let refused = ["path", "folder", "directory", "destination", "output", "overwrite", "replace", "delete", "trash",
                       "password"]
        func looksLikePath(_ v: JSONValue) -> Bool {
            switch v {
            case .string(let s):
                let t = s.trimmingCharacters(in: .whitespaces)
                return t.hasPrefix("/") || t.hasPrefix("~") || t.hasPrefix("file:") || t.contains("../")
            case .array(let a): return a.contains(where: looksLikePath)
            case .object(let o): return o.values.contains(where: looksLikePath)
            default: return false
            }
        }
        return options.filter { key, value in
            let k = key.lowercased()
            return !refused.contains(where: k.contains) && !looksLikePath(value)
        }
    }
}
