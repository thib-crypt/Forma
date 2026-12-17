import Foundation
import Testing

@Suite("Transcrire · « Haute qualité », octets et écritures sans espaces")
struct WhisperTokensTests {
    /// A whisper.cpp `-ojf` document; tokens given as raw bytes (whisper writes each token's own bytes).
    private func json(language: String?, segments: [(from: Int, to: Int, text: String, tokens: [([UInt8], Int, Int)])]) -> Data {
        var d = Data()
        func s(_ str: String) { d.append(contentsOf: Array(str.utf8)) }
        s("{")
        if let language { s("\"result\":{\"language\":\"\(language)\"},") }
        s("\"transcription\":[")
        for (n, seg) in segments.enumerated() {
            if n > 0 { s(",") }
            s("{\"offsets\":{\"from\":\(seg.from),\"to\":\(seg.to)},\"text\":\"\(seg.text)\",\"tokens\":[")
            s("{\"text\":\"[_BEG_]\",\"offsets\":{\"from\":\(seg.from),\"to\":\(seg.from)}}")
            for t in seg.tokens {
                s(",{\"text\":\"")
                d.append(contentsOf: t.0)
                s("\",\"offsets\":{\"from\":\(t.1),\"to\":\(t.2)}}")
            }
            s("]}")
        }
        s("]}")
        return d
    }

    private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    @Test func aCharacterCutBetweenTokensIsWholeAgain() throws {
        // « 你 » is E4 BD A0: whisper writes E4 BD in one token, A0 in the next.
        let data = json(language: "zh", segments: [(0, 2000, "你好世界", [([0xE4, 0xBD], 0, 300), ([0xA0], 300, 500),
                                                                       (bytes("好"), 500, 1000), (bytes("世界"), 1000, 2000)])])
        let t = try WhisperCLI.parse(data)
        #expect(t.words.map(\.text) == ["你", "好", "世界"])
        #expect(t.words[0].start == 0 && t.words[0].end == 0.5)
        #expect(CaptionWriter.render(.txt, words: t.words) == "你好世界\n")

        // Inside a word of a language with spaces (Hindi): one word, nothing lost.
        let word = bytes(" नमस्ते")
        let hindi = json(language: "hi", segments: [(0, 1000, " नमस्ते", [(Array(word[0..<5]), 0, 500), (Array(word[5...]), 500, 1000)])])
        #expect(try WhisperCLI.parse(hindi).words.map(\.text) == [" नमस्ते"])
    }

    @Test func noReplacementCharacterEver() throws {
        let text = "我们今天谈谈字幕"
        let all = bytes(text)
        // Cut every 2 bytes: almost every character is split.
        let tokens = stride(from: 0, to: all.count, by: 2).map { i in (Array(all[i..<min(i + 2, all.count)]), i * 100, i * 100 + 200) }
        let t = try WhisperCLI.parse(json(language: "zh", segments: [(0, all.count * 100 + 200, text, tokens)]))
        let joined = t.words.map(\.text).joined()
        #expect(joined == text)
        #expect(!joined.contains("\u{FFFD}"))
    }

    @Test func everyTokenIsAWordWithoutSpaces() throws {
        let pieces = ["大家", "好", "。", "今天", "我们", "来", "谈谈", "字幕", "，", "以及", "如何", "把", "它们", "烧", "录", "到",
                      "视频", "里", "。", "这是", "一个", "简单", "的", "测试", "，", "我们", "会", "继续", "说", "几", "句", "话",
                      "，", "让", "它", "足够", "长", "。"]
        let tokens = pieces.enumerated().map { (bytes($1), $0 * 400, $0 * 400 + 400) }
        let t = try WhisperCLI.parse(json(language: "zh", segments: [(0, pieces.count * 400, pieces.joined(), tokens)]))
        #expect(t.words.count == pieces.count)
        let cues = CaptionSegmenter.cues(t.words)
        #expect(cues.count >= 3)
        for c in cues {
            #expect(c.end - c.start <= 6.01)
            #expect(CaptionSegmenter.width(c.text) <= 84)
        }
        // Each subtitle on two lines of at most 42 columns (21 Chinese characters).
        let srt = CaptionWriter.render(.srt, words: t.words)
        for line in srt.split(separator: "\n") where !line.contains("-->") && Int(line) == nil {
            #expect(CaptionSegmenter.width(line) <= 44)
        }
    }

    @Test func latinWordsInsideStayWhole() throws {
        let tokens: [([UInt8], Int, Int)] = [(bytes("我们用"), 0, 500), (bytes("Py"), 500, 700), (bytes("thon"), 700, 900),
                                             (bytes("写"), 900, 1200), (bytes(" Swift"), 1200, 1500)]
        let t = try WhisperCLI.parse(json(language: "zh", segments: [(0, 1500, "我们用Python写 Swift", tokens)]))
        #expect(t.words.map(\.text) == ["我们用", "Python", "写", " Swift"])
    }

    @Test func languageAskedForWhenTheJSONDoesNotSay() throws {
        let tokens: [([UInt8], Int, Int)] = [(bytes("こんにちは"), 0, 800), (bytes("世界"), 800, 1500)]
        let data = json(language: nil, segments: [(0, 1500, "こんにちは世界", tokens)])
        #expect(try WhisperCLI.parse(data).words.count == 1)                     // read as a spaced language
        let ja = try WhisperCLI.parse(data, language: "ja")
        #expect(ja.words.map(\.text) == ["こんにちは", "世界"])
        #expect(ja.language == "ja")
    }

    @Test func tokenTimesStayInTheirSegment() {
        // Already inside (whisper without the voice detector): unchanged, a small overshoot clamped.
        let inside = [(1.0, 1.4), (1.4, 2.0), (2.0, 2.53)]
        let kept = WhisperCLI.fit(inside, into: 1.0, 2.5)
        #expect(kept.map(\.0) == [1.0, 1.4, 2.0])
        #expect(kept.map(\.1) == [1.4, 2.0, 2.5])
        // On the shortened sound (silences removed by --vad): moved to start with the segment.
        let early = WhisperCLI.fit([(3.0, 3.5), (3.5, 4.0)], into: 13.0, 14.2)
        #expect(early.map(\.0) == [13.0, 13.5])
        #expect(early.map(\.1) == [13.5, 14.0])
        // Wider than their segment: scaled into it.
        let wide = WhisperCLI.fit([(0.0, 2.0), (2.0, 4.0)], into: 10.0, 12.0)
        #expect(wide.map(\.0) == [10.0, 11.0])
        #expect(wide.map(\.1) == [11.0, 12.0])
    }

    @Test func parsedWordsFollowTheSegments() throws {
        // Second segment's tokens still on the shortened timeline.
        let data = json(language: "en", segments: [
            (0, 1000, " Hello there", [(bytes(" Hello"), 0, 500), (bytes(" there"), 500, 1000)]),
            (11000, 12000, " Again", [(bytes(" Again"), 1000, 2000)]),
        ])
        let t = try WhisperCLI.parse(data)
        #expect(t.words.map(\.text) == [" Hello", " there", " Again"])
        #expect(t.words[2].start == 11 && t.words[2].end == 12)
    }

    @Test func rawBytesRoundTrip() {
        let valid = Data("{\"text\":\" déjà vu 你好\"}".utf8)
        #expect(RawBytes.protect(valid) == valid)
        var broken = Data("\"".utf8)
        broken.append(contentsOf: [0xE4, 0xBD])
        broken.append(contentsOf: Array("\"".utf8))
        let protected = RawBytes.protect(broken)
        #expect(String(data: protected, encoding: .utf8) != nil)
        let text = String(decoding: protected, as: UTF8.self)
        #expect(RawBytes.restore(text) == Array(broken))
        #expect(RawBytes.endsInsideCharacter([0xE4, 0xBD]))
        #expect(!RawBytes.endsInsideCharacter(bytes("你")))
        #expect(!RawBytes.endsInsideCharacter(bytes(" abc")))
    }
}

@Suite("Transcrire · lignes des sous-titres sans espaces")
struct CaptionLinesTests {
    @Test func widthCountsFullWidthCharactersTwice() {
        #expect(CaptionSegmenter.width("Bonjour") == 7)
        #expect(CaptionSegmenter.width("日本語") == 6)
        #expect(CaptionSegmenter.width("한국어 ok") == 9)
    }

    @Test func textWithoutSpacesIsCutBetweenCharacters() {
        let text = "今日は字幕の話をします。それを動画に焼き付ける方法です"
        let parts = CaptionSegmenter.lines(text).split(separator: "\n")
        #expect(parts.map(String.init) == ["今日は字幕の話をします。", "それを動画に焼き付ける方法です"])   // after the punctuation
        // No punctuation near the middle: at the middle, both lines within 42 columns.
        let long = "皆さんこんにちは。今日は字幕とそれを動画に焼き付ける方法について"
        let halves = CaptionSegmenter.lines(long).split(separator: "\n")
        #expect(halves.count == 2 && halves.joined() == long)
        for p in halves { #expect(CaptionSegmenter.width(p) <= 42) }
    }

    @Test func punctuationNeverOpensTheSecondLine() {
        let text = String(repeating: "字", count: 22) + "，" + String(repeating: "幕", count: 21)
        let parts = CaptionSegmenter.lines(text).split(separator: "\n")
        #expect(parts.count == 2)
        #expect(!(parts[1].first.map { "，。、".contains($0) } ?? false))
    }

    @Test func shortTextStaysOnOneLine() {
        #expect(CaptionSegmenter.lines("今日は字幕の話です。") == "今日は字幕の話です。")
        // Latin text: same as before (characters = columns).
        let latin = "C'est peut-être le son le plus puissant du monde, probablement."
        #expect(CaptionSegmenter.lines(latin) == "C'est peut-être le son le plus\npuissant du monde, probablement.")
    }
}
