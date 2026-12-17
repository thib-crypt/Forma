import Foundation
import Testing

@Suite("Sous-titres · encodage du fichier")
struct SubtitleEncodingTests {
    private let cue = "1\r\n00:00:00,500 --> 00:00:03,000\r\n"

    @Test func utf8WithOrWithoutBOM() {
        let text = cue + "L'été arrive, déjà !\r\n"
        #expect(SubtitleFile.decode(Data(text.utf8)).text == text)
        let withBOM = SubtitleFile.decode(Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8))
        #expect(withBOM.text == text && withBOM.encoding == .utf8)
    }

    @Test func utf16WithBOM() throws {
        let text = cue + "Ça marche, « vraiment » ?\r\n"
        let le = try #require(text.data(using: .utf16LittleEndian))
        let be = try #require(text.data(using: .utf16BigEndian))
        #expect(SubtitleFile.decode(Data([0xFF, 0xFE]) + le).text == text)
        #expect(SubtitleFile.decode(Data([0xFE, 0xFF]) + be).text == text)
    }

    /// French subtitles from the web are often in Windows-1252: "œ" and "’" exist only there, and Foundation alone
    /// reads "cœur" as Polish "cśur".
    @Test func westernSubtitles() throws {
        for text in [cue + "L'été arrive, déjà !\r\n",
                     cue + "De tout cœur, ma sœur. C’est « très » bien, mon frère…\r\n",
                     cue + "Grüße aus München, schön!\r\n",
                     cue + "¿Qué tal, señor? ¡Mañana!\r\n"] {
            let data = try #require(text.data(using: .windowsCP1252))
            #expect(SubtitleFile.decode(data).text == text)
        }
        let latin1 = try #require((cue + "Fenêtre où l'on était.\r\n").data(using: .isoLatin1))
        #expect(SubtitleFile.decode(latin1).text == cue + "Fenêtre où l'on était.\r\n")
    }

    @Test func otherLegacyEncodings() throws {
        let cases: [(String, String.Encoding)] = [
            (cue + "Zażółć gęślą jaźń, dzień dobry.\r\n", .windowsCP1250),
            (cue + "Příliš žluťoučký kůň úpěl ďábelské ódy.\r\n", .windowsCP1250),
            (cue + "Привет, как дела? Хорошо.\r\n", .windowsCP1251),
            (cue + "Καλημέρα, τι κάνεις;\r\n", .windowsCP1253),
        ]
        for (text, encoding) in cases {
            let data = try #require(text.data(using: encoding))
            #expect(SubtitleFile.decode(data).text == text)
        }
    }

    @Test func anyBytesGiveText() {
        let data = Data((0...255).map(UInt8.init)) + Data("\n-->\n".utf8)
        #expect(!SubtitleFile.decode(data).text.isEmpty)
    }

    @Test func implausibleReadings() {
        #expect(SubtitleFile.implausibility("L’été, très bien. Ça va ?") == 0)
        #expect(SubtitleFile.implausibility("Za¿ó³æ gêœl¹") > 0)          // Polish read as Western
        #expect(SubtitleFile.implausibility("Ïðèâåò, êàê äåëà?") > 0)      // Russian read as Western
        #expect(SubtitleFile.implausibility("Привет, как дела?") == 0)
    }
}

@Suite("Sous-titres · découpe et vitesse d'une piste")
struct SubtitleRetimeTests {
    private let srt = "1\n00:00:01,000 --> 00:00:02,000\nCue one\n\n2\n00:00:05,000 --> 00:00:06,000\nCue five\n"

    @Test func trimKeepsWhatIsInsideAndShiftsIt() {
        // Réglages › Vidéo › Découper, 3 to 8 s: "Cue one" is gone, "Cue five" comes 3 s earlier.
        #expect(SubtitleFile.retime(srt, vtt: false, start: 3, end: 8) == "1\n00:00:02,000 --> 00:00:03,000\nCue five\n")
    }

    @Test func speedDividesTheTimes() {
        #expect(SubtitleFile.retime(srt, vtt: false, speed: 2)
                == "1\n00:00:00,500 --> 00:00:01,000\nCue one\n\n2\n00:00:02,500 --> 00:00:03,000\nCue five\n")
        // Trim first, then speed: the order of ffmpeg (-ss before -i, then setpts=PTS/speed).
        #expect(SubtitleFile.retime(srt, vtt: false, start: 1, speed: 2)
                == "1\n00:00:00,000 --> 00:00:00,500\nCue one\n\n2\n00:00:02,000 --> 00:00:02,500\nCue five\n")
    }

    @Test func cuesAcrossABoundAreCut() {
        let text = "1\n00:00:02,500 --> 00:00:03,500\nAcross the start\n\n2\n00:00:07,500 --> 00:00:08,500\nAcross the end\n\n3\n00:00:09,000 --> 00:00:10,000\nAfter\n"
        #expect(SubtitleFile.retime(text, vtt: false, start: 3, end: 8)
                == "1\n00:00:00,000 --> 00:00:00,500\nAcross the start\n\n2\n00:00:04,500 --> 00:00:05,000\nAcross the end\n")
    }

    @Test func textLinesAndTagsStayAsTheyAre() {
        let text = "7\r\n00:00:04,000 --> 00:00:05,000 X1:10 X2:20\r\n<i>Deux</i>\r\n{\\an8}lignes\r\n"
        #expect(SubtitleFile.retime(text, vtt: false, start: 1)
                == "1\n00:00:03,000 --> 00:00:04,000 X1:10 X2:20\n<i>Deux</i>\n{\\an8}lignes\n")
    }

    @Test func webVTTKeepsHeaderNotesIdentifiersAndSettings() {
        let vtt = "WEBVTT\n\nNOTE made by hand\n\nintro\n00:01.000 --> 00:02.000 align:start line:0\n<b>Hi</b> & bye\n\n00:00:10.000 --> 00:00:11.000\nGone\n"
        #expect(SubtitleFile.retime(vtt, vtt: true, start: 0.5, end: 5)
                == "WEBVTT\n\nNOTE made by hand\n\nintro\n00:00:00.500 --> 00:00:01.500 align:start line:0\n<b>Hi</b> & bye\n")
    }

    @Test func nothingToDoWithoutTrimOrSpeed() {
        #expect(!SubtitleFile.needsRetiming(start: nil, end: nil, speed: 1))
        #expect(!SubtitleFile.needsRetiming(start: 0, end: nil, speed: 1))
        #expect(SubtitleFile.needsRetiming(start: 3, end: nil, speed: 1))
        #expect(SubtitleFile.needsRetiming(start: nil, end: 8, speed: 1))
        #expect(SubtitleFile.needsRetiming(start: nil, end: nil, speed: 1.5))
        #expect(SubtitleFile.retime(srt, vtt: false) == srt)
    }
}

@Suite("Sous-titres · chemin donné à ffmpeg")
struct SubtitleFilterPathTests {
    @Test func escapedForTheOptionThenForTheGraph() {
        #expect(SubtitleFile.filterValue("/tmp/subtitles.srt") == "/tmp/subtitles.srt")
        #expect(SubtitleFile.filterValue("/Vidéos/L'été.srt") == #"/Vidéos/L\\\'été.srt"#)
        #expect(SubtitleFile.filterValue("/x/c:d/y.srt") == #"/x/c\\:d/y.srt"#)
        #expect(SubtitleFile.filterValue("/x/a=b/x.srt") == "/x/a=b/x.srt")      // safe once the key is named
        #expect(SubtitleFile.filterValue("/w[x],y;z.srt") == #"/w\[x\]\,y\;z.srt"#)
        #expect(SubtitleFile.filterValue(#"/back\slash.srt"#) == #"/back\\\\slash.srt"#)
    }

    @Test func plainNameForTheCopy() {
        #expect(SubtitleFile.copyName(for: URL(fileURLWithPath: "/a/L'été.SRT")) == "subtitles.srt")
        #expect(SubtitleFile.copyName(for: URL(fileURLWithPath: "/a/film.fr.vtt")) == "subtitles.vtt")
        #expect(SubtitleFile.copyName(for: URL(fileURLWithPath: "/a/style.ass")) == "subtitles.ass")
        #expect(SubtitleFile.copyName(for: URL(fileURLWithPath: "/a/odd.sub")) == "subtitles.srt")
    }
}

@Suite("Sous-titres · police des sous-titres incrustés")
struct SubtitleBurnFontTests {
    @Test func chineseJapaneseAndKoreanGetAFontLibassCanLoad() {
        #expect(SubtitleFile.burnFont(for: "1\n00:00:00,000 --> 00:00:01,000\n大家好。今天我们来谈谈字幕\n") == "Hiragino Sans GB")
        #expect(SubtitleFile.burnFont(for: "臺灣繁體中文字幕") == "Hiragino Sans GB")
        #expect(SubtitleFile.burnFont(for: "今日は字幕の話です。") == "Hiragino Sans")
        #expect(SubtitleFile.burnFont(for: "カタカナ") == "Hiragino Sans")
        #expect(SubtitleFile.burnFont(for: "안녕하세요, 韓國語") == "Apple SD Gothic Neo")
    }

    @Test func otherScriptsKeepLibassChoice() {
        #expect(SubtitleFile.burnFont(for: "L'été arrive, déjà ! «\u{00A0}Ça\u{00A0}» — fin…") == nil)
        #expect(SubtitleFile.burnFont(for: "Привет नमस्ते مرحبا") == nil)
        #expect(SubtitleFile.burnFont(for: "") == nil)
    }
}
