import Foundation
import Testing

private func video(_ codec: String = "h264", _ w: Int = 1920, _ h: Int = 1080, fps: String = "30/1",
                   audio: String? = "aac", rate: Int = 48000, channels: Int = 2, duration: Double = 10) -> MediaInfo {
    var m = MediaInfo()
    m.videoCodec = codec; m.width = w; m.height = h; m.frameRate = fps; m.pixelFormat = "yuv420p"
    m.audioCodec = audio; m.sampleRate = audio == nil ? 0 : rate; m.channels = audio == nil ? 0 : channels
    m.duration = duration; m.videoDuration = duration
    return m
}

private func sound(_ codec: String = "mp3", rate: Int = 44100, channels: Int = 2, duration: Double = 8, title: String? = nil) -> MediaInfo {
    var m = MediaInfo()
    m.audioCodec = codec; m.sampleRate = rate; m.channels = channels; m.duration = duration; m.audioDuration = duration
    if let title { m.tags["title"] = title }
    return m
}

@Suite("Audio et vidéo · copie sans perte ou ré-encodage")
struct ConcatPlannerTests {
    @Test func identicalClipsAreCopied() {
        #expect(ConcatPlanner.video([video(), video(), video()], outputExt: "mp4") == .copy)
        #expect(ConcatPlanner.video([video("hevc"), video("hevc")], outputExt: "mov") == .copy)
        // 29.97 written two ways is the same rate.
        #expect(ConcatPlanner.video([video(fps: "30000/1001"), video(fps: "2997/100")], outputExt: "mp4") == .copy)
        // All silent is fine too.
        #expect(ConcatPlanner.video([video(audio: nil), video(audio: nil)], outputExt: "mp4") == .copy)
    }

    @Test func differencesForceAReencodeAndSayWhy() {
        func reason(_ p: ConcatPath) -> String? { if case .reencode(let r) = p { r } else { nil } }
        let size = ConcatPlanner.video([video(), video("h264", 1280, 720)], outputExt: "mp4")
        #expect(reason(size)?.contains("1280 × 720") == true)
        #expect(reason(ConcatPlanner.video([video(), video(fps: "25/1")], outputExt: "mp4"))?.contains("cadences") == true)
        #expect(reason(ConcatPlanner.video([video(), video("hevc")], outputExt: "mp4"))?.contains("HEVC") == true)
        #expect(reason(ConcatPlanner.video([video(), video(audio: nil)], outputExt: "mp4"))?.contains("silence") == true)
        #expect(reason(ConcatPlanner.video([video(), video(rate: 44100)], outputExt: "mp4"))?.contains("44,1 kHz") == true)
        var rotated = video(); rotated.rotation = 90
        #expect(!ConcatPlanner.video([video(), rotated], outputExt: "mp4").isCopy)
    }

    @Test func theContainerMustTakeTheCodec() {
        #expect(!ConcatPlanner.video([video(), video()], outputExt: "webm").isCopy)
        #expect(ConcatPlanner.video([video("vp9", audio: "opus"), video("vp9", audio: "opus")], outputExt: "webm") == .copy)
        #expect(ConcatPlanner.video([video(), video()], outputExt: "mkv") == .copy)
    }

    @Test func audioCopyNeedsSameCodecRateAndChannels() {
        #expect(ConcatPlanner.audio([sound(), sound(), sound()], outputExt: "mp3") == .copy)
        #expect(!ConcatPlanner.audio([sound(), sound(rate: 48000)], outputExt: "mp3").isCopy)
        #expect(!ConcatPlanner.audio([sound(), sound(channels: 1)], outputExt: "mp3").isCopy)
        #expect(!ConcatPlanner.audio([sound(), sound("aac")], outputExt: "mp3").isCopy)
        // MP3 cannot go into an M4B without being encoded; AAC can.
        #expect(!ConcatPlanner.audio([sound(), sound()], outputExt: "m4b").isCopy)
        #expect(ConcatPlanner.audio([sound("aac"), sound("aac")], outputExt: "m4b") == .copy)
        #expect(ConcatPlanner.audio([sound("pcm_s16le"), sound("pcm_s16le")], outputExt: "wav") == .copy)
        #expect(!ConcatPlanner.audio([sound("pcm_s16le"), sound("pcm_s16le")], outputExt: "aiff").isCopy)
    }
}

@Suite("Audio et vidéo · chapitres ffmetadata")
struct FFMetadataTests {
    @Test func specialCharactersAreEscaped() {
        #expect(FFMetadata.escape("a=b; c#d\\e") == "a\\=b\\; c\\#d\\\\e")
        #expect(FFMetadata.escape("ligne 1\nligne 2") == "ligne 1 ligne 2")
        #expect(FFMetadata.escape("Épilogue : la suite") == "Épilogue : la suite")
    }

    @Test func documentListsTagsThenChaptersInMilliseconds() {
        let doc = FFMetadata.document(tags: [("title", "Mon livre"), ("artist", ""), ("album", "A=B")],
                                      chapters: [MediaChapter(start: 0, end: 8.0006, title: "Un"),
                                                 MediaChapter(start: 8.0006, end: 16, title: "Deux; #2")])
        #expect(doc == """
        ;FFMETADATA1
        title=Mon livre
        album=A\\=B
        [CHAPTER]
        TIMEBASE=1/1000
        START=0
        END=8001
        title=Un
        [CHAPTER]
        TIMEBASE=1/1000
        START=8001
        END=16000
        title=Deux\\; \\#2

        """)
    }

    @Test func oneChapterPerFileBackToBack() {
        let c = FFMetadata.chapters(durations: [8, 12.5, 3], titles: ["a", "b", "c"])
        #expect(c.map(\.start) == [0, 8, 20.5])
        #expect(c.map(\.end) == [8, 20.5, 23.5])
        #expect(c.map(\.title) == ["a", "b", "c"])
    }

    @Test func chapterTitleFromTagsElseFileName() {
        #expect(FFMetadata.chapterTitle(tags: ["title": "  Partie 1 "], fileName: "x.mp3") == "Partie 1")
        #expect(FFMetadata.chapterTitle(tags: ["title": ""], fileName: "02 - Le départ.m4a") == "02 - Le départ")
        #expect(FFMetadata.chapterTitle(tags: [:], fileName: "sans-extension") == "sans-extension")
    }
}

@Suite("Audio et vidéo · noms des chapitres")
struct ChapterNamingTests {
    @Test func bookNumberTitle() {
        #expect(ToolNaming.chapter(book: "Livre", number: 1, count: 12, title: "Introduction") == "Livre - 01 - Introduction")
        #expect(ToolNaming.chapter(book: "Livre", number: 7, count: 120, title: "Sept") == "Livre - 007 - Sept")
        #expect(ToolNaming.chapter(book: "Livre", number: 3, count: 4, title: nil) == "Livre - 03 - Chapitre 3")
        #expect(ToolNaming.chapter(book: "Livre", number: 3, count: 4, title: "  ") == "Livre - 03 - Chapitre 3")
    }

    @Test func forbiddenCharactersAreReplaced() {
        #expect(ToolNaming.chapter(book: "Livre", number: 2, count: 4, title: "Chapitre un : le départ") == "Livre - 02 - Chapitre un - le départ")
        #expect(ToolNaming.chapter(book: "Livre", number: 3, count: 4, title: "Le retour / épilogue?") == "Livre - 03 - Le retour - épilogue")
        #expect(ToolNaming.fileSafe("a\\b|c*d\"e<f>g") == "a-b-cdefg")
        #expect(ToolNaming.fileSafe("..caché.  ") == "caché")
        #expect(ToolNaming.fileSafe("deux\nlignes\tet  espaces") == "deux lignes et espaces")
        #expect(ToolNaming.fileSafe("famille 👨‍👩‍👧") == "famille 👨‍👩‍👧")
        let long = ToolNaming.chapter(book: "B", number: 1, count: 1, title: String(repeating: "x", count: 400))
        #expect(long.count <= 140)
    }

    @Test func truncationCountsDecomposedBytesAndKeepsCharactersWhole() {
        // « é » is 2 bytes composed but 3 as the file system gets it (e + accent).
        #expect(ToolNaming.fileNameBytes("é") == 3)
        #expect(ToolNaming.fileNameBytes("e\u{301}") == 3)
        #expect(ToolNaming.fileNameBytes("😀") == 4)
        let accents = String(repeating: "é", count: 200)
        let cutAccents = ToolNaming.truncated(accents, toBytes: 255)
        #expect(cutAccents == String(repeating: "é", count: 85))
        #expect(ToolNaming.fileNameBytes(cutAccents) == 255)
        // An emoji is never split, even one made of several (a family is 18 bytes).
        #expect(ToolNaming.truncated(String(repeating: "😀", count: 100), toBytes: 255) == String(repeating: "😀", count: 63))
        let family = "👨‍👩‍👧"
        #expect(ToolNaming.fileNameBytes(family) == 18)
        #expect(ToolNaming.truncated(String(repeating: family, count: 5), toBytes: 40) == family + family)
        #expect(ToolNaming.truncated("ab😀", toBytes: 5) == "ab")
        // A cut name does not end on a space, a dot or a dash.
        #expect(ToolNaming.truncated("Livre - 01 - Titre", toBytes: 13) == "Livre - 01")
    }

    @Test func nameExactlyAtTheLimitIsKept() {
        let exact = String(repeating: "a", count: 253) + "é"     // 253 + 3 = 256 decomposed… one over
        #expect(ToolNaming.fileNameBytes(exact) == 256)
        #expect(ToolNaming.truncated(exact, toBytes: 255) == String(repeating: "a", count: 253))
        let fits = String(repeating: "a", count: 252) + "é"      // exactly 255
        #expect(ToolNaming.truncated(fits, toBytes: 255) == fits)
        // The chapter name, its collision number and its extension: exactly 255 bytes stays as it is.
        let budget = ToolNaming.baseNameBudget(ext: "m4a")
        #expect(budget == 255 - 5 - 4)
        let book = String(repeating: "b", count: budget - " - 01 - T".utf8.count)
        let atLimit = ToolNaming.chapter(book: book, number: 1, count: 2, title: "T", maxBytes: budget)
        #expect(atLimit == book + " - 01 - T")
        #expect(ToolNaming.fileNameBytes(atLimit + " 9999.m4a") == 255)
        // One byte over: the end goes, the number and the title stay.
        #expect(ToolNaming.chapter(book: book + "b", number: 1, count: 2, title: "T", maxBytes: budget) == book + " - 01 - T")
        // The watched folder's prefix and suffix take their share (« pré- » is 6 bytes decomposed).
        #expect(ToolNaming.baseNameBudget(ext: "m4a", around: "pré-") == budget - 6)
    }

    @Test func longChapterNamesFitAFileNameAndKeepTheirNumber() throws {
        let book = String(repeating: "Les Misérables ", count: 12)          // 180 characters, accents
        let title = "Chapitre 😀 où l'on découvre " + String(repeating: "日本語の", count: 30)
        let budget = ToolNaming.baseNameBudget(ext: "m4b", around: "pré-" + "-fin")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("forma-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for n in [1, 12] {
            let name = ToolNaming.chapter(book: book, number: n, count: 12, title: title, maxBytes: budget)
            #expect(ToolNaming.fileNameBytes(name) <= budget)
            #expect(name.contains(n == 1 ? " - 01 - " : " - 12 - "))
            #expect(name.hasPrefix("Les Misérables"))
            #expect(name.components(separatedBy: " - ").last?.hasPrefix("Chapitre 😀 où") == true)
            // The real file system takes it, with everything that goes around it.
            let file = folder.appendingPathComponent("pré-" + name + "-fin 9999.m4b")
            #expect(FileManager.default.createFile(atPath: file.path, contents: Data()))
        }
        // Without truncation the same name is refused.
        let whole = "pré-" + ToolNaming.chapter(book: book, number: 1, count: 12, title: title) + "-fin.m4b"
        #expect(!FileManager.default.createFile(atPath: folder.appendingPathComponent(whole).path, contents: Data()))
    }

    @Test func outputNames() {
        let clip = URL(fileURLWithPath: "/tmp/vacances.mov")
        #expect(ToolNaming.combinedVideo(first: clip) == "vacances (combiné)")
        #expect(ToolNaming.mergedAudio(first: URL(fileURLWithPath: "/tmp/part1.mp3")) == "part1 (fusionné)")
        #expect(ToolNaming.slideshow(first: URL(fileURLWithPath: "/tmp/IMG_0001.HEIC")) == "IMG_0001 (diaporama)")
        #expect(AudioOutputFormat.keep.ext(for: "M4B") == "m4b")
        #expect(AudioOutputFormat.mp3.ext(for: "m4b") == "mp3")
    }
}

@Suite("Diaporama · géométrie et filtres")
struct SlideshowGeometryTests {
    let frame = CGSize(width: 1920, height: 1080)

    @Test func canvasFromRatioAndResolution() {
        #expect(SlideshowGeometry.canvas(ratio: (16, 9), resolution: .p1080, largest: .zero, marginPercent: 0) == frame)
        #expect(SlideshowGeometry.canvas(ratio: (9, 16), resolution: .p720, largest: .zero, marginPercent: 0) == CGSize(width: 720, height: 1280))
        #expect(SlideshowGeometry.canvas(ratio: (4, 3), resolution: .p1080, largest: .zero, marginPercent: 0) == CGSize(width: 1440, height: 1080))
        #expect(SlideshowGeometry.canvas(ratio: (16, 9), resolution: .p2160, largest: .zero, marginPercent: 0) == CGSize(width: 3840, height: 2160))
        // A very wide custom ratio at 4K is capped for the encoder.
        let wide = SlideshowGeometry.canvas(ratio: (21, 9), resolution: .p2160, largest: .zero, marginPercent: 0)
        #expect(wide.width <= 4096 && wide.width * wide.height <= 3840 * 2160)
    }

    @Test func matchLargestKeepsTheLargestAtItsOwnSize() {
        // A 1080 × 1920 recording, square frame, 10 % margin: the frame grows so the recording stays 1920 px tall.
        let c = SlideshowGeometry.canvas(ratio: (1, 1), resolution: .matchLargest, largest: CGSize(width: 1080, height: 1920), marginPercent: 10)
        #expect(c == CGSize(width: 2400, height: 2400))
        let p = SlideshowGeometry.placement(media: CGSize(width: 1080, height: 1920), canvas: c, fit: .fit, marginPercent: 10)
        #expect(p.visibleH == 1920 && p.visibleW == 1080)
    }

    @Test func autoAspectFollowsMostInputs() {
        let tall = CGSize(width: 3024, height: 4032), wide = CGSize(width: 4032, height: 3024)
        #expect(SlideshowGeometry.ratio(.auto, customW: 0, customH: 0, sizes: [tall, tall, wide]) == (9, 16))
        #expect(SlideshowGeometry.ratio(.auto, customW: 0, customH: 0, sizes: [tall, wide]) == (16, 9))
        #expect(SlideshowGeometry.ratio(.custom, customW: 5, customH: 4, sizes: []) == (5, 4))
    }

    @Test func fitShowsEverythingCentred() {
        let p = SlideshowGeometry.placement(media: CGSize(width: 3024, height: 4032), canvas: frame, fit: .fit, marginPercent: 0)
        #expect(p == SlideshowPlacement(scaleW: 810, scaleH: 1080, visibleW: 810, visibleH: 1080, x: 554, y: 0))
        #expect(!p.isCropped)
        // Small images are scaled up too.
        let small = SlideshowGeometry.placement(media: CGSize(width: 640, height: 360), canvas: frame, fit: .fit, marginPercent: 0)
        #expect(small.visibleW == 1920 && small.visibleH == 1080)
    }

    @Test func fillCoversAndCuts() {
        let p = SlideshowGeometry.placement(media: CGSize(width: 3024, height: 4032), canvas: frame, fit: .fill, marginPercent: 0)
        #expect(p.visibleW == 1920 && p.visibleH == 1080 && p.x == 0 && p.y == 0)
        #expect(p.scaleW == 1920 && p.scaleH == 2560)
        #expect(p.isCropped)
    }

    @Test func marginInsetsEveryEdge() {
        // 10 % leaves the picture at 80 % of the frame.
        let p = SlideshowGeometry.placement(media: CGSize(width: 1920, height: 1080), canvas: frame, fit: .fit, marginPercent: 10)
        #expect(p.visibleW == 1536 && p.visibleH == 864 && p.x == 192 && p.y == 108)
        let f = SlideshowGeometry.placement(media: CGSize(width: 1000, height: 1000), canvas: frame, fit: .fill, marginPercent: 10)
        #expect(f.visibleW == 1536 && f.visibleH == 864 && f.x == 192 && f.y == 108)
        // Out of range values are clamped (0–40).
        let clamped = SlideshowGeometry.placement(media: CGSize(width: 1920, height: 1080), canvas: frame, fit: .fit, marginPercent: 90)
        #expect(clamped.visibleW == 384)
    }

    @Test func cornerRadiusIsAShareOfTheShortSide() {
        let p = SlideshowPlacement(scaleW: 1600, scaleH: 900, visibleW: 1600, visibleH: 900, x: 160, y: 90)
        #expect(SlideshowGeometry.cornerRadius(percent: 10, placement: p) == 90)
        #expect(SlideshowGeometry.cornerRadius(percent: 50, placement: p) == 450)
        #expect(SlideshowGeometry.cornerRadius(percent: 80, placement: p) == 450)
    }

    @Test func clipFilterChain() {
        let p = SlideshowPlacement(scaleW: 1920, scaleH: 2560, visibleW: 1920, visibleH: 1080, x: 0, y: 0)
        let plain = SlideshowGeometry.clipVideoFilter(input: 2, placement: p, canvas: frame, background: "0x000000",
                                                      overlayInput: nil, duration: 4.5, label: "v1")
        #expect(plain == "[2:v]setpts=PTS-STARTPTS,scale=1920:2560:flags=lanczos,crop=1920:1080,setsar=1,fps=30,"
                + "pad=1920:1080:0:0:color=0x000000,format=yuv420p,tpad=stop_mode=clone:stop_duration=1,trim=duration=4.500,setpts=PTS-STARTPTS[v1]")
        let rounded = SlideshowGeometry.clipVideoFilter(input: 2, placement: p, canvas: frame, background: "0x000000",
                                                        overlayInput: 3, duration: 4.5, label: "v1")
        #expect(rounded.contains("[v1b];[v1b][3:v]overlay=0:0:format=auto,format=yuv420p"))
        #expect(SlideshowGeometry.stillsVideoFilter(input: 0, secondsPerImage: 3, duration: 9, label: "v0")
                .hasSuffix("fps=30,tpad=stop_mode=clone:stop_duration=4.000,trim=duration=9.000,setpts=PTS-STARTPTS[v0]"))
        #expect(SlideshowGeometry.clipAudioFilter(input: 2, duration: 4, label: "a1").hasSuffix("apad,atrim=duration=4.000,asetpts=PTS-STARTPTS[a1]"))
        #expect(SlideshowGeometry.silence(duration: 9, label: "a0") == "aevalsrc=0:c=stereo:s=48000:d=9.000,aformat=sample_fmts=fltp:channel_layouts=stereo[a0]")
    }

    @Test func withoutDeviceTheLayoutIsThePlacement() {
        let l = SlideshowGeometry.layout(media: CGSize(width: 3024, height: 4032), canvas: frame, fit: .fit, marginPercent: 0,
                                         cornerPercent: 10, device: .none)
        #expect(l.picture == SlideshowGeometry.placement(media: CGSize(width: 3024, height: 4032), canvas: frame, fit: .fit, marginPercent: 0))
        #expect(l.screen == SlideshowRect(x: 554, y: 0, w: 810, h: 1080))
        #expect(l.screenRadius == 81)
        #expect(l.body == nil && l.needsOverlay)
        let square = SlideshowGeometry.layout(media: frame, canvas: frame, fit: .fit, marginPercent: 0, cornerPercent: 0, device: .none)
        #expect(!square.needsOverlay)
    }

    @Test func phoneHoldsThePictureOnItsScreen() {
        let l = SlideshowGeometry.layout(media: CGSize(width: 1170, height: 2532), canvas: frame, fit: .fill, marginPercent: 0,
                                         cornerPercent: 30, device: .phone)
        let body = try! #require(l.body)
        // Upright, inside the frame with the minimum margin (5 % of 1080 = 54 px), centred.
        #expect(!l.landscape)
        #expect(body.y >= 54 && body.y + body.h <= 1080 - 54 + 2)
        #expect(abs((body.x + body.w / 2) - 960) <= 2)
        // Screen inset by the bezel on every side, 9 × 19.5.
        #expect(l.screen.x == body.x + Int(l.bezel) && l.screen.y == body.y + Int(l.bezel))
        #expect(l.screen.w == body.w - 2 * Int(l.bezel) && l.screen.h == body.h - 2 * Int(l.bezel))
        #expect(abs(Double(l.screen.h) / Double(l.screen.w) - 19.5 / 9) < 0.03)
        // Fill covers the screen; the device's corners replace the corner setting.
        #expect(l.picture.visibleW == l.screen.w && l.picture.visibleH == l.screen.h)
        #expect(l.picture.x == l.screen.x && l.picture.y == l.screen.y)
        #expect(abs(l.screenRadius - 0.14 * Double(l.screen.w)) < 0.01)
        #expect(l.bodyRadius == l.screenRadius + l.bezel)
        // All even, for 4:2:0 video.
        #expect([l.screen.x, l.screen.y, l.screen.w, l.screen.h, l.picture.visibleW, l.picture.visibleH].allSatisfy { $0 % 2 == 0 })
    }

    @Test func widePictureLaysThePhoneDown() {
        let l = SlideshowGeometry.layout(media: CGSize(width: 4032, height: 3024), canvas: frame, fit: .fit, marginPercent: 10,
                                         cornerPercent: 0, device: .phone)
        #expect(l.landscape)
        #expect(l.screen.w > l.screen.h)
        // Fit: the whole 4:3 picture, as tall as the screen, centred on it.
        #expect(l.picture.visibleH == l.screen.h && l.picture.visibleW < l.screen.w)
        #expect(abs((l.picture.x + l.picture.visibleW / 2) - (l.screen.x + l.screen.w / 2)) <= 2)
        let body = try! #require(l.body)
        #expect(body.x >= 192 && body.x + body.w <= 1920 - 192 + 2)
    }

    @Test func colorsAndTrims() {
        #expect(HexColor.ffmpeg("#FCF6ED") == "0xFCF6ED")
        #expect(HexColor.normalized("#abc") == "#AABBCC")
        #expect(HexColor.parse("#12345") == nil)
        #expect(MediaTrim.parse("1.5:9") == MediaTrim(start: 1.5, end: 9))
        #expect(MediaTrim.parse("2:2.05") == nil)
        #expect(MediaTrim.parse("x:3") == nil)
        #expect(MediaTrim(start: 2, end: 30).clamped(to: 10) == MediaTrim(start: 2, end: 10))
        #expect(MediaTrim(start: 12, end: 30).clamped(to: 10) == nil)
    }
}
