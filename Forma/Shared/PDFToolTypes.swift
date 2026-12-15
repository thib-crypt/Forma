import Foundation

// Pure parts of the PDF tools (Foundation only: shared with the extensions and the tests). The engine that uses them
// is Engines/PDFTools.swift; the windows are in Tools/<Tool>/.

// MARK: - Page ranges ("1-3, 5, 8-")

/// A run of pages, 1-based and inclusive.
struct PageRange: Hashable, Codable, Sendable {
    var first: Int
    var last: Int

    init(_ first: Int, _ last: Int) { self.first = first; self.last = last }

    var count: Int { last - first + 1 }
    /// "5" for a single page, "1-3" otherwise. Also the suffix of the split file name.
    var label: String { first == last ? "\(first)" : "\(first)-\(last)" }
    /// 0-based page indices, as PDFKit counts.
    var indices: [Int] { Array((first - 1)...(last - 1)) }
}

enum PageRangeError: LocalizedError, Equatable {
    case invalid(String)
    case pageMissing(Int, pageCount: Int)
    case emptyDocument

    var errorDescription: String? {
        switch self {
        case .invalid(let token):
            "« \(token) » n'est pas une plage de pages. Écrivez par exemple 1-3, 5, 8-."
        case .pageMissing(let page, let count):
            "La page \(page) n'existe pas : ce PDF a \(count) page\(count > 1 ? "s" : "")."
        case .emptyDocument:
            "Ce PDF n'a aucune page."
        }
    }
}

enum PageRanges {
    /// Parses "1-3, 5, 8-" against a document of `pageCount` pages.
    ///
    /// - Blank text means one file per page.
    /// - Ranges are separated by commas or semicolons; spaces and dashes (-, –, —) are tolerated.
    /// - "8-" runs to the last page and "-3" starts at the first. A range that starts inside the document but ends past
    ///   it is cut at the last page (the same text then works on PDFs of different lengths); a range that starts past it
    ///   is an error.
    static func parse(_ text: String, pageCount: Int) throws -> [PageRange] {
        guard pageCount > 0 else { throw PageRangeError.emptyDocument }
        let tokens = text
            .replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
            .split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.filter { !$0.isWhitespace } }
            .filter { !$0.isEmpty }
        if tokens.isEmpty { return (1...pageCount).map { PageRange($0, $0) } }
        return try tokens.map { token in
            let parts = token.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            let first: Int, last: Int
            switch parts.count {
            case 1:
                guard let n = Int(parts[0]) else { throw PageRangeError.invalid(token) }
                first = n; last = n
            case 2:
                if parts[0].isEmpty && parts[1].isEmpty { throw PageRangeError.invalid(token) }
                guard let a = parts[0].isEmpty ? 1 : Int(parts[0]),
                      let b = parts[1].isEmpty ? pageCount : Int(parts[1]) else { throw PageRangeError.invalid(token) }
                first = a; last = b
            default:
                throw PageRangeError.invalid(token)
            }
            guard first >= 1 else { throw PageRangeError.invalid(token) }
            // "12-" on a 10-page PDF: the start is missing, not the syntax.
            guard first <= pageCount else { throw PageRangeError.pageMissing(first, pageCount: pageCount) }
            guard last >= first else { throw PageRangeError.invalid(token) }
            return PageRange(first, min(last, pageCount))
        }
    }

    /// Only checks the syntax (for the options field, before any PDF is known).
    static func isValidSyntax(_ text: String) -> Bool {
        if text.allSatisfy({ $0.isWhitespace || $0 == "," || $0 == ";" }) { return true }
        return (try? parse(text, pageCount: Int(Int32.max))) != nil
    }
}

// MARK: - Output names

/// Names of the files the tools write, next to their first input. Translated from the reference app's naming:
/// `<name> (combiné).pdf`, `<name>-1.pdf`, `<name>-1-3.pdf`, `<name> (modifié).pdf`, `<first image>.pdf`.
enum ToolNaming {
    static func combinedPDF(first: URL) -> String { "\(base(first)) (combiné)" }
    static func splitPDF(_ input: URL, range: PageRange) -> String { "\(base(input))-\(range.label)" }
    static func organizedPDF(_ input: URL) -> String { "\(base(input)) (modifié)" }
    static func imagesPDF(first: URL) -> String { base(first) }

    static func base(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    /// A name typed by the user: trimmed, without path separators, without the extension if they typed it.
    /// `nil` when blank (the automatic name applies).
    static func custom(_ text: String, ext: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if s.lowercased().hasSuffix(".\(ext.lowercased())") { s = String(s.dropLast(ext.count + 1)) }
        s = s.trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        return s.isEmpty ? nil : s
    }

    /// `base.ext`, or `base 2.ext`, `base 3.ext`… when taken. Never overwrites: a tool never replaces a file.
    /// `taken` gets a file name; `reserved` are names already handed out in this run (not on disk yet).
    static func unique(_ base: String, ext: String, reserved: Set<String> = [], taken: (String) -> Bool) -> String {
        func name(_ b: String) -> String { ext.isEmpty ? b : "\(b).\(ext)" }
        var candidate = name(base)
        var n = 2
        while reserved.contains(candidate.lowercased()) || taken(candidate) {
            candidate = name("\(base) \(n)")
            n += 1
        }
        return candidate
    }
}

// MARK: - Organizer pages

/// One page of the result of « Organiser les pages »: which page of the source (0-based) and how far it is turned.
struct PDFPageSpec: Hashable, Codable, Sendable {
    var index: Int
    /// Extra clockwise rotation, in degrees (a multiple of 90), added to the page's own rotation.
    var rotation: Int = 0
}

// MARK: - History rows

/// Decoding of the `entries` table, tolerant of what older and newer builds wrote.
enum HistoryCodec {
    /// `entries.mode` holds a tool id. Rows written before the tools held a pipeline mode, whose raw values are the
    /// same strings (`convert`, `compress`, `upscale`). A value this build does not know (a newer Forma wrote it) or a
    /// missing one still loads, as Convertir, so the entry and its undo stay available.
    static func tool(from raw: String?) -> ToolID {
        guard let raw, !raw.isEmpty else { return .convert }
        return ToolID(rawValue: raw) ?? ProcessMode(rawValue: raw.lowercased()).map(ToolID.init) ?? .convert
    }

    /// `entries.inputs`: every input of a tool that makes one file from several (JSON array of paths).
    /// `nil` (NULL in the table) for single-input entries, which is what older rows have.
    static func encodeInputs(_ paths: [String]) -> String? {
        guard paths.count > 1, let data = try? JSONEncoder().encode(paths) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Never fails: NULL, an empty string or something unreadable give an empty list.
    static func decodeInputs(_ text: String?) -> [String] {
        guard let text, let data = text.data(using: .utf8),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list.filter { !$0.isEmpty }
    }
}
