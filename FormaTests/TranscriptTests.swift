import Foundation
import Testing

/// Words with times, one every 0.4 s, from a sentence ("Bonjour à tous." → " Bonjour", " à", " tous.").
private func timed(_ text: String, from start: Double = 0, step: Double = 0.4) -> [CaptionWord] {
    var t = start
    return text.split(separator: " ").map { w in
        defer { t += step }
        return CaptionWord(text: " " + w, start: t, end: t + step * 0.8)
    }
}

@Suite("Transcrire · fichiers SRT et VTT")
struct CaptionWriterTests {
    @Test func timestamps() {
        #expect(CaptionWriter.timestamp(0, vtt: false) == "00:00:00,000")
        #expect(CaptionWriter.timestamp(3661.5, vtt: false) == "01:01:01,500")
        #expect(CaptionWriter.timestamp(3661.5, vtt: true) == "01:01:01.500")
        #expect(CaptionWriter.timestamp(59.9996, vtt: false) == "00:01:00,000")
        #expect(CaptionWriter.timestamp(-2, vtt: true) == "00:00:00.000")
    }

    @Test func srtIsNumberedAndSeparated() {
        let cues = [CaptionCue(start: 1, end: 2.5, text: "Bonjour"), CaptionCue(start: 3, end: 4, text: "Ligne 1\nLigne 2")]
        // Lines are laid out again when written: two short lines become one.
        #expect(CaptionWriter.srt(cues) == "1\n00:00:01,000 --> 00:00:02,500\nBonjour\n\n2\n00:00:03,000 --> 00:00:04,000\nLigne 1 Ligne 2\n")
    }

    @Test func vttHasHeaderAndEscapes() {
        let out = CaptionWriter.vtt([CaptionCue(start: 0, end: 1, text: "A & B <i>")])
        #expect(out.hasPrefix("WEBVTT\n\n"))
        #expect(out.contains("00:00:00.000 --> 00:00:01.000\nA &amp; B &lt;i&gt;"))
    }

    @Test func arrowsCannotBreakATiming() {
        #expect(!CaptionWriter.srtText("a --> b").contains("-->"))
        #expect(!CaptionWriter.vttText("a --> b").contains("-->"))
    }

    @Test func plainTextMakesParagraphsOnLongPauses() {
        let words = timed("Premier paragraphe ici.") + timed("Deuxième paragraphe.", from: 10)
        #expect(CaptionWriter.text(words) == "Premier paragraphe ici.\n\nDeuxième paragraphe.\n")
    }

    @Test func noSpeechIsDetected() {
        #expect(!CaptionWriter.hasSpeech([]))
        #expect(!CaptionWriter.hasSpeech([CaptionWord(text: " [Musique]", start: 0, end: 1), CaptionWord(text: " ♪", start: 1, end: 2)]))
        #expect(CaptionWriter.hasSpeech(timed("Bonjour")))
    }

    @Test func readsSubtitlesBack() {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\n<i>Bonjour</i> &amp; bienvenue\n\n2\n00:00:02,500 --> 00:00:04,000\nà tous.\n"
        let cues = CaptionReader.cues(srt)
        #expect(cues == [CaptionCue(start: 1, end: 2, text: "Bonjour & bienvenue"), CaptionCue(start: 2.5, end: 4, text: "à tous.")])
        let vtt = "WEBVTT\n\n00:01.000 --> 00:02.000 align:start\nSalut\n"
        #expect(CaptionReader.cues(vtt) == [CaptionCue(start: 1, end: 2, text: "Salut")])
        #expect(CaptionWriter.text(CaptionReader.words(cues)) == "Bonjour & bienvenue à tous.\n")
    }
}

@Suite("Transcrire · découpage en sous-titres")
struct CaptionSegmenterTests {
    private let long = """
    La voix humaine est l'instrument que nous jouons tous. C'est peut-être le son le plus puissant du monde, \
    le seul qui puisse déclencher une guerre ou dire je t'aime, et pourtant beaucoup de gens ont l'impression \
    qu'on ne les écoute pas quand ils parlent, alors pourquoi donc et comment parler avec force pour changer le monde.
    """

    @Test func cuesStayWithinTheLimits() {
        let cues = CaptionSegmenter.cues(timed(long))
        #expect(cues.count > 4)
        for c in cues {
            #expect(c.text.replacingOccurrences(of: "\n", with: " ").count <= 84)
            #expect(c.end - c.start <= 6.0001)
            #expect(CaptionSegmenter.lines(c.text).split(separator: "\n").allSatisfy { $0.count <= 42 + 12 })
        }
        for (a, b) in zip(cues, cues.dropFirst()) { #expect(a.end <= b.start) }
    }

    @Test func aSentenceEndClosesTheCue() {
        let cues = CaptionSegmenter.cues(timed(long))
        #expect(cues[0].text.replacingOccurrences(of: "\n", with: " ") == "La voix humaine est l'instrument que nous jouons tous.")
    }

    @Test func aPauseStartsANewCue() {
        let cues = CaptionSegmenter.cues(timed("Un deux") + timed("trois quatre", from: 5))
        #expect(cues.map(\.text) == ["Un deux", "trois quatre"])
    }

    @Test func shortCuesAreStretchedWithoutOverlap() throws {
        let cues = CaptionSegmenter.cues([CaptionWord(text: " Oui.", start: 1, end: 1.1), CaptionWord(text: " Non.", start: 2.5, end: 2.6)])
        try #require(cues.count == 2)
        #expect(cues[0].end <= cues[1].start)
        #expect(cues[1].end - cues[1].start >= 0.799)
    }

    @Test func twoBalancedLines() {
        let s = CaptionSegmenter.lines("C'est peut-être le son le plus puissant du monde, probablement.")
        let parts = s.split(separator: "\n")
        #expect(parts.count == 2)
        #expect(abs(parts[0].count - parts[1].count) < 15)
        #expect(CaptionSegmenter.lines("Court.") == "Court.")
    }

    @Test func fragmentsWithoutTimeJoinTheWordBefore() {
        let words = CaptionSegmenter.words(from: [(" Bonjour", 0, 0.5), (",", nil, nil), (" toi", 0.6, 0.9)])
        #expect(words.map(\.text) == [" Bonjour,", " toi"])
    }
}

@Suite("Transcrire · noms et termes")
struct TermCorrectorTests {
    private func run(_ text: String, _ terms: [String], common: Set<String> = []) -> String {
        let r = TermCorrector.correct(timed(text), terms: terms) { common.contains($0.lowercased()) }
        return r.words.map(\.text).joined().trimmingCharacters(in: .whitespaces)
    }

    @Test func termsAreSplitOnCommasAndLines() {
        #expect(TermCorrector.terms(from: "Forma, PDFKit ;vtracer\nJulian Treasure, forma") == ["Forma", "PDFKit", "vtracer", "Julian Treasure"])
    }

    @Test func splitWordsAreJoined() {
        #expect(run("on lance V tracer sur l'image", ["vtracer"]) == "on lance vtracer sur l'image")
        #expect(run("avec PDF kit.", ["PDFKit"]) == "avec PDFKit.")
    }

    @Test func nearWordsAreReplaced() {
        #expect(run("bienvenue dans Lumiara aujourd'hui", ["Lumiora"]) == "bienvenue dans Lumiora aujourd'hui")
        #expect(run("merci Julien Tresure pour", ["Julian Treasure"]) == "merci Julian Treasure pour")
    }

    @Test func numbersAndCommonWordsStay() {
        #expect(run("la version Lumiora 2, sortie hier", ["Lumiora"]) == "la version Lumiora 2, sortie hier")
        #expect(run("le format de sortie", ["Forma"], common: ["format"]) == "le format de sortie")
        #expect(run("un chat noir", ["Chaton"]) == "un chat noir")
    }

    @Test func countsReplacements() {
        let r = TermCorrector.correct(timed("V tracer puis V tracer"), terms: ["vtracer"])
        #expect(r.replacements == 2)
    }

    @Test func distanceAndFolding() {
        #expect(TermCorrector.distance("kitten", "sitting") == 3)
        #expect(TermCorrector.fold("Éléphant") == "elephant")
    }
}

@Suite("Transcrire · options et whisper.cpp")
struct TranscribeOptionTests {
    @Test func languagesAndModelsFromTheCLI() {
        #expect(TranscriptionLanguages.normalize("auto") == "auto")
        #expect(TranscriptionLanguages.normalize("FR-fr") == "fr")
        #expect(TranscriptionLanguages.normalize("français") == "fr")
        #expect(TranscriptionLanguages.normalize("English") == "en")
        #expect(TranscriptionLanguages.normalize("xx") == nil)
        #expect(TranscriptionLanguages.codes.count >= 99)
        #expect(TranscriptionLanguages.name("de") == "Allemand")
        #expect(TranscriptionModelKind(cli: "rapide") == .fast)
        #expect(TranscriptionModelKind(cli: "hq") == .highQuality)
        #expect(TranscriptionModelKind(cli: "nope") == nil)
    }

    @Test func whisperArguments() {
        let a = WhisperCLI.arguments(model: "/m.bin", audio: "/a.wav", outputBase: "/out", language: "auto",
                                     terms: ["Forma", "PDFKit"], vadModel: "/vad.bin", threads: 6)
        #expect(a == ["-m", "/m.bin", "-f", "/a.wav", "-l", "auto", "-t", "6", "-ojf", "-of", "/out", "-pp",
                      "--prompt", "Forma, PDFKit.", "--vad", "-vm", "/vad.bin"])
        let b = WhisperCLI.arguments(model: "/m.bin", audio: "/a.wav", outputBase: "/out", language: "fr", terms: [], vadModel: nil, threads: 0)
        #expect(b == ["-m", "/m.bin", "-f", "/a.wav", "-l", "fr", "-t", "1", "-ojf", "-of", "/out", "-pp"])
    }

    @Test func whisperProgress() {
        #expect(WhisperCLI.progress("whisper_print_progress_callback: progress =  45%") == 0.45)
        #expect(WhisperCLI.progress("whisper_full_with_state: auto-detected language: fr") == nil)
    }

    @Test func whisperFullJSON() throws {
        let json = """
        {"result":{"language":"fr"},"transcription":[
          {"timestamps":{"from":"00:00:00,000","to":"00:00:02,000"},"offsets":{"from":0,"to":2000},"text":" Bonjour à tous.",
           "tokens":[{"text":"[_BEG_]","offsets":{"from":0,"to":0},"id":50364,"p":0.9},
                     {"text":" Bon","offsets":{"from":0,"to":400},"id":1,"p":0.9},
                     {"text":"jour","offsets":{"from":400,"to":800},"id":2,"p":0.9},
                     {"text":" à","offsets":{"from":900,"to":1000},"id":3,"p":0.9},
                     {"text":" tous","offsets":{"from":1000,"to":1500},"id":4,"p":0.9},
                     {"text":".","offsets":{"from":1500,"to":1600},"id":5,"p":0.9},
                     {"text":"[_TT_100]","offsets":{"from":2000,"to":2000},"id":50464,"p":0.9}]},
          {"timestamps":{"from":"00:00:03,000","to":"00:00:05,000"},"offsets":{"from":3000,"to":5000},"text":" Deux mots"}
        ]}
        """
        let t = try WhisperCLI.parse(Data(json.utf8))
        #expect(t.language == "fr")
        #expect(t.words.map(\.text) == [" Bonjour", " à", " tous.", " Deux", " mots"])
        #expect(t.words[0].start == 0 && t.words[0].end == 0.8)
        #expect(t.words[3].start == 3 && t.words[4].end == 5)
    }

    @Test func invalidUTF8IsReadAnyway() throws {
        var data = Data(#"{"transcription":[{"offsets":{"from":0,"to":1000},"text":" caf"#.utf8)
        data.append(0xC3)   // a character cut between two tokens
        data.append(Data(#""}]}"#.utf8))
        let t = try WhisperCLI.parse(data)
        #expect(t.words.count == 1)
    }
}
