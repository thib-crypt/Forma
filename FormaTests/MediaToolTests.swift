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

@Suite("Audio et vidéo · critères de la copie sans perte")
struct ConcatCriteriaTests {
    func reason(_ p: ConcatPath) -> String? { if case .reencode(let r) = p { r } else { nil } }

    /// A clip as one camera writes them: all the details a copy depends on.
    func camera(_ codec: String = "hevc", setup: String = "SHA256:aa", timeBase: String = "1/600", profile: String = "Main",
                hdr: Bool = false, sar: String? = nil) -> MediaInfo {
        var m = video(codec)
        m.videoSetup = setup; m.videoTimeBase = timeBase; m.videoProfile = profile; m.pixelAspect = sar
        m.colorPrimaries = hdr ? "bt2020" : "bt709"; m.colorTransfer = hdr ? "arib-std-b67" : "bt709"
        m.colorSpace = hdr ? "bt2020nc" : "bt709"; m.colorRange = "tv"
        if hdr { m.pixelFormat = "yuv420p10le" }
        m.audioProfile = "LC"; m.sampleFormat = "fltp"; m.audioTimeBase = "1/48000"; m.audioSetup = "SHA256:11"
        return m
    }

    @Test func clipsOfTheSameCameraAreStillCopied() {
        #expect(ConcatPlanner.video([camera(), camera(), camera()], outputExt: "mov") == .copy)
        // HDR clips of the same iPhone too: nothing to convert when nothing is encoded.
        #expect(ConcatPlanner.video([camera(hdr: true), camera(hdr: true)], outputExt: "mov") == .copy)
        #expect(ConcatPlanner.video([camera(sar: "4:3"), camera(sar: "4:3")], outputExt: "mp4") == .copy)
    }

    @Test func aDifferentTimeBaseIsEncodedAgain() {
        // An iPhone clip (600) and the same kind of clip passed through ffmpeg (15360).
        let r = reason(ConcatPlanner.video([camera(timeBase: "1/600"), camera(timeBase: "1/15360")], outputExt: "mp4"))
        #expect(r == "bases de temps différentes (1/600 et 1/15360)")
    }

    @Test func anotherEncoderIsEncodedAgain() {
        // Two HEVC of 1280 × 720 at 30 im/s from two encoders: the container would keep only the first's VPS/SPS/PPS.
        let r = reason(ConcatPlanner.video([camera(setup: "SHA256:aa"), camera(setup: "SHA256:bb")], outputExt: "mp4"))
        #expect(r?.contains("réglages d'encodage différents") == true)
        #expect(reason(ConcatPlanner.video([camera(profile: "Main"), camera(profile: "Main 10")], outputExt: "mp4"))?.contains("profils différents") == true)
    }

    @Test func pixelShapeAndColoursMatter() {
        #expect(reason(ConcatPlanner.video([camera(sar: "4:3"), camera()], outputExt: "mp4")) == "pixels de formes différentes (pixels 4:3 et carrés)")
        #expect(reason(ConcatPlanner.video([camera(), camera(hdr: true)], outputExt: "mov")) == "vidéos SDR et HDR mélangées")
        var bt601 = camera(); bt601.colorSpace = "smpte170m"; bt601.colorPrimaries = "smpte170m"
        #expect(reason(ConcatPlanner.video([camera(), bt601], outputExt: "mov"))?.hasPrefix("couleurs différentes (BT.709") == true)
        var untaggedRange = camera(); untaggedRange.colorRange = nil
        #expect(reason(ConcatPlanner.video([camera(), untaggedRange], outputExt: "mov")) == "étiquettes de couleur différentes")
    }

    @Test func theSoundOfClipsFollowsTheSameRules() {
        var he = camera(); he.audioProfile = "HE-AAC"
        #expect(reason(ConcatPlanner.video([camera(), he], outputExt: "mp4"))?.contains("profils audio différents (LC et HE-AAC)") == true)
        var other = camera(); other.audioSetup = "SHA256:22"
        #expect(reason(ConcatPlanner.video([camera(), other], outputExt: "mp4"))?.contains("son différents") == true)
    }

    func audio(_ codec: String, bits: Int = 0, format: String? = nil, profile: String? = nil, setup: String? = nil,
               timeBase: String? = nil) -> MediaInfo {
        var m = sound(codec, rate: 44100)
        m.bitsPerSample = bits; m.sampleFormat = format; m.audioProfile = profile; m.audioSetup = setup; m.audioTimeBase = timeBase
        return m
    }

    @Test func flacIsNeverCopied() {
        // Even two files cut from the same album: the header would keep the first one's length and signature.
        let flac = audio("flac", bits: 16, format: "s16", setup: "SHA256:aa", timeBase: "1/44100")
        #expect(reason(ConcatPlanner.audio([flac, flac], outputExt: "flac")) == ConcatPlanner.flacReason)
        #expect(!ConcatPlanner.audio([flac, flac], outputExt: "mka").isCopy)
    }

    @Test func depthProfileAndSetupOfTheSound() {
        let alac16 = audio("alac", bits: 16, format: "s16p", setup: "SHA256:16")
        let alac24 = audio("alac", bits: 24, format: "s32p", setup: "SHA256:24")
        #expect(reason(ConcatPlanner.audio([alac16, alac24], outputExt: "m4a")) == "profondeurs différentes (16 et 24 bits)")
        let lc = audio("aac", format: "fltp", profile: "LC", setup: "SHA256:lc"), he = audio("aac", format: "fltp", profile: "HE-AAC", setup: "SHA256:he")
        #expect(reason(ConcatPlanner.audio([lc, he], outputExt: "m4a")) == "profils audio différents (LC et HE-AAC)")
        #expect(reason(ConcatPlanner.audio([he, lc], outputExt: "m4b")) == "profils audio différents (HE-AAC et LC)")
        let vorbis = audio("vorbis", format: "fltp", setup: "SHA256:v")
        #expect(reason(ConcatPlanner.audio([vorbis, vorbis], outputExt: "ogg"))?.contains("Vorbis") == true)
        // The same encoder twice: copied. Another encoder: encoded again.
        #expect(ConcatPlanner.audio([lc, lc, lc], outputExt: "m4b") == .copy)
        let other = audio("aac", format: "fltp", profile: "LC", setup: "SHA256:xx")
        #expect(reason(ConcatPlanner.audio([lc, other], outputExt: "m4a"))?.contains("réglages d'encodage du son") == true)
        // MP3 has no setup to compare: still copied.
        #expect(ConcatPlanner.audio([audio("mp3", format: "fltp"), audio("mp3", format: "fltp")], outputExt: "mp3") == .copy)
    }

    @Test func losslessFilesStayLossless() {
        let alac16 = audio("alac", bits: 16, format: "s16p"), alac24 = audio("alac", bits: 24, format: "s32p")
        #expect(AudioReencoding.codecArgs(ext: "m4a", inputs: [alac16, alac16]) == ["-c:a", "alac", "-sample_fmt", "s16p"])
        #expect(AudioReencoding.codecArgs(ext: "m4b", inputs: [alac16, alac24]) == ["-c:a", "alac", "-sample_fmt", "s32p"])
        #expect(AudioReencoding.keepsEverything(ext: "m4a", inputs: [alac16, alac24]))
        // One lossy file: the format's usual AAC.
        #expect(AudioReencoding.codecArgs(ext: "m4a", inputs: [alac16, audio("mp3")]) == nil)
        #expect(!AudioReencoding.keepsEverything(ext: "m4a", inputs: [alac16, audio("mp3")]))
        // FLAC keeps 16 bits for 16-bit files (ffmpeg would write 24 otherwise).
        let flac16 = audio("flac", bits: 16, format: "s16")
        #expect(AudioReencoding.codecArgs(ext: "flac", inputs: [flac16, flac16]) == ["-c:a", "flac", "-sample_fmt", "s16"])
        #expect(AudioReencoding.codecArgs(ext: "flac", inputs: [flac16, audio("flac", bits: 24, format: "s32")]) == ["-c:a", "flac", "-sample_fmt", "s32"])
        #expect(AudioReencoding.codecArgs(ext: "wav", inputs: [audio("pcm_s24le"), flac16]) == ["-c:a", "pcm_s24le"])
        #expect(AudioReencoding.codecArgs(ext: "wav", inputs: [audio("mp3"), audio("aac")]) == ["-c:a", "pcm_s16le"])
        #expect(AudioReencoding.codecArgs(ext: "mp3", inputs: [flac16]) == nil)
    }
}

@Suite("Audio et vidéo · lecture de ffprobe, pixels et couleurs")
struct MediaProbeTests {
    /// What ffprobe prints (JSON) for an HDV clip, an iPhone HDR clip and a 24-bit ALAC file.
    static let json = """
    {"streams": [
      {"codec_type": "video", "codec_name": "h264", "profile": "High", "width": 1440, "height": 1080, "sample_aspect_ratio": "4:3",
       "pix_fmt": "yuv420p", "avg_frame_rate": "25/1", "time_base": "1/12800", "color_range": "unknown", "color_space": "unknown",
       "color_transfer": "unknown", "color_primaries": "unknown", "extradata_hash": "SHA256:ba0c", "duration": "2.000000"},
      {"codec_type": "audio", "codec_name": "alac", "profile": "unknown", "sample_rate": "44100", "channels": 2, "sample_fmt": "s32p",
       "bits_per_raw_sample": "24", "bits_per_sample": 0, "time_base": "1/44100", "extradata_hash": "SHA256:c086", "duration": "2.0"}
    ], "format": {"duration": "2.000000", "format_name": "mov,mp4,m4a,3gp,3g2,mj2"}}
    """

    func parse(_ text: String) throws -> MediaInfo {
        MediaInfo(ffprobe: try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]))
    }

    @Test func readsWhatACopyDependsOn() throws {
        let m = try parse(Self.json)
        #expect(m.width == 1440 && m.height == 1080 && m.pixelAspect == "4:3")
        #expect(m.displayWidth == 1920 && m.displayHeight == 1080)
        #expect(m.videoTimeBase == "1/12800" && m.videoProfile == "High" && m.videoSetup == "SHA256:ba0c")
        #expect(m.colorTransfer == nil && m.colorPrimaries == nil && !m.isHDR && !m.needsSDRConversion)
        #expect(m.audioCodec == "alac" && m.audioBits == 24 && m.sampleFormat == "s32p" && m.audioProfile == nil)
        #expect(m.audioSetup == "SHA256:c086" && m.audioTimeBase == "1/44100")
    }

    @Test func squarePixelsAndRotation() throws {
        let square = try parse(Self.json.replacingOccurrences(of: "\"4:3\"", with: "\"1:1\""))
        #expect(square.pixelAspect == nil && square.hasSquarePixels && square.displayWidth == 1440)
        let unknown = try parse(Self.json.replacingOccurrences(of: "\"4:3\"", with: "\"0:1\""))
        #expect(unknown.pixelAspect == nil)
        // A DV clip turned a quarter: the stretch applies to its height once upright.
        var dv = MediaInfo(); dv.width = 576; dv.height = 720; dv.rotation = 90; dv.pixelAspect = "64:45"
        #expect(dv.displayWidth == 576 && dv.displayHeight == 1024)
        #expect(MediaInfo().audioBits == 0)
        var pcm = MediaInfo(); pcm.audioCodec = "pcm_s24le"
        #expect(pcm.audioBits == 24)
    }

    @Test func hdrIsRecognised() {
        var hlg = MediaInfo(); hlg.colorTransfer = "arib-std-b67"; hlg.colorPrimaries = "bt2020"; hlg.colorSpace = "bt2020nc"
        #expect(hlg.isHDR && hlg.needsSDRConversion)
        var pq = MediaInfo(); pq.colorTransfer = "smpte2084"
        #expect(pq.isHDR)
        var wide = MediaInfo(); wide.colorPrimaries = "bt2020"; wide.colorTransfer = "bt2020-10"
        #expect(!wide.isHDR && wide.needsSDRConversion)
        var sdr = MediaInfo(); sdr.colorPrimaries = "bt709"; sdr.colorTransfer = "bt709"
        #expect(!sdr.needsSDRConversion)
    }

    @Test func fixesOfAClip() {
        var hlg = MediaInfo(); hlg.colorTransfer = "arib-std-b67"; hlg.colorPrimaries = "bt2020"; hlg.colorSpace = "bt2020nc"; hlg.colorRange = "tv"
        let fix = VideoFix(hlg, canConvertColors: true)
        #expect(!fix.squarePixels && fix.head == nil && !fix.unconverted)
        #expect(fix.toSDR == "zscale=tin=arib-std-b67:pin=bt2020:min=bt2020nc:rin=tv:t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,"
                + "tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv,format=yuv420p")
        // Without zscale: encoded as it is, and said so.
        let without = VideoFix(hlg, canConvertColors: false)
        #expect(without.toSDR == nil && without.unconverted)
        // SDR BT.2020: primaries converted, no tone mapping.
        var wide = MediaInfo(); wide.colorPrimaries = "bt2020"
        #expect(VideoFix(wide, canConvertColors: true).toSDR?.contains("tonemap") == false)
        #expect(VideoFix(wide, canConvertColors: true).toSDR?.hasPrefix("zscale=tin=bt2020-10:pin=bt2020:min=bt2020nc") == true)
        var hdv = MediaInfo(); hdv.pixelAspect = "4:3"
        #expect(VideoFix(hdv, canConvertColors: true).head == "scale=trunc(iw*sar/2)*2:ih,setsar=1")
        // SDR: converted to BT.709 by the clip's own scaling, from its tags or from what players assume.
        var sd = MediaInfo(); sd.width = 720; sd.height = 576
        #expect(VideoFix(sd, canConvertColors: true).scaleColors == ":in_color_matrix=bt601:out_color_matrix=bt709:in_range=tv:out_range=tv")
        var hd = MediaInfo(); hd.width = 1280; hd.height = 720
        #expect(VideoFix(hd, canConvertColors: true).scaleColors == ":in_color_matrix=bt709:out_color_matrix=bt709:in_range=tv:out_range=tv")
        var tagged = hd; tagged.colorSpace = "bt470bg"; tagged.pixelFormat = "yuvj420p"
        #expect(VideoFix(tagged, canConvertColors: true).scaleColors == ":in_color_matrix=bt470:out_color_matrix=bt709:in_range=pc:out_range=tv")
        #expect(VideoFix(hlg, canConvertColors: true).scaleColors == nil)
    }

    @Test func theClipChainSquaresFirstAndConvertsAtItsFinalSize() {
        var m = MediaInfo(); m.pixelAspect = "4:3"; m.colorTransfer = "arib-std-b67"; m.colorPrimaries = "bt2020"
        let p = SlideshowPlacement(scaleW: 1920, scaleH: 1080, visibleW: 1920, visibleH: 1080, x: 0, y: 0)
        let chain = SlideshowGeometry.clipVideoFilter(input: 1, placement: p, canvas: CGSize(width: 1920, height: 1080), background: "0x000000",
                                                      overlayInput: nil, duration: 2, label: "v0", fix: VideoFix(m, canConvertColors: true))
        #expect(chain.hasPrefix("[1:v]setpts=PTS-STARTPTS,scale=trunc(iw*sar/2)*2:ih,setsar=1,scale=1920:1080:flags=lanczos,setsar=1,fps=30,zscale=tin=arib-std-b67"))
        #expect(chain.contains("format=yuv420p,pad=1920:1080:0:0:color=0x000000"))
    }
}

@Suite("Audio et vidéo · chapitres ffmetadata")
struct FFMetadataTests {
    @Test func specialCharactersAreEscaped() {
        #expect(FFMetadata.escape("a=b; c#d\\e") == "a\\=b\\; c\\#d\\\\e")
        #expect(FFMetadata.escape("ligne 1\nligne 2") == "ligne 1 ligne 2")
        #expect(FFMetadata.escape("Épilogue : la suite") == "Épilogue : la suite")
        // A backslash at the end would make ffmpeg join the next line (the next chapter) to this one.
        #expect(FFMetadata.escape("Partie A\\") == "Partie A")
        #expect(FFMetadata.escape("a\\b\\\\") == "a\\\\b")
    }

    @Test func aTitleEndingWithABackslashKeepsTheNextChapter() {
        let doc = FFMetadata.document(tags: [("artist", "Moi\\")], chapters: FFMetadata.chapters(durations: [2, 2, 2], titles: ["Partie A\\", "Partie B", "Partie C"]))
        #expect(doc.components(separatedBy: "[CHAPTER]").count == 4)
        #expect(!doc.contains("\\\n"))
        #expect(doc.contains("title=Partie A\nTIMEBASE") == false && doc.contains("title=Partie A\n[CHAPTER]"))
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
