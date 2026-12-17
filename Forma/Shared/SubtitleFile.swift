import Foundation

// Subtitle files given to ffmpeg (a file chosen for a video, the sidecar movie.srt, a transcript of Forma). Pure parts
// (Foundation only): reading any encoding, keeping a trimmed or faster part of SRT/VTT cues, escaping a path for a
// filter. MediaEngine writes the result as a UTF-8 copy under a plain name in a temporary folder, so the user's path
// never goes into ffmpeg's filter and accented lines are never dropped.

enum SubtitleFile {
    /// The text of a subtitle file, whatever its encoding: UTF-8 (with or without BOM), UTF-16 or UTF-32 with a BOM;
    /// otherwise the most plausible of Foundation's guess and the usual legacy encodings, Windows-1252 (Western
    /// Europe) first. Never fails: Latin-1 reads every byte.
    static func decode(_ data: Data) -> (text: String, encoding: String.Encoding) {
        let boms: [([UInt8], String.Encoding)] = [
            ([0xEF, 0xBB, 0xBF], .utf8),
            ([0xFF, 0xFE, 0x00, 0x00], .utf32LittleEndian), ([0x00, 0x00, 0xFE, 0xFF], .utf32BigEndian),
            ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian),
        ]
        for (bom, encoding) in boms where data.starts(with: bom) {
            if let s = String(data: data.dropFirst(bom.count), encoding: encoding) { return (s, encoding) }
        }
        if let s = String(data: data, encoding: .utf8) { return (s, .utf8) }

        // Foundation's guess (it reads Japanese, Greek…), checked against the legacy Western, Central European,
        // Cyrillic and Greek code pages: on short texts it mistakes French "cœur" for Polish "cśur".
        var candidates: [String.Encoding] = []
        for suggested in [[String.Encoding.windowsCP1252], []] {
            var converted: NSString?
            var lossy: ObjCBool = false
            var options: [StringEncodingDetectionOptionsKey: Any] = [.allowLossyKey: false]
            if !suggested.isEmpty { options[.suggestedEncodingsKey] = suggested.map { NSNumber(value: $0.rawValue) } }
            let raw = NSString.stringEncoding(for: data, encodingOptions: options, convertedString: &converted,
                                              usedLossyConversion: &lossy)
            let guess = String.Encoding(rawValue: raw)
            if raw != 0, !lossy.boolValue, guess != .macOSRoman { candidates.append(guess) }
        }
        candidates += [.windowsCP1252, .windowsCP1250, .windowsCP1251, .windowsCP1253]
        let lineBreaks = data.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        var best: (text: String, encoding: String.Encoding, penalty: Int)?
        for encoding in candidates {
            // The decoding must keep the file's structure (an ASCII-compatible encoding): same number of lines.
            guard let text = String(data: data, encoding: encoding),
                  text.unicodeScalars.reduce(0, { $0 + ($1 == "\n" ? 1 : 0) }) == lineBreaks else { continue }
            let p = implausibility(text)
            if best == nil || p < best!.penalty { best = (text, encoding, p) }
            if p == 0 { break }
        }
        if let best { return (best.text, best.encoding) }
        if let s = String(data: data, encoding: .windowsCP1252) { return (s, .windowsCP1252) }
        return (String(data: data, encoding: .isoLatin1) ?? "", .isoLatin1)
    }

    /// How unlikely a decoding is: a symbol inside a word ("Za¿ó³æ", Polish read as Western), or a word of three or
    /// more accented Latin letters and nothing else ("Ïðèâåò", Russian read as Western).
    static func implausibility(_ text: String) -> Int {
        let fine = Set("’‘“”«»–—…·•€")
        var penalty = 0
        let chars = Array(text)
        var run = 0, runAllAccented = true
        func endWord() {
            if run >= 3 && runAllAccented { penalty += run }
            run = 0
            runAllAccented = true
        }
        for (i, c) in chars.enumerated() {
            if c.isLetter {
                run += 1
                if c.isASCII || !isLatin(c) { runAllAccented = false }
                continue
            }
            endWord()
            if !c.isASCII, !c.isNumber, !c.isWhitespace, !fine.contains(c), i > 0, i + 1 < chars.count,
               chars[i - 1].isLetter, chars[i + 1].isLetter {
                penalty += 2
            }
        }
        endWord()
        return penalty
    }

    private static func isLatin(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x00C0...0x024F).contains(v)
    }

    // MARK: Trim and speed

    /// Keeps the cues of an SRT or WebVTT text that fall in `[start, end)` of the source, moved so that `start` is 0,
    /// then divided by `speed` — the timeline of a video trimmed with `-ss`/`-to` and sped up with `setpts=PTS/speed`.
    /// A cue that straddles a bound is cut to it. Identifiers, styling and text lines are kept as they are; SRT cues
    /// are numbered again from 1.
    static func retime(_ text: String, vtt: Bool, start: Double = 0, end: Double? = nil, speed: Double = 1) -> String {
        let speed = speed > 0 && speed.isFinite ? speed : 1
        let start = max(0, start.isFinite ? start : 0)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var blocks: [[String]] = []
        var current: [String] = []
        for line in normalized.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty { blocks.append(current); current = [] }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { blocks.append(current) }

        var out: [[String]] = []
        var number = 0
        for var block in blocks {
            guard let t = block.firstIndex(where: { $0.contains("-->") }), let times = timing(block[t]) else {
                // Not a cue: the WEBVTT header, NOTE, STYLE and REGION blocks stay; stray SRT text is dropped.
                if vtt { out.append(block) }
                continue
            }
            if times.end <= start { continue }
            if let end, times.start >= end { continue }
            let a = (max(times.start, start) - start) / speed
            let b = (min(times.end, end ?? times.end) - start) / speed
            block[t] = CaptionWriter.timestamp(a, vtt: vtt) + " --> " + CaptionWriter.timestamp(max(a, b), vtt: vtt) + times.rest
            if !vtt {
                number += 1
                if t > 0, Int(block[t - 1].trimmingCharacters(in: .whitespaces)) != nil {
                    block[t - 1] = "\(number)"
                } else if t == 0 {
                    block.insert("\(number)", at: 0)
                }
            }
            out.append(block)
        }
        return out.map { $0.joined(separator: "\n") }.joined(separator: "\n\n") + "\n"
    }

    /// The times of a cue line ("00:00:01,000 --> 00:00:02,500 align:start"), and what follows them.
    private static func timing(_ line: String) -> (start: Double, end: Double, rest: String)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2, let a = CaptionReader.seconds(parts[0]) else { return nil }
        let after = parts[1].trimmingCharacters(in: .whitespaces)
        let endText = after.prefix { !$0.isWhitespace }
        guard let b = CaptionReader.seconds(String(endText)) else { return nil }
        let rest = after.dropFirst(endText.count)
        return (a, b, rest.isEmpty ? "" : " " + rest.trimmingCharacters(in: .whitespaces))
    }

    /// The video is trimmed or sped up, so a subtitle track must follow.
    static func needsRetiming(start: Double?, end: Double?, speed: Double) -> Bool {
        (start ?? 0) > 0 || end != nil || speed != 1
    }

    // MARK: ffmpeg

    /// `value` as an option value inside an ffmpeg filter graph (`subtitles=filename=<value>`): escaped once for the
    /// option (`\` `'` `:`), then once for the graph (`\` `'` `[` `]` `,` `;`).
    static func filterValue(_ value: String) -> String {
        func escape(_ s: String, _ special: String) -> String {
            s.reduce(into: "") { r, c in
                if special.contains(c) { r.append("\\") }
                r.append(c)
            }
        }
        return escape(escape(value, "\\':"), "\\'[],;")
    }

    /// A plain name for the copy given to ffmpeg: "subtitles.srt", keeping the kind of file.
    static func copyName(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        return "subtitles." + (["srt", "vtt", "ass", "ssa"].contains(ext) ? ext : "srt")
    }

    // MARK: Font of burned subtitles

    /// A font for burning `text` into the picture when it is Chinese, Japanese or Korean, nil otherwise (libass's own
    /// choice). For a character its font lacks, libass takes the font macOS prefers for that script, and the one it
    /// prefers for Chinese (PingFang) is out of its reach: every Chinese character came out as a box.
    static func burnFont(for text: String) -> String? {
        var han = false, kana = false, hangul = false
        for scalar in text.unicodeScalars where scalar.value >= 0x1100 {
            switch scalar.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: kana = true
            case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7A3: hangul = true
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: han = true
            default: break
            }
        }
        if kana { return "Hiragino Sans" }               // Japanese (its kanji included)
        if hangul { return "Apple SD Gothic Neo" }       // Korean
        return han ? "Hiragino Sans GB" : nil            // Chinese, simplified and traditional
    }
}
