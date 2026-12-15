import Foundation

/// File-name patterns: the tokens, their rendering and the check for patterns that give back the original name.
/// Pure Foundation, so it is shared with the tests (`NamePattern` in Core reads the values from the file).
enum NamingTokens {

    /// Tokens offered by the « Insérer un jeton » menus, with a short help.
    static let catalog: [(token: String, help: String)] = [
        ("{original}", "Nom d'origine"),
        ("{date}", "Date (AAAA-MM-JJ)"),
        ("{datetime}", "Date et heure"),
        ("{year}", "Année"),
        ("{month}", "Mois"),
        ("{day}", "Jour"),
        ("{time}", "Heure (HH-mm-ss)"),
        ("{camera}", "Appareil photo"),
        ("{iso}", "Sensibilité ISO"),
        ("{width}", "Largeur"),
        ("{height}", "Hauteur"),
        ("{format}", "Format de sortie"),
        ("{index}", "Numéro dans le lot (001)"),
        ("{sequence:3}", "Numéro sur 3 chiffres : 001, 002…"),
        ("{sequence:3+10}", "Numéro sur 3 chiffres à partir de 10 : 010, 011…"),
    ]

    /// What a pattern is rendered from. Missing metadata is `nil`.
    struct Values: Sendable {
        var original: String
        var date: Date
        var camera: String?
        var iso: Int?
        var width: Int?
        var height: Int?
        var format: String
        /// Position in the batch, from 1.
        var index: Int

        init(original: String, date: Date = Date(), camera: String? = nil, iso: Int? = nil,
             width: Int? = nil, height: Int? = nil, format: String = "", index: Int = 1) {
            self.original = original; self.date = date; self.camera = camera; self.iso = iso
            self.width = width; self.height = height; self.format = format; self.index = index
        }
    }

    /// `{sequence}`, `{sequence:N}` and `{sequence:N+k}`: the position in the batch, padded to N digits, starting at k.
    /// `{sequence:3}` gives 001 for the first file, `{sequence:3+10}` gives 010.
    static func sequence(width: Int?, start: Int?, index: Int) -> String {
        let value = (start ?? 1) + max(1, index) - 1
        let digits = min(10, max(1, width ?? 1))
        let raw = String(value)
        return raw.count >= digits ? raw : String(repeating: "0", count: digits - raw.count) + raw
    }

    private static let sequenceRegex = try! NSRegularExpression(pattern: #"\{sequence(?::(\d{1,2})(?:\+(\d{1,9}))?)?\}"#)

    /// Replaces every sequence token of `pattern`.
    static func expandSequences(_ pattern: String, index: Int) -> String {
        let ns = pattern as NSString
        var out = ""
        var cursor = 0
        for m in sequenceRegex.matches(in: pattern, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            let width = m.range(at: 1).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: 1)))
            let start = m.range(at: 2).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: 2)))
            out += sequence(width: width, start: start, index: index)
            cursor = m.range.location + m.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    /// The file name (without extension) a pattern gives. An empty pattern means `{original}`; unknown tokens are removed;
    /// separators left at the ends are trimmed; an empty result falls back to the original name.
    static func render(_ pattern: String, _ v: Values) -> String {
        func f(_ s: String) -> String {
            let d = DateFormatter()
            d.locale = Locale(identifier: "en_US_POSIX")
            d.dateFormat = s
            return d.string(from: v.date)
        }
        var out = pattern.isEmpty ? "{original}" : pattern
        out = expandSequences(out, index: v.index)
        let map: [(String, String?)] = [
            ("{original}", v.original), ("{datetime}", f("yyyy-MM-dd_HH-mm-ss")), ("{date}", f("yyyy-MM-dd")),
            ("{year}", f("yyyy")), ("{month}", f("MM")), ("{day}", f("dd")), ("{time}", f("HH-mm-ss")),
            ("{camera}", v.camera), ("{iso}", v.iso.map(String.init)),
            ("{width}", v.width.map(String.init)), ("{height}", v.height.map(String.init)),
            ("{format}", v.format), ("{index}", String(format: "%03d", v.index)),
        ]
        for (k, value) in map { out = out.replacingOccurrences(of: k, with: value ?? "") }
        // Unknown tokens are removed.
        out = out.replacingOccurrences(of: #"\{[a-zA-Z]+(:[^}]*)?\}"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: " _-."))
        return out.isEmpty ? v.original : out
    }

    /// True when the pattern can give back the original name for some file: only `{original}` and tokens that may be
    /// empty (missing metadata) are left. A same-format result next to the original would then take its name.
    static func reproducesOriginal(_ pattern: String) -> Bool {
        let marker = "ORIGINALNAME"
        let v = Values(original: marker, date: Date(timeIntervalSince1970: 0), camera: nil, iso: nil,
                       width: nil, height: nil, format: "fmt", index: 1)
        return render(pattern, v) == marker
    }

    /// An example of the name a pattern gives, for the settings (« IMG_4021_converti.webp »).
    static func example(_ pattern: String, ext: String, index: Int = 1) -> String {
        var c = DateComponents()
        c.year = 2026; c.month = 12; c.day = 15; c.hour = 14; c.minute = 30; c.second = 5
        let date = Calendar(identifier: .gregorian).date(from: c) ?? Date()
        let v = Values(original: "IMG_4021", date: date, camera: "iPhone 17 Pro", iso: 100,
                       width: 4032, height: 3024, format: ext, index: index)
        return render(pattern, v) + "." + ext
    }
}
