import Foundation

// Pure parts of « Transcrire » (Foundation only: shared with the extensions and the tests). The engines that use them
// are Engines/Transcriber.swift (Apple's SpeechAnalyzer, « Rapide ») and Engines/WhisperEngine.swift (whisper.cpp,
// « Haute qualité »); the window is in Tools/Transcribe/.

// MARK: - Options

/// File written next to each source.
enum TranscriptFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case txt, srt, vtt
    var id: String { rawValue }
    var ext: String { rawValue }
    var label: String { rawValue.uppercased() }
    var detail: String {
        switch self {
        case .txt: "Texte seul, en paragraphes"
        case .srt: "Sous-titres horodatés, lus partout"
        case .vtt: "Sous-titres WebVTT, pour le web"
        }
    }
}

/// « Rapide » = Apple's on-device transcription (nothing to download from Forma). « Haute qualité » = whisper
/// large-v3-turbo through whisper.cpp, downloaded once from the tool's page.
enum TranscriptionModelKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case fast, highQuality
    var id: String { rawValue }
    var label: String { self == .fast ? "Rapide" : "Haute qualité" }
    var detail: String {
        switch self {
        case .fast: "Transcription d'Apple, intégrée à macOS. Très rapide, une quinzaine de langues."
        case .highQuality: "Whisper large-v3-turbo. Plus juste, 99 langues, plus lent."
        }
    }
    /// CLI spellings: `rapide`, `fast`, `apple` / `hq`, `haute`, `whisper`…
    init?(cli: String) {
        switch cli.lowercased().folding(options: .diacriticInsensitive, locale: nil) {
        case "rapide", "fast", "apple", "speech": self = .fast
        case "hq", "haute", "haute-qualite", "hautequalite", "high", "highquality", "whisper": self = .highQuality
        default: return nil
        }
    }
}

/// The languages offered: « Automatique » and whisper's 99 (100 with Cantonese). Apple's transcription covers fewer
/// (see `Transcriber.supportedLanguages`); the window marks the others.
enum TranscriptionLanguages {
    static let auto = "auto"

    /// whisper.cpp language codes, in its own order (most spoken first).
    static let codes: [String] = [
        "en", "zh", "de", "es", "ru", "ko", "fr", "ja", "pt", "tr", "pl", "ca", "nl", "ar", "sv", "it", "id", "hi", "fi",
        "vi", "he", "uk", "el", "ms", "cs", "ro", "da", "hu", "ta", "no", "th", "ur", "hr", "bg", "lt", "la", "mi", "ml",
        "cy", "sk", "te", "fa", "lv", "bn", "sr", "az", "sl", "kn", "et", "mk", "br", "eu", "is", "hy", "ne", "mn", "bs",
        "kk", "sq", "sw", "gl", "mr", "pa", "si", "km", "sn", "yo", "so", "af", "oc", "ka", "be", "tg", "sd", "gu", "am",
        "yi", "lo", "uz", "fo", "ht", "ps", "tk", "nn", "mt", "sa", "lb", "my", "bo", "tl", "mg", "as", "tt", "haw", "ln",
        "ha", "ba", "jw", "su", "yue",
    ]

    private static let french = Locale(identifier: "fr_FR")

    /// « Français », « Anglais »…; « Automatique » for `auto`.
    static func name(_ code: String) -> String {
        if code == auto { return "Automatique" }
        let id = code == "jw" ? "jv" : code
        guard let n = french.localizedString(forLanguageCode: id), n.lowercased() != id else { return code }
        return n.prefix(1).uppercased() + n.dropFirst()
    }

    /// Codes sorted by their French name, for menus.
    static var sortedByName: [String] {
        codes.sorted { name($0).compare(name($1), locale: french) == .orderedAscending }
    }

    /// Reads what a user typed: `fr`, `FR`, `fr-FR`, `fr_CA`, `français`, `French`, `auto`, `automatique`. Returns a
    /// whisper code or `auto`, `nil` when unknown.
    static func normalize(_ input: String) -> String? {
        let s = input.trimmingCharacters(in: .whitespaces).lowercased()
        if s.isEmpty || s == "auto" || s == "automatique" || s == "automatic" { return auto }
        let base = String(s.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
        if base == "jv" { return "jw" }
        if codes.contains(base) { return base }
        if base == "nb" { return "no" }
        let folded = s.folding(options: .diacriticInsensitive, locale: nil)
        let english = Locale(identifier: "en_US")
        return codes.first { code in
            let id = code == "jw" ? "jv" : code
            return [french, english].contains {
                $0.localizedString(forLanguageCode: id)?.lowercased().folding(options: .diacriticInsensitive, locale: nil) == folded
            }
        }
    }
}

// MARK: - Words and cues

/// A recognised word with its time in the audio, in seconds. `text` keeps the spacing the recogniser produced (a
/// leading space for most words; none in Chinese or Japanese), so joining the words gives back the text.
struct CaptionWord: Equatable, Sendable {
    var text: String
    var start: Double
    var end: Double
}

/// A subtitle: one or two lines on screen from `start` to `end` (seconds).
struct CaptionCue: Equatable, Sendable {
    var start: Double
    var end: Double
    var text: String
}

enum CaptionSegmenter {
    /// Limits of one subtitle (§7.1 of the plan): two lines of 42 characters, 6 seconds. Characters are counted in
    /// columns (`width`): a Chinese, Japanese or Korean character takes two.
    struct Limits: Sendable {
        var maxChars = 84
        var maxDuration = 6.0
        /// A cue that ends a sentence is closed once it is this long.
        var sentenceChars = 30
        /// A silence this long between two words always starts a new cue.
        var pause = 1.2
        /// Cues shorter than this are stretched (without overlapping the next one), so they can be read.
        var minDuration = 0.8
    }

    /// Turns recogniser fragments into words: a fragment without a time (punctuation, a space) joins the word before it.
    static func words(from fragments: [(text: String, start: Double?, end: Double?)]) -> [CaptionWord] {
        var out: [CaptionWord] = []
        for f in fragments {
            if let s = f.start, let e = f.end, !f.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append(CaptionWord(text: f.text, start: s, end: max(s, e)))
            } else if !out.isEmpty {
                out[out.count - 1].text += f.text
            } else if !f.text.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append(CaptionWord(text: f.text, start: f.start ?? 0, end: f.end ?? f.start ?? 0))
            }
        }
        return out
    }

    /// Groups words into cues: at most `maxChars` characters and `maxDuration` seconds, closed after the end of a
    /// sentence once long enough, and at every long silence.
    static func cues(_ words: [CaptionWord], limits: Limits = Limits()) -> [CaptionCue] {
        var out: [CaptionCue] = []
        var current: [CaptionWord] = []
        func text(_ ws: ArraySlice<CaptionWord>) -> String { ws.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) }
        func close(_ ws: ArraySlice<CaptionWord>) {
            guard let first = ws.first, let last = ws.last else { return }
            out.append(CaptionCue(start: first.start, end: ws.map(\.end).max() ?? last.end, text: text(ws)))
        }
        for w in words {
            if let first = current.first, let last = current.last {
                let soFar = text(current[...])
                let tooLong = width((soFar + w.text).trimmingCharacters(in: .whitespaces)) > limits.maxChars
                    || w.end - first.start > limits.maxDuration
                if w.start - last.end >= limits.pause || (endsSentence(soFar) && width(soFar) >= limits.sentenceChars) {
                    close(current[...])
                    current = []
                } else if tooLong {
                    // Full: cut after the last comma or sentence end of the second half, if any, so a clause stays whole.
                    let breakable = current.indices.dropLast().last { i in
                        let t = current[i].text.trimmingCharacters(in: .whitespaces)
                        return (endsSentence(t) || ",;:，、；：".contains(t.last ?? " ")) && width(text(current[...i])) >= limits.maxChars * 2 / 5
                    }
                    if let i = breakable {
                        close(current[...i])
                        current = Array(current[(i + 1)...])
                        if let f = current.first, width((text(current[...]) + w.text).trimmingCharacters(in: .whitespaces)) > limits.maxChars
                            || w.end - f.start > limits.maxDuration {
                            close(current[...])
                            current = []
                        }
                    } else {
                        close(current[...])
                        current = []
                    }
                }
            }
            current.append(w)
        }
        close(current[...])
        out.removeAll { $0.text.isEmpty }
        // Readable durations, never overlapping, always in order.
        for i in out.indices {
            if i > 0, out[i].start < out[i - 1].end { out[i].start = out[i - 1].end }
            if out[i].end < out[i].start { out[i].end = out[i].start }
            if out[i].end - out[i].start < limits.minDuration {
                let next = i + 1 < out.count ? out[i + 1].start : .greatestFiniteMagnitude
                out[i].end = min(out[i].start + limits.minDuration, max(out[i].end, next))
            }
        }
        return out
    }

    static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespaces).last else { return false }
        return ".?!…。？！".contains(last)
    }

    /// Columns a text takes on screen: two for a Chinese, Japanese or Korean character (full width), one otherwise.
    /// For other scripts it is the number of characters.
    static func width<S: StringProtocol>(_ text: S) -> Int {
        text.reduce(0) { $0 + (isWide($1) ? 2 : 1) }
    }

    static func isWide(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value, v >= 0x1100 else { return false }
        return (0x1100...0x115F).contains(v) || (0x2E80...0xA4CF).contains(v) || (0xAC00...0xD7A3).contains(v)
            || (0xF900...0xFAFF).contains(v) || (0xFE30...0xFE4F).contains(v) || (0xFF00...0xFF60).contains(v)
            || (0xFFE0...0xFFE6).contains(v) || (0x20000...0x3FFFD).contains(v)
    }

    /// Splits a cue's text into two balanced lines when it is wider than `maxLine` columns: at the space nearest the
    /// middle, or, in a text without spaces (Chinese, Japanese…), between two characters.
    static func lines(_ text: String, maxLine: Int = 42) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard width(t) > maxLine else { return t }
        let spaces = t.indices.filter { t[$0] == " " }
        guard !spaces.isEmpty else { return splitWithoutSpaces(t, maxLine: maxLine) }
        let middle = width(t) / 2
        let cut = spaces.min { abs(width(t[..<$0]) - middle) < abs(width(t[..<$1]) - middle) }!
        return String(t[..<cut]) + "\n" + String(t[t.index(after: cut)...])
    }

    /// Two lines from a text without spaces: after a punctuation mark near the middle if there is one (and both lines
    /// still fit), else at the middle — never with a punctuation mark opening the second line, nor inside a run of
    /// Latin letters or digits.
    private static func splitWithoutSpaces(_ t: String, maxLine: Int) -> String {
        let chars = Array(t)
        guard chars.count > 1 else { return t }
        let closing = Set("，、。！？；：,.!?;:…」』）】》〉)]%")
        // Columns before each place a cut can go (between chars[k - 1] and chars[k]).
        var before = [0]
        for c in chars { before.append(before.last! + (isWide(c) ? 2 : 1)) }
        let total = before.last!, half = total / 2, reach = max(2, total / 6), longest = max(maxLine, half + 2)
        func distance(_ k: Int) -> Int { abs(before[k] - half) }
        func fits(_ k: Int) -> Bool { max(before[k], total - before[k]) <= longest }
        let middle = (1..<chars.count).min { distance($0) < distance($1) } ?? 1
        var cut = (1..<chars.count).filter { closing.contains(chars[$0 - 1]) && !closing.contains(chars[$0]) && distance($0) <= reach && fits($0) }
            .min { distance($0) < distance($1) } ?? middle
        func latin(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }
        func bad(_ k: Int) -> Bool { closing.contains(chars[k]) || (latin(chars[k - 1]) && latin(chars[k])) }
        if bad(cut) {
            // The nearest good place on either side of the middle.
            cut = (1..<chars.count).filter { !bad($0) }.min { distance($0) < distance($1) } ?? cut
        }
        return String(chars[..<cut]) + "\n" + String(chars[cut...])
    }
}

// MARK: - Writing

enum CaptionWriter {
    /// `01:02:03,456` (SRT) or `01:02:03.456` (WebVTT).
    static func timestamp(_ seconds: Double, vtt: Bool) -> String {
        // Up to 99:59:59.999; a value that is not a number counts as 0 (Int() of it would crash).
        let ms = seconds.isFinite ? Int((min(max(seconds, 0), 359_999.999) * 1000).rounded()) : 0
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, vtt ? "." : ",", ms % 1000)
    }

    static func srt(_ cues: [CaptionCue]) -> String {
        cues.enumerated().map { i, c in
            "\(i + 1)\n\(timestamp(c.start, vtt: false)) --> \(timestamp(c.end, vtt: false))\n\(srtText(c.text))\n"
        }.joined(separator: "\n")
    }

    static func vtt(_ cues: [CaptionCue]) -> String {
        "WEBVTT\n\n" + cues.map { c in
            "\(timestamp(c.start, vtt: true)) --> \(timestamp(c.end, vtt: true))\n\(vttText(c.text))\n"
        }.joined(separator: "\n")
    }

    /// A cue's text in SRT: two balanced lines at most, no blank line (it would end the cue), no arrow.
    static func srtText(_ text: String) -> String {
        CaptionSegmenter.lines(flatten(text)).replacingOccurrences(of: "-->", with: "→")
    }

    /// A cue's text in WebVTT: also escaped, since `<`, `>` and `&` start tags and entities there.
    static func vttText(_ text: String) -> String {
        CaptionSegmenter.lines(flatten(text))
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func flatten(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Plain text: the words joined, a new paragraph after a sentence followed by a pause (or after a long silence).
    static func text(_ words: [CaptionWord], paragraphPause: Double = 1.6, longSilence: Double = 4) -> String {
        var paragraphs: [String] = []
        var current = ""
        var lastEnd: Double?
        for w in words {
            if let e = lastEnd, !current.isEmpty {
                let gap = w.start - e
                if gap >= longSilence || (gap >= paragraphPause && CaptionSegmenter.endsSentence(current)) {
                    paragraphs.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                    current = ""
                }
            }
            current += w.text
            lastEnd = w.end
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            paragraphs.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return paragraphs.map { collapseSpaces($0) }.joined(separator: "\n\n") + (paragraphs.isEmpty ? "" : "\n")
    }

    private static func collapseSpaces(_ s: String) -> String {
        s.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
    }

    /// The file's contents in `format`.
    static func render(_ format: TranscriptFormat, words: [CaptionWord]) -> String {
        switch format {
        case .txt: text(words)
        case .srt: srt(CaptionSegmenter.cues(words))
        case .vtt: vtt(CaptionSegmenter.cues(words))
        }
    }

    /// Words with nothing in them besides noise markers ("[Musique]", "(applaudissements)", "[BLANK_AUDIO]") mean
    /// there was no speech: nothing is written.
    static func hasSpeech(_ words: [CaptionWord]) -> Bool {
        let text = words.map(\.text).joined()
            .replacingOccurrences(of: "\\[[^\\]]*\\]|\\([^)]*\\)|♪", with: " ", options: .regularExpression)
        return text.contains { $0.isLetter || $0.isNumber }
    }
}

// MARK: - Reading (subtitles from a site)

enum CaptionReader {
    /// Reads SRT or WebVTT cues (tags removed). Tolerant: unknown lines are skipped.
    static func cues(_ text: String) -> [CaptionCue] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var out: [CaptionCue] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line.contains("-->"), let range = timeRange(line) {
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    body.append(lines[i])
                    i += 1
                }
                let text = body.joined(separator: " ")
                    .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
                    .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&nbsp;", with: " ")
                    .trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { out.append(CaptionCue(start: range.0, end: range.1, text: text)) }
            } else {
                i += 1
            }
        }
        return out
    }

    private static func timeRange(_ line: String) -> (Double, Double)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2, let a = seconds(parts[0]),
              let b = seconds(parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? "") else { return nil }
        return (a, b)
    }

    /// `01:02:03,456`, `01:02:03.456` or `02:03.456`.
    static func seconds(_ text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = t.split(separator: ":").map(String.init)
        guard (2...3).contains(parts.count), let s = Double(parts.last!), s.isFinite, s >= 0 else { return nil }
        let nums = parts.dropLast().compactMap { Int($0) }
        guard nums.count == parts.count - 1, nums.allSatisfy({ (0...1_000_000).contains($0) }) else { return nil }
        return nums.reduce(0) { $0 * 60 + Double($1) } * 60 + s
    }

    /// Cues back to timed words (one word per cue's word, spread evenly over the cue), so that a site's subtitles go
    /// through the same writer as a transcription. Consecutive duplicate lines (rolling captions) are dropped.
    static func words(_ cues: [CaptionCue]) -> [CaptionWord] {
        var out: [CaptionWord] = []
        var previous = ""
        for c in cues {
            var text = c.text
            if text.hasPrefix(previous), !previous.isEmpty { text = String(text.dropFirst(previous.count)) }
            previous = c.text
            let tokens = text.split(separator: " ").map(String.init)
            guard !tokens.isEmpty else { continue }
            let step = max(0, c.end - c.start) / Double(tokens.count)
            for (k, tok) in tokens.enumerated() {
                out.append(CaptionWord(text: " " + tok, start: c.start + step * Double(k), end: c.start + step * Double(k + 1)))
            }
        }
        return out
    }
}

// MARK: - « Noms et termes » (Rapide)

/// Apple's transcriber ignores a custom vocabulary (§7.1). In « Rapide », a pass after the transcription replaces
/// words (or runs of up to three words) that are close to one of the given terms: same letters once folded, a small
/// edit distance, or the same simple phonetic key. Common words of the language are left alone (`isCommonWord`).
enum TermCorrector {
    /// "Forma, PDFKit; Julian Treasure" → ["Forma", "PDFKit", "Julian Treasure"].
    static func terms(from text: String) -> [String] {
        var seen = Set<String>()
        return text.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    struct Result: Equatable {
        var words: [CaptionWord]
        var replacements: Int
    }

    static func correct(_ words: [CaptionWord], terms: [String], isCommonWord: (String) -> Bool = { _ in false }) -> Result {
        let prepared = terms.map { (term: $0, folded: fold($0), key: phoneticKey($0), words: $0.split(separator: " ").count) }
            .filter { $0.folded.count >= 2 }
        guard !prepared.isEmpty, !words.isEmpty else { return Result(words: words, replacements: 0) }
        var out: [CaptionWord] = []
        var count = 0
        var i = 0
        while i < words.count {
            let maxN = min(4, words.count - i)
            // Exact matches first (longest run: "PDF kit" before "PDF"), then close ones (shortest run first).
            var found: (n: Int, term: String)?
            search: for exact in [true, false] {
                for n in exact ? Array((1...maxN).reversed()) : Array(1...maxN) {
                    let run = words[i..<(i + n)]
                    // A run never crosses the end of a sentence or a comma.
                    if n > 1, run.dropLast().contains(where: { CaptionSegmenter.endsSentence($0.text) || $0.text.hasSuffix(",") }) { continue }
                    let cores = run.map { core($0.text).core }
                    let joined = fold(cores.joined())
                    guard !joined.isEmpty else { continue }
                    for t in prepared where abs(t.words - n) <= 2 {
                        if exact ? joined == t.folded : isClose(joined, cores: cores, term: t, isCommonWord: isCommonWord) {
                            found = (n, t.term)
                            break search
                        }
                    }
                }
            }
            guard let (n, term) = found else {
                out.append(words[i])
                i += 1
                continue
            }
            let run = words[i..<(i + n)]
            let text = core(run.first!.text).lead + term + core(run.last!.text).trail
            if text != run.map(\.text).joined() { count += 1 }
            out.append(CaptionWord(text: text, start: run.first!.start, end: run.map(\.end).max()!))
            i += n
        }
        return Result(words: out, replacements: count)
    }

    private static func isClose(_ joined: String, cores: [String],
                                term: (term: String, folded: String, key: String, words: Int),
                                isCommonWord: (String) -> Bool) -> Bool {
        let length = term.folded.count
        guard joined.first == term.folded.first || phoneticKey(joined).first == term.key.first else { return false }
        let d = distance(joined, term.folded)
        // Never swallow or invent a whole word ("Lumiora 2" is not "Lumiora"), nor a number the term does not have.
        let shortest = cores.map { fold($0).count }.min() ?? 0
        guard d < shortest || cores.count == 1 else { return false }
        if !term.folded.contains(where: \.isNumber), cores.contains(where: { fold($0).contains(where: \.isNumber) }) { return false }
        let samePhonetics = !term.key.isEmpty && phoneticKey(joined) == term.key
        if cores.count == 1 {
            // One word: never a word of the language ("format" stays, even near "Forma").
            guard length >= 4, joined.count >= 3, !isCommonWord(cores[0].lowercased()) else { return false }
            return d <= (length >= 8 ? 2 : 1) || (samePhonetics && d <= max(2, length / 3))
        }
        // Several words heard for one name ("image magic" → ImageMagick): only long names, and close.
        guard length >= 6 else { return false }
        return d <= (length >= 10 ? 2 : 1) || (samePhonetics && d <= length / 4)
    }

    /// Splits a word into its leading spaces and punctuation, its letters, and its trailing punctuation.
    static func core(_ text: String) -> (lead: String, core: String, trail: String) {
        let chars = Array(text)
        var a = 0, b = chars.count
        while a < b, !(chars[a].isLetter || chars[a].isNumber) { a += 1 }
        while b > a, !(chars[b - 1].isLetter || chars[b - 1].isNumber) { b -= 1 }
        return (String(chars[..<a]), String(chars[a..<b]), String(chars[b...]))
    }

    /// Lower case, no accents, letters and digits only.
    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }

    /// Levenshtein distance on characters.
    static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var previous = row[0]
            row[0] = i
            for j in 1...y.count {
                let saved = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (x[i - 1] == y[j - 1] ? 0 : 1))
                previous = saved
            }
        }
        return row[y.count]
    }

    /// A rough sound key for French and English spellings: the first letter, then the consonants, with common
    /// equivalent spellings merged (ph = f, c/k/q = k, z = s…) and doubled letters collapsed.
    static func phoneticKey(_ s: String) -> String {
        var t = fold(s)
        guard !t.isEmpty else { return "" }
        for (a, b) in [("ph", "f"), ("ck", "k"), ("qu", "k"), ("gh", "g"), ("sch", "s"), ("sh", "s"), ("ch", "s"),
                       ("th", "t"), ("x", "ks"), ("q", "k"), ("z", "s"), ("w", "v"), ("y", "i")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        var out = ""
        let chars = Array(t)
        for (i, c) in chars.enumerated() {
            var c = c
            if c == "c" { c = i + 1 < chars.count && "eiy".contains(chars[i + 1]) ? "s" : "k" }
            if c == "h" { continue }
            if i > 0, "aeiou".contains(c) { continue }
            if out.last == c { continue }
            out.append(c)
        }
        return out
    }
}

// MARK: - whisper.cpp (« Haute qualité »)

enum WhisperCLI {
    /// The model offered for « Haute qualité », as published by whisper.cpp (Hugging Face `ggerganov/whisper.cpp`).
    static let modelFile = "ggml-large-v3-turbo-q5_0.bin"
    static let modelURL = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"
    static let modelSHA256 = "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
    static let modelBytes: Int64 = 574_041_195
    /// Silero voice activity detection (keeps whisper from inventing text over silence and music).
    static let vadFile = "ggml-silero-v5.1.2.bin"
    static let vadURL = "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin"
    static let vadSHA256 = "29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf"
    static let vadBytes: Int64 = 885_098

    /// Arguments of `whisper-cli` for one 16 kHz mono WAV. Writes `<outputBase>.json` (full JSON: segments and tokens
    /// with their times) and prints its progress on stderr.
    static func arguments(model: String, audio: String, outputBase: String, language: String, terms: [String],
                          vadModel: String?, threads: Int) -> [String] {
        var a = ["-m", model, "-f", audio, "-l", language == TranscriptionLanguages.auto ? "auto" : language,
                 "-t", "\(max(1, threads))", "-ojf", "-of", outputBase, "-pp"]
        if !terms.isEmpty { a += ["--prompt", terms.joined(separator: ", ") + "."] }
        if let vadModel { a += ["--vad", "-vm", vadModel] }
        return a
    }

    /// `whisper_print_progress_callback: progress =  45%` → 0.45.
    static func progress(_ line: String) -> Double? {
        guard let r = line.range(of: #"progress\s*=\s*(\d+)\s*%"#, options: .regularExpression) else { return nil }
        let digits = line[r].filter(\.isNumber)
        return Int(digits).map { min(1, Double($0) / 100) }
    }

    struct Transcript: Equatable {
        var language: String?
        var words: [CaptionWord]
    }

    /// Languages written without spaces between words: there, each token is a word of its own (subtitles can then be
    /// cut anywhere), not a piece of the word before it.
    static let unspacedLanguages: Set<String> = ["zh", "yue", "ja", "th", "lo", "km", "my", "bo"]

    /// Reads the full JSON (`-ojf`): words come from the tokens (a token starting with a space starts a word; in
    /// `unspacedLanguages`, every token does), timed by the tokens' offsets kept inside their segment, or spread over
    /// their segment when the tokens have none. Special tokens (`[_BEG_]`, `[_TT_150]`…) are dropped. `language`: the
    /// one asked for, used when the JSON does not say.
    static func parse(_ data: Data, language hint: String? = nil) throws -> Transcript {
        struct Offsets: Decodable { let from: Int; let to: Int }
        struct Token: Decodable { let text: String; let offsets: Offsets? }
        struct Segment: Decodable { let offsets: Offsets; let text: String; let tokens: [Token]? }
        struct Result: Decodable { let language: String? }
        struct Root: Decodable { let result: Result?; let transcription: [Segment] }
        // whisper.cpp writes the raw bytes of each token: a character cut between two tokens is invalid UTF-8 in both.
        // Those bytes are kept (as private-use characters) and put back together before the text is read.
        let root = try JSONDecoder().decode(Root.self, from: RawBytes.protect(data))
        let language = root.result?.language ?? hint
        let spaced = !unspacedLanguages.contains(language ?? "")
        var words: [CaptionWord] = []
        for seg in root.transcription {
            let s0 = Double(seg.offsets.from) / 1000, s1 = Double(seg.offsets.to) / 1000
            let tokens = (seg.tokens ?? []).filter { !($0.text.hasPrefix("[_") && $0.text.hasSuffix("]")) }
            if !tokens.isEmpty, tokens.allSatisfy({ $0.offsets != nil }) {
                let times = fit(tokens.map { (Double($0.offsets!.from) / 1000, Double($0.offsets!.to) / 1000) }, into: s0, s1)
                let pieces = zip(tokens, times).map { Piece(bytes: RawBytes.restore($0.text), start: $1.0, end: $1.1) }
                words += merge(pieces, spaced: spaced)
            } else {
                // No token times: spread the segment's words (characters, without spaces) over its duration, by length.
                let text = String(decoding: RawBytes.restore(seg.text), as: UTF8.self)
                let pieces = spaced ? text.split(separator: " ", omittingEmptySubsequences: true).map { " " + $0 }
                    : characters(text)
                let total = max(1, pieces.reduce(0) { $0 + $1.count })
                var t = s0
                for p in pieces {
                    let d = (s1 - s0) * Double(p.count) / Double(total)
                    words.append(CaptionWord(text: String(p), start: t, end: t + d))
                    t += d
                }
            }
        }
        return Transcript(language: language, words: words)
    }

    /// Token times kept inside their segment `[s0, s1]`. With the voice detector (`--vad`), whisper.cpp puts the
    /// segments back on the file's timeline; tokens left on the shortened sound (silences removed) would be early.
    /// Such tokens are moved to start with their segment, or scaled into it when they span more than it. Times
    /// already inside (within 50 ms) are only clamped to the segment.
    static func fit(_ times: [(Double, Double)], into s0: Double, _ s1: Double) -> [(Double, Double)] {
        guard s1 > s0, let lo = times.map(\.0).min(), let hi = times.map(\.1).max() else { return times }
        let tolerance = 0.05
        func clamp(_ t: Double) -> Double { min(s1, max(s0, t)) }
        if lo >= s0 - tolerance && hi <= s1 + tolerance {
            return times.map { (clamp($0.0), clamp($0.1)) }
        }
        let span = hi - lo, room = s1 - s0
        if span <= room + tolerance {
            let shift = s0 - lo
            return times.map { (clamp($0.0 + shift), clamp($0.1 + shift)) }
        }
        let scale = room / span
        return times.map { (clamp(s0 + ($0.0 - lo) * scale), clamp(s0 + ($0.1 - lo) * scale)) }
    }

    struct Piece: Equatable {
        var bytes: [UInt8]
        var start: Double
        var end: Double
    }

    /// Tokens → words. First the bytes of a character cut between tokens are put back together; then a piece that
    /// does not start with a space continues the word before it (in a language without spaces, only a piece of a
    /// Latin word or a number does).
    static func merge(_ pieces: [Piece], spaced: Bool) -> [CaptionWord] {
        var whole: [Piece] = []
        for p in pieces where !p.bytes.isEmpty {
            if let last = whole.last, RawBytes.endsInsideCharacter(last.bytes) || RawBytes.isContinuation(p.bytes[0]) {
                whole[whole.count - 1].bytes += p.bytes
                whole[whole.count - 1].end = max(last.end, p.end)
            } else {
                whole.append(p)
            }
        }
        var out: [CaptionWord] = []
        for p in whole {
            let text = String(decoding: p.bytes, as: UTF8.self)
            let continues: Bool
            if let last = out.last?.text.last, let first = text.first, first != " " {
                continues = spaced || (isLatin(last) && isLatin(first))
            } else {
                continues = false
            }
            if continues {
                out[out.count - 1].text += text
                out[out.count - 1].end = max(out[out.count - 1].end, p.end)
            } else {
                out.append(CaptionWord(text: text, start: p.start, end: max(p.start, p.end)))
            }
        }
        return out
    }

    private static func isLatin(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }

    /// A text without spaces cut into characters, runs of Latin letters and digits kept together.
    private static func characters(_ text: String) -> [String] {
        var out: [String] = []
        for c in text where !c.isWhitespace {
            if let last = out.last?.last, isLatin(last), isLatin(c) { out[out.count - 1].append(c) } else { out.append(String(c)) }
        }
        return out
    }
}

/// Bytes that are not valid UTF-8, carried through `JSONDecoder` as private-use characters (U+10FF80 to U+10FFFF,
/// one per byte) and turned back into bytes afterwards.
enum RawBytes {
    private static let base: UInt32 = 0x10FF00

    /// `data` with each byte that is not part of a valid UTF-8 character replaced by its private-use character.
    static func protect(_ data: Data) -> Data {
        let bytes = Array(data)
        var out = Data()
        out.reserveCapacity(bytes.count)
        var parser = Unicode.UTF8.ForwardParser()
        var iterator = bytes.makeIterator()
        var position = 0
        while true {
            switch parser.parseScalar(from: &iterator) {
            case .valid(let encoded):
                out.append(contentsOf: encoded)
                position += encoded.count
            case .error(let length):
                for b in bytes[position..<(position + length)] {
                    out.append(contentsOf: Array(String(Unicode.Scalar(base + UInt32(b))!).utf8))
                }
                position += length
            case .emptyInput:
                return out
            }
        }
    }

    /// The bytes of a decoded text, private-use characters turned back into the bytes they stand for.
    static func restore(_ text: String) -> [UInt8] {
        var out: [UInt8] = []
        for scalar in text.unicodeScalars {
            if scalar.value >= base + 0x80, scalar.value <= base + 0xFF {
                out.append(UInt8(scalar.value - base))
            } else {
                out.append(contentsOf: Array(String(scalar).utf8))
            }
        }
        return out
    }

    static func isContinuation(_ b: UInt8) -> Bool { b & 0xC0 == 0x80 }

    /// The bytes end in the middle of a character (its first bytes only).
    static func endsInsideCharacter(_ bytes: [UInt8]) -> Bool {
        guard let lead = bytes.lastIndex(where: { !isContinuation($0) }) else { return false }
        let b = bytes[lead]
        let length = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
        return bytes.count - lead < length
    }
}
