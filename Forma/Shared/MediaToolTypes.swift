import Foundation

// Pure parts of the audio and video tools (Foundation only: shared with the extensions and the tests). The engine that
// runs ffmpeg is Engines/MediaAssembly.swift; the windows are in Tools/<Tool>/.

// MARK: - What a file holds

/// What the media tools need to know about an audio or video file (read by ffprobe).
struct MediaInfo: Codable, Equatable, Sendable {
    var duration: Double = 0
    /// Container, as ffprobe names it (`mov,mp4,m4a,3gp,3g2,mj2`, `mp3`…).
    var container: String?

    // First video stream that is not a cover picture
    var videoCodec: String?
    /// Displayed size: the rotation of phone videos is applied.
    var width = 0
    var height = 0
    /// Frame rate as ffprobe writes it (`30/1`, `30000/1001`).
    var frameRate: String?
    var pixelFormat: String?
    var rotation = 0
    var videoDuration: Double = 0
    /// Time base of the video stream (`1/15360`, `1/600`): clips copied end to end must share it.
    var videoTimeBase: String?
    /// Profile of the video codec (`High`, `Main 10`, `HQ`…).
    var videoProfile: String?
    /// Shape of a pixel (`4:3` for HDV, `64:45` for wide PAL DV), nil when the pixels are square or nobody says.
    var pixelAspect: String?
    /// Colour tags of the video stream (ffprobe's names), nil when unknown.
    var colorTransfer: String?
    var colorPrimaries: String?
    var colorSpace: String?
    var colorRange: String?
    /// Fingerprint of the codec's setup (SPS/PPS, VPS…): ffprobe's `extradata_hash`. A copy keeps only the first's.
    var videoSetup: String?

    // First audio stream
    var audioCodec: String?
    var sampleRate = 0
    var channels = 0
    var audioDuration: Double = 0
    /// AAC profile (`LC`, `HE-AAC`…).
    var audioProfile: String?
    /// Sample format as decoded (`s16`, `s32p`, `fltp`…) and bits really used (16, 24), 0 when unknown.
    var sampleFormat: String?
    var bitsPerSample = 0
    var audioTimeBase: String?
    /// Fingerprint of the audio codec's setup (AudioSpecificConfig, ALAC cookie, STREAMINFO…).
    var audioSetup: String?

    var hasCoverArt = false
    /// Container tags, keys in lower case.
    var tags: [String: String] = [:]
    var chapters: [MediaChapter] = []

    var hasVideo: Bool { videoCodec != nil }
    var hasAudio: Bool { audioCodec != nil }

    /// Frames per second, from `frameRate` (0 when unknown).
    var fps: Double { MediaFormatting.fps(frameRate) }

    /// Length of the picture (the container's length when the stream does not say).
    var pictureDuration: Double { videoDuration > 0 ? videoDuration : duration }

    /// Width over height of one pixel (1 for square pixels).
    var pixelAspectRatio: Double {
        guard let p = pixelAspect else { return 1 }
        let parts = p.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return 1 }
        return parts[0] / parts[1]
    }

    var hasSquarePixels: Bool { abs(pixelAspectRatio - 1) < 0.001 }

    /// Size as seen on screen: rotation applied, and non-square pixels stretched (1440 × 1080 HDV shows 1920 × 1080).
    var displayWidth: Int {
        guard !hasSquarePixels, rotation % 180 == 0 else { return width }
        return max(2, Int((Double(width) * pixelAspectRatio / 2).rounded()) * 2)
    }

    var displayHeight: Int {
        guard !hasSquarePixels, rotation % 180 != 0 else { return height }
        return max(2, Int((Double(height) * pixelAspectRatio / 2).rounded()) * 2)
    }

    /// HDR: HLG (iPhone, Dolby Vision 8.4 included) or PQ (HDR10).
    var isHDR: Bool { ["arib-std-b67", "smpte2084"].contains(colorTransfer ?? "") }

    /// BT.2020 colours (HDR or not): they look washed out or wrong once tagged BT.709 without a conversion.
    var isWideGamut: Bool { colorPrimaries == "bt2020" || ["bt2020nc", "bt2020c"].contains(colorSpace ?? "") }

    /// The picture has to be converted to BT.709 SDR to sit in an ordinary film.
    var needsSDRConversion: Bool { isHDR || isWideGamut }

    /// Bits per sample of the sound, as far as the file says (0 when it does not: AAC, MP3…).
    var audioBits: Int {
        if bitsPerSample > 0 { return bitsPerSample }
        guard let c = audioCodec else { return 0 }
        for (tag, bits) in [("8", 8), ("16", 16), ("24", 24), ("32", 32), ("64", 64)] where c.hasPrefix("pcm_") && c.contains(tag) {
            return bits
        }
        return 0
    }
}

extension MediaInfo {
    /// Reads ffprobe's JSON (`-show_format -show_streams -show_chapters`, with `-show_data_hash sha256` for the codec
    /// setups).
    init(ffprobe json: [String: Any]) {
        self.init()
        func double(_ v: Any?) -> Double { (v as? String).flatMap(Double.init) ?? (v as? Double) ?? (v as? Int).map(Double.init) ?? 0 }
        func int(_ v: Any?) -> Int { (v as? Int) ?? (v as? String).flatMap { Int($0) } ?? 0 }
        /// A value ffprobe prints when it knows it (not `unknown`, `N/A`…).
        func known(_ v: Any?) -> String? {
            guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty,
                  !["unknown", "unspecified", "n/a", "reserved", "0/0"].contains(s.lowercased()) else { return nil }
            return s
        }
        if let f = json["format"] as? [String: Any] {
            duration = double(f["duration"])
            container = f["format_name"] as? String
            for (k, v) in (f["tags"] as? [String: Any]) ?? [:] { if let s = v as? String { tags[k.lowercased()] = s } }
        }
        for s in (json["streams"] as? [[String: Any]]) ?? [] {
            let type = s["codec_type"] as? String
            let attached = ((s["disposition"] as? [String: Any])?["attached_pic"] as? Int) == 1
            if type == "video" && attached { hasCoverArt = true; continue }
            if type == "video", videoCodec == nil {
                videoCodec = s["codec_name"] as? String
                var w = int(s["width"]), h = int(s["height"])
                var turn = 0
                for side in (s["side_data_list"] as? [[String: Any]]) ?? [] {
                    if let r = side["rotation"] as? Int { turn = r } else if let r = side["rotation"] as? Double { turn = Int(r) }
                }
                if turn == 0, let r = (s["tags"] as? [String: Any])?["rotate"] as? String { turn = Int(r) ?? 0 }
                if abs(turn) % 180 == 90 { swap(&w, &h) }
                width = w; height = h; rotation = ((turn % 360) + 360) % 360
                let avg = s["avg_frame_rate"] as? String
                frameRate = MediaFormatting.fps(avg) > 0 ? avg : s["r_frame_rate"] as? String
                pixelFormat = s["pix_fmt"] as? String
                videoDuration = double(s["duration"])
                videoTimeBase = known(s["time_base"])
                videoProfile = known(s["profile"])
                if let sar = known(s["sample_aspect_ratio"]), sar != "1:1", !sar.hasPrefix("0:") { pixelAspect = sar }
                colorTransfer = known(s["color_transfer"])
                colorPrimaries = known(s["color_primaries"])
                colorSpace = known(s["color_space"])
                colorRange = known(s["color_range"])
                videoSetup = known(s["extradata_hash"])
            } else if type == "audio", audioCodec == nil {
                audioCodec = s["codec_name"] as? String
                sampleRate = int(s["sample_rate"])
                channels = int(s["channels"])
                audioDuration = double(s["duration"])
                audioProfile = known(s["profile"])
                sampleFormat = known(s["sample_fmt"])
                bitsPerSample = int(s["bits_per_raw_sample"])
                if bitsPerSample == 0 { bitsPerSample = int(s["bits_per_sample"]) }
                audioTimeBase = known(s["time_base"])
                audioSetup = known(s["extradata_hash"])
            }
        }
        if duration == 0 { duration = max(videoDuration, audioDuration) }
        for c in (json["chapters"] as? [[String: Any]]) ?? [] {
            let title = ((c["tags"] as? [String: Any])?["title"] as? String)
            chapters.append(MediaChapter(start: double(c["start_time"]), end: double(c["end_time"]), title: title))
        }
    }
}

/// A chapter marker, in seconds from the start of the file.
struct MediaChapter: Codable, Equatable, Sendable {
    var start: Double
    var end: Double
    var title: String?

    var duration: Double { max(0, end - start) }
}

/// The part of a video a slideshow shows, in seconds.
struct MediaTrim: Codable, Equatable, Hashable, Sendable {
    var start: Double
    var end: Double

    var duration: Double { max(0, end - start) }

    static let minimumLength = 0.1

    /// `"1.5:9"`, `"0:12.5"` (seconds), or `"1:05.5"`-style is not accepted: a trim is START:END in seconds.
    static func parse(_ text: String) -> MediaTrim? {
        let parts = text.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let a = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let b = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              a >= 0, b - a >= minimumLength - 1e-9 else { return nil }
        return MediaTrim(start: a, end: b)
    }

    /// The trim cut to a clip of `length` seconds; nil when nothing of it is left.
    func clamped(to length: Double) -> MediaTrim? {
        guard length > 0 else { return self }
        let s = min(max(0, start), length)
        let e = min(max(s, end), length)
        return e - s >= Self.minimumLength - 1e-9 ? MediaTrim(start: s, end: e) : nil
    }
}

// MARK: - Lossless or re-encoded

/// How an assembly joins its files: stream copy (seconds, nothing lost) or decode and encode again.
enum ConcatPath: Equatable, Sendable {
    case copy
    /// Why the files cannot be copied as they are, in French (shown in the options popover).
    case reencode(String)

    var isCopy: Bool { self == .copy }
}

enum ConcatPlanner {
    /// Video: copied when every clip has the same codec, size, pixel shape, frame rate, pixel format, colours, profile,
    /// time base and codec setup (the container keeps only the first clip's), and the same sound (or none at all), and
    /// the output container takes that codec. Two clips from the same camera pass, HDR ones too. Otherwise everything
    /// is brought to the first clip's canvas and encoded again.
    static func video(_ clips: [MediaInfo], outputExt: String) -> ConcatPath {
        guard let first = clips.first, first.hasVideo else { return .reencode("le premier fichier n'a pas d'image") }
        for (n, c) in clips.enumerated().dropFirst() {
            guard let codec = c.videoCodec else { return .reencode("le fichier \(n + 1) n'a pas d'image") }
            if codec != first.videoCodec {
                return .reencode("codecs différents (\(codecLabel(first.videoCodec)) et \(codecLabel(codec)))")
            }
            if c.width != first.width || c.height != first.height {
                return .reencode("définitions différentes (\(first.width) × \(first.height) et \(c.width) × \(c.height))")
            }
            if c.pixelAspect != first.pixelAspect {
                return .reencode("pixels de formes différentes (\(pixelLabel(first)) et \(pixelLabel(c)))")
            }
            if abs(c.fps - first.fps) > 0.01 {
                return .reencode("cadences différentes (\(MediaFormatting.fpsLabel(first.fps)) et \(MediaFormatting.fpsLabel(c.fps)) im/s)")
            }
            if c.isHDR != first.isHDR { return .reencode("vidéos SDR et HDR mélangées") }
            if let a = first.pixelFormat, let b = c.pixelFormat, a != b { return .reencode("formats de pixels différents (\(a) et \(b))") }
            if c.rotation != first.rotation { return .reencode("orientations différentes") }
            if c.colorTransfer != first.colorTransfer || c.colorPrimaries != first.colorPrimaries
                || c.colorSpace != first.colorSpace || c.colorRange != first.colorRange {
                let a = colorLabel(first), b = colorLabel(c)
                return .reencode(a == b ? "étiquettes de couleur différentes" : "couleurs différentes (\(a) et \(b))")
            }
            if c.videoProfile != first.videoProfile {
                return .reencode("profils différents (\(first.videoProfile ?? "inconnu") et \(c.videoProfile ?? "inconnu"))")
            }
            if c.videoTimeBase != first.videoTimeBase {
                return .reencode("bases de temps différentes (\(first.videoTimeBase ?? "inconnue") et \(c.videoTimeBase ?? "inconnue"))")
            }
            if c.videoSetup != first.videoSetup { return .reencode("réglages d'encodage différents (clips de sources différentes)") }
        }
        let withSound = clips.filter(\.hasAudio)
        if !withSound.isEmpty {
            if withSound.count != clips.count {
                let n = (clips.firstIndex { !$0.hasAudio } ?? 0) + 1
                return .reencode("le fichier \(n) n'a pas de son (il recevra du silence)")
            }
            if let why = soundDiffers(withSound) { return .reencode(why) }
        }
        let ext = outputExt.lowercased()
        if let v = first.videoCodec, !containerTakes(video: v, ext: ext) {
            return .reencode("le format \(ext.uppercased()) ne peut pas contenir du \(codecLabel(v))")
        }
        if let a = first.audioCodec, !containerTakes(audio: a, ext: ext) {
            return .reencode("le format \(ext.uppercased()) ne peut pas contenir ce son (\(codecLabel(a)))")
        }
        return .copy
    }

    /// Why FLAC is never copied: its header keeps the first file's length and signature.
    static let flacReason = "le FLAC est toujours réécrit, pour que sa durée reste juste"

    /// Audio: copied when every file has the same codec, sample rate, channels, profile, bit depth and codec setup,
    /// and the output format takes that codec. FLAC and Vorbis are never copied. Otherwise everything is encoded again
    /// to the output format (without loss when the files and the format allow it, see `AudioReencoding`).
    static func audio(_ files: [MediaInfo], outputExt: String) -> ConcatPath {
        guard let first = files.first, first.hasAudio else { return .reencode("le premier fichier n'a pas de son") }
        if let n = files.firstIndex(where: { !$0.hasAudio }) { return .reencode("le fichier \(n + 1) n'a pas de son") }
        let ext = outputExt.lowercased()
        if ext == "flac" { return .reencode(flacReason) }
        if let why = soundDiffers(files) { return .reencode(why) }
        if let a = first.audioCodec, !containerTakes(audio: a, ext: ext) {
            return .reencode("le format \(ext.uppercased()) n'accepte pas le \(codecLabel(a)) des fichiers")
        }
        return .copy
    }

    private static func soundDiffers(_ files: [MediaInfo]) -> String? {
        guard let first = files.first else { return nil }
        for f in files.dropFirst() {
            if f.audioCodec != first.audioCodec {
                return "codecs audio différents (\(codecLabel(first.audioCodec)) et \(codecLabel(f.audioCodec)))"
            }
            if f.sampleRate != first.sampleRate {
                return "fréquences différentes (\(MediaFormatting.kHz(first.sampleRate)) et \(MediaFormatting.kHz(f.sampleRate)))"
            }
            if f.channels != first.channels {
                return "canaux différents (\(MediaFormatting.channels(first.channels)) et \(MediaFormatting.channels(f.channels)))"
            }
            if f.audioProfile != first.audioProfile {
                return "profils audio différents (\(first.audioProfile ?? "inconnu") et \(f.audioProfile ?? "inconnu"))"
            }
            if f.audioBits != first.audioBits || f.sampleFormat != first.sampleFormat {
                if first.audioBits > 0, f.audioBits > 0, first.audioBits != f.audioBits {
                    return "profondeurs différentes (\(first.audioBits) et \(f.audioBits) bits)"
                }
                return "profondeurs différentes (\(depthLabel(first)) et \(depthLabel(f)))"
            }
            // Both keep their own setup in their header: the first file's would be used for every packet.
            if f.audioCodec == "flac" { return flacReason }
            if f.audioCodec == "vorbis" { return "le Vorbis ne se copie pas d'un fichier à l'autre (chaque fichier a ses propres tables)" }
            if f.audioTimeBase != first.audioTimeBase { return "bases de temps du son différentes" }
            if f.audioSetup != first.audioSetup { return "réglages d'encodage du son différents (fichiers de sources différentes)" }
        }
        return nil
    }

    private static func depthLabel(_ m: MediaInfo) -> String {
        if m.audioBits > 0 { return "\(m.audioBits) bits" }
        return m.sampleFormat ?? "inconnue"
    }

    /// `carrés` or `4:3`.
    static func pixelLabel(_ m: MediaInfo) -> String { m.pixelAspect.map { "pixels \($0)" } ?? "carrés" }

    /// `BT.709`, `BT.2020 HLG`, `BT.2020 PQ`, `BT.601`, `non précisées`.
    static func colorLabel(_ m: MediaInfo) -> String {
        var parts: [String] = []
        switch m.colorPrimaries ?? m.colorSpace {
        case "bt709"?: parts.append("BT.709")
        case "bt2020"?, "bt2020nc"?, "bt2020c"?: parts.append("BT.2020")
        case "smpte170m"?, "bt470bg"?: parts.append("BT.601")
        case "smpte432"?: parts.append("Display P3")
        case let other?: parts.append(other)
        case nil: break
        }
        switch m.colorTransfer {
        case "arib-std-b67"?: parts.append("HLG")
        case "smpte2084"?: parts.append("PQ")
        default: break
        }
        if m.colorRange == "pc" { parts.append("pleine plage") }
        return parts.isEmpty ? "non précisées" : parts.joined(separator: " ")
    }

    /// Whether a stream copy of this video codec into this container is valid.
    static func containerTakes(video codec: String, ext: String) -> Bool {
        switch ext {
        case "mp4", "m4v": ["h264", "hevc", "av1", "mpeg4", "vp9"].contains(codec)
        case "mov": ["h264", "hevc", "prores", "mpeg4", "mjpeg", "dvvideo", "av1"].contains(codec)
        case "mkv": true
        case "webm": ["vp8", "vp9", "av1"].contains(codec)
        case "ts", "m2ts", "mts": ["h264", "hevc", "mpeg2video"].contains(codec)
        case "avi": ["h264", "mpeg4", "mjpeg", "msmpeg4v3"].contains(codec)
        case "3gp", "3g2": ["h264", "mpeg4", "h263"].contains(codec)
        case "mpg", "mpeg", "vob": ["mpeg1video", "mpeg2video"].contains(codec)
        case "flv", "f4v": ["h264", "flv1"].contains(codec)
        case "wmv", "asf": ["wmv1", "wmv2", "wmv3", "vc1"].contains(codec)
        default: false
        }
    }

    /// Whether a stream copy of this audio codec into this container (or audio file format) is valid.
    static func containerTakes(audio codec: String, ext: String) -> Bool {
        switch ext {
        case "m4a", "m4b", "m4r": ["aac", "alac"].contains(codec)
        case "mp4", "m4v": ["aac", "alac", "mp3", "ac3", "eac3"].contains(codec)
        case "mov": ["aac", "alac", "mp3", "ac3", "eac3"].contains(codec) || codec.hasPrefix("pcm_")
        case "mkv", "mka": true
        case "webm": ["opus", "vorbis"].contains(codec)
        case "mp3": codec == "mp3"
        case "aac": codec == "aac"
        case "flac": codec == "flac"
        case "wav", "w64": codec.hasPrefix("pcm_") && !codec.hasSuffix("be")
        case "aiff", "aif", "aifc": codec.hasPrefix("pcm_") && (codec.hasSuffix("be") || codec == "pcm_s8")
        case "caf": codec != "vorbis"
        case "ogg", "oga": ["vorbis", "opus", "flac"].contains(codec)
        case "opus": codec == "opus"
        case "ts", "m2ts", "mts": ["aac", "mp3", "ac3", "eac3", "mp2"].contains(codec)
        case "avi": ["mp3", "ac3", "aac"].contains(codec) || codec.hasPrefix("pcm_")
        case "3gp", "3g2": ["aac", "amr_nb", "amr_wb"].contains(codec)
        case "mpg", "mpeg", "vob": ["mp2", "mp3", "ac3"].contains(codec)
        case "flv", "f4v": ["aac", "mp3"].contains(codec)
        case "wmv", "asf", "wma": ["wmav1", "wmav2", "wmapro"].contains(codec)
        case "ac3": codec == "ac3"
        case "wv": codec == "wavpack"
        case "ape": false
        default: false
        }
    }

    static func codecLabel(_ codec: String?) -> String {
        guard let codec else { return "aucun" }
        return ["h264": "H.264", "hevc": "HEVC", "av1": "AV1", "vp9": "VP9", "vp8": "VP8", "prores": "ProRes",
                "mpeg4": "MPEG-4", "mpeg2video": "MPEG-2", "aac": "AAC", "mp3": "MP3", "alac": "ALAC", "flac": "FLAC",
                "opus": "Opus", "vorbis": "Vorbis", "ac3": "AC-3", "eac3": "E-AC-3", "pcm_s16le": "PCM 16 bits",
                "pcm_s24le": "PCM 24 bits", "pcm_s16be": "PCM 16 bits", "pcm_s24be": "PCM 24 bits", "pcm_f32le": "PCM 32 bits"][codec]
            ?? codec.uppercased()
    }
}

// MARK: - Encoding audio again without loss

/// What « Fusionner l'audio » writes when the files cannot be copied: lossless files stay lossless where the format
/// allows it (FLAC, PCM in WAV or AIFF, ALAC in M4A, M4B, MOV, MP4 or CAF), at their bit depth (16 or 24 bits).
/// nil: the format's usual encoder (`AudioEncoding.codecArgs`, lossy for M4A, MP3…).
enum AudioReencoding {
    /// Codecs that keep every sample.
    static func isLossless(_ codec: String?) -> Bool {
        guard let c = codec else { return false }
        return c.hasPrefix("pcm_") || ["alac", "flac", "wavpack", "tta", "ape", "mlp", "truehd", "mp4als"].contains(c)
    }

    /// 24 when a lossless input has more than 16 bits, else 16 (lossy inputs count as 16).
    static func depth(_ inputs: [MediaInfo]) -> Int {
        let deep = inputs.contains { m in
            guard isLossless(m.audioCodec) else { return false }
            if m.audioBits > 0 { return m.audioBits > 16 }
            return ["s32", "s32p", "flt", "fltp", "dbl", "dblp", "s64", "s64p"].contains(m.sampleFormat ?? "")
        }
        return deep ? 24 : 16
    }

    /// The encoder arguments, or nil to use the format's usual encoder.
    static func codecArgs(ext: String, inputs: [MediaInfo]) -> [String]? {
        let deep = depth(inputs) > 16
        switch ext.lowercased() {
        case "flac", "mka": return ["-c:a", "flac", "-sample_fmt", deep ? "s32" : "s16"]
        case "wav": return ["-c:a", deep ? "pcm_s24le" : "pcm_s16le"]
        case "aiff", "aif": return ["-c:a", deep ? "pcm_s24be" : "pcm_s16be"]
        case "caf": return ["-c:a", "alac", "-sample_fmt", deep ? "s32p" : "s16p"]
        case "m4a", "m4b", "mp4", "mov":
            guard !inputs.isEmpty, inputs.allSatisfy({ isLossless($0.audioCodec) }) else { return nil }
            return ["-c:a", "alac", "-sample_fmt", deep ? "s32p" : "s16p"]
        default: return nil
        }
    }

    /// The encoding keeps every sample of these inputs (they are lossless and the format is too).
    static func keepsEverything(ext: String, inputs: [MediaInfo]) -> Bool {
        !inputs.isEmpty && inputs.allSatisfy { isLossless($0.audioCodec) } && codecArgs(ext: ext, inputs: inputs) != nil
    }
}

// MARK: - Square pixels and SDR colours

/// What a clip's picture needs before it is placed in a film: square pixels (HDV, DV and DVD store them stretched),
/// and BT.709 SDR colours (an iPhone films in HDR: HLG, BT.2020). Used by « Diaporama » and « Assembler des vidéos »
/// when they encode.
struct VideoFix: Equatable, Sendable {
    /// Non-square pixels: the picture is first widened to its displayed shape.
    var squarePixels = false
    /// The zscale + tonemap chain that brings an HDR or BT.2020 picture to BT.709 SDR; nil when nothing is needed or
    /// when this ffmpeg cannot do it (no zscale).
    var toSDR: String?
    /// HDR or BT.2020 colours left as they are, for want of zscale: encoded anyway, and said in the history.
    var unconverted = false
    /// SDR clip: options of its main `scale` that bring it to BT.709 limited range from what the file says, or from
    /// what players assume when it says nothing (BT.709 from 720p up, BT.601 below). Every part of the film then
    /// agrees: otherwise ffmpeg converts an untagged clip as BT.601 when it meets BT.709 stills or HDR clips.
    var scaleColors: String?

    init() {}

    /// `canConvertColors`: this ffmpeg has `zscale` and `tonemap`.
    init(_ info: MediaInfo, canConvertColors: Bool) {
        squarePixels = !info.hasSquarePixels
        if info.needsSDRConversion {
            if canConvertColors { toSDR = Self.sdrChain(info) } else { unconverted = true }
        } else {
            let matrix: String
            switch info.colorSpace {
            case "bt709"?: matrix = "bt709"
            case "smpte170m"?: matrix = "smpte170m"
            case "bt470bg"?: matrix = "bt470"
            case "fcc"?: matrix = "fcc"
            case "smpte240m"?: matrix = "smpte240m"
            default: matrix = info.width >= 1280 || info.height >= 720 ? "bt709" : "bt601"
            }
            let full = info.colorRange == "pc" || (info.pixelFormat ?? "").hasPrefix("yuvj")
            scaleColors = ":in_color_matrix=\(matrix):out_color_matrix=bt709:in_range=\(full ? "pc" : "tv"):out_range=tv"
        }
    }

    /// What the history says when colours could not be converted.
    static let unconvertedNote = "couleurs HDR non converties (FFmpeg sans zscale)"

    /// First filter of the chain (before any scaling): `scale=…` to square pixels, or nil.
    var head: String? { squarePixels ? "scale=trunc(iw*sar/2)*2:ih,setsar=1" : nil }

    /// HLG or PQ: linear light, BT.709 primaries, Hable tone mapping without desaturation (closest to what macOS shows
    /// for an iPhone video on an SDR screen), then BT.709 limited range, 8 bits. SDR BT.2020: the same without tone
    /// mapping. The input's tags are given to zscale (it refuses frames that carry none).
    static func sdrChain(_ m: MediaInfo) -> String {
        let transfer = m.colorTransfer.flatMap { zscaleTransfers.contains($0) ? $0 : nil }
            ?? (m.colorPrimaries == "bt2020" ? "bt2020-10" : "bt709")
        let primaries = m.colorPrimaries.flatMap { zscalePrimaries.contains($0) ? $0 : nil } ?? "bt2020"
        let matrix = m.colorSpace.flatMap { zscaleMatrices.contains($0) ? $0 : nil } ?? (primaries == "bt2020" ? "bt2020nc" : "bt709")
        let range = m.colorRange == "pc" ? "pc" : "tv"
        let input = "zscale=tin=\(transfer):pin=\(primaries):min=\(matrix):rin=\(range):t=linear:npl=100,format=gbrpf32le,zscale=p=bt709"
        let tone = m.isHDR ? ",tonemap=hable:desat=0" : ""
        return input + tone + ",zscale=t=bt709:m=bt709:r=tv,format=yuv420p"
    }

    /// ffprobe's names that zscale also takes.
    static let zscaleTransfers: Set<String> = ["bt709", "bt470m", "bt470bg", "smpte170m", "smpte240m", "linear", "bt2020-10",
                                               "bt2020-12", "smpte2084", "iec61966-2-4", "iec61966-2-1", "arib-std-b67"]
    static let zscalePrimaries: Set<String> = ["bt709", "bt470m", "bt470bg", "smpte170m", "smpte240m", "film", "bt2020",
                                               "smpte428", "smpte431", "smpte432"]
    static let zscaleMatrices: Set<String> = ["bt709", "fcc", "bt470bg", "smpte170m", "smpte240m", "ycgco", "bt2020nc", "bt2020c"]
}

// MARK: - Chapter markers (ffmetadata)

/// The text file ffmpeg reads to write tags and chapters (`;FFMETADATA1`).
enum FFMetadata {
    /// Escapes `\`, `=`, `;` and `#` with a backslash; line breaks become spaces (a title stays on one line).
    /// Backslashes at the end are dropped: ffmpeg's reader takes `\\` before a line break for an escaped line break,
    /// and the next line (the next chapter) would join the title.
    static func escape(_ text: String) -> String {
        var text = Substring(text)
        while text.last == "\\" { text.removeLast() }
        var out = ""
        for ch in text {
            switch ch {
            case "\\", "=", ";", "#": out += "\\\(ch)"
            case "\n", "\r", "\r\n": out += " "
            default: out.append(ch)
            }
        }
        return out
    }

    /// The whole document: global tags (in the given order), then one `[CHAPTER]` block per chapter, in milliseconds.
    static func document(tags: [(key: String, value: String)] = [], chapters: [MediaChapter]) -> String {
        var lines = [";FFMETADATA1"]
        for t in tags where !t.value.isEmpty { lines.append("\(escape(t.key))=\(escape(t.value))") }
        for c in chapters {
            lines += ["[CHAPTER]", "TIMEBASE=1/1000",
                      "START=\(Int((c.start * 1000).rounded()))", "END=\(Int((c.end * 1000).rounded()))"]
            if let title = c.title, !title.isEmpty { lines.append("title=\(escape(title))") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// One chapter per file, back to back: file n starts where file n-1 ends.
    static func chapters(durations: [Double], titles: [String]) -> [MediaChapter] {
        var t = 0.0
        return zip(durations, titles).map { d, title in
            defer { t += max(0, d) }
            return MediaChapter(start: t, end: t + max(0, d), title: title)
        }
    }

    /// Title of the chapter made from one file: its title tag, else its name without the extension.
    static func chapterTitle(tags: [String: String], fileName: String) -> String {
        if let t = tags["title"]?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        let name = (fileName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? fileName : name
    }
}

// MARK: - Output names

extension ToolNaming {
    static func combinedVideo(first: URL) -> String { "\(base(first)) (combiné)" }
    static func mergedAudio(first: URL) -> String { "\(base(first)) (fusionné)" }
    static func slideshow(first: URL) -> String { "\(base(first)) (diaporama)" }

    /// `Livre - 01 - Titre`: the book's name, the chapter number on two digits (three past 99 chapters), the title.
    /// Characters a file name cannot hold are replaced; a chapter without a title is called « Chapitre n ».
    /// `maxBytes`: the most the name may take (see `fileNameBytes`). A longer name loses the end of its title first,
    /// then the end of the book's name, so the number always stays.
    static func chapter(book: String, number: Int, count: Int, title: String?, maxBytes: Int = .max) -> String {
        let width = max(2, String(max(count, number)).count)
        let n = String(repeating: "0", count: max(0, width - String(number).count)) + String(number)
        var t = fileSafe(title ?? "")
        if t.isEmpty { t = "Chapitre \(number)" }
        if t.count > 120 { t = String(t.prefix(120)).trimmingCharacters(in: .whitespaces) }
        let b = fileSafe(book)
        let name = "\(b) - \(n) - \(t)"
        guard fileNameBytes(name) > maxBytes else { return name }
        let room = maxBytes - fileNameBytes(" - \(n) - ")
        // The book keeps what the title leaves, but at least half the room when both are long.
        let bookRoom = min(fileNameBytes(b), max(room / 2, room - fileNameBytes(t)))
        let shortBook = truncated(b, toBytes: bookRoom)
        let shortTitle = truncated(t, toBytes: room - fileNameBytes(shortBook))
        return "\(shortBook) - \(n) - \(shortTitle)"
    }

    /// Longest file name, in bytes: 255 on APFS, HFS+, exFAT and network shares.
    static let maxFileNameBytes = 255
    /// Room kept for the ` 2`, ` 3`… a result takes when its name is already used.
    static let collisionReserve = " 9999".utf8.count

    /// Size of `name` as the file system gets it: macOS hands names over decomposed (NFD), in UTF-8, so « é » takes
    /// 3 bytes there (2 when composed) and an emoji 4. Counting this way keeps under every limit.
    static func fileNameBytes(_ name: String) -> Int { name.decomposedStringWithCanonicalMapping.utf8.count }

    /// `text` cut to at most `bytes` (counted as `fileNameBytes`), never inside a character: an accent stays with its
    /// letter and an emoji stays whole. A cut text does not end on a space, a dot or a dash.
    static func truncated(_ text: String, toBytes bytes: Int) -> String {
        guard fileNameBytes(text) > bytes else { return text }
        var out = "", used = 0
        for c in text {
            let n = fileNameBytes(String(c))
            if used + n > bytes { break }
            out.append(c)
            used += n
        }
        while let last = out.last, last == " " || last == "." || last == "-" { out.removeLast() }
        return out
    }

    /// The most bytes a base name may take so that `prefix + base + suffix + " 9999" + ".ext"` is a valid file name.
    static func baseNameBudget(ext: String, around: String = "") -> Int {
        maxFileNameBytes - collisionReserve - fileNameBytes(around) - (ext.isEmpty ? 0 : fileNameBytes(ext) + 1)
    }

    /// A text made safe for a file name: `/ \ : |` become a dash, `* ? " < >` and control characters go, spaces are
    /// collapsed, and leading dots and trailing dots or spaces are removed.
    static func fileSafe(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "/", "\\", ":", "|": out += "-"
            case "*", "?", "\"", "<", ">": continue
            // Joiners hold emoji sequences (👨‍👩‍👧) and some scripts together: kept.
            case "\u{200C}", "\u{200D}": out.unicodeScalars.append(scalar)
            default:
                if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
                    out += " "
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out = out.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
        while out.hasPrefix(".") { out.removeFirst() }
        while let last = out.last, last == "." || last == " " { out.removeLast() }
        return out.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Audio output formats

/// Output format of « Fusionner l'audio » and « Découper par chapitres ».
enum AudioOutputFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case keep, m4b, m4a, mp3, flac, wav
    var id: String { rawValue }

    var label: String {
        switch self {
        case .keep: "Comme l'original"
        case .m4b: "M4B (livre audio)"
        case .m4a: "M4A (AAC)"
        case .mp3: "MP3"
        case .flac: "FLAC (sans perte)"
        case .wav: "WAV"
        }
    }

    /// The extension written for an input of extension `inputExt`.
    func ext(for inputExt: String) -> String {
        self == .keep ? inputExt.lowercased() : rawValue
    }

    /// Formats that store chapter markers players show (Livres, Musique, QuickTime).
    static func storesChapters(_ ext: String) -> Bool { ["m4b", "m4a", "mp4", "mp3", "mka", "mov"].contains(ext.lowercased()) }

    /// Formats that store a cover picture.
    static func storesCover(_ ext: String) -> Bool { ["m4b", "m4a", "mp4", "mp3", "flac", "mov"].contains(ext.lowercased()) }
}

/// Output format of « Assembler des vidéos ».
enum VideoOutputFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case keep, mp4, mov, mkv
    var id: String { rawValue }

    var label: String {
        switch self {
        case .keep: "Comme la première vidéo"
        case .mp4: "MP4"
        case .mov: "MOV (QuickTime)"
        case .mkv: "MKV"
        }
    }

    func ext(for inputExt: String) -> String { self == .keep ? inputExt.lowercased() : rawValue }

    /// Containers Forma encodes into when the clips have to be encoded again; others fall back to MP4.
    static let encodable: Set<String> = ["mp4", "m4v", "mov", "mkv", "webm"]
}

// MARK: - Slideshow

enum SlideshowResolution: String, Codable, CaseIterable, Identifiable, Sendable {
    case p720, p1080, p2160, matchLargest
    var id: String { rawValue }

    var label: String {
        switch self {
        case .p720: "720p"
        case .p1080: "1080p"
        case .p2160: "2160p (4K)"
        case .matchLargest: "Comme la plus grande image"
        }
    }

    /// Short side of the frame, in pixels; nil for « comme la plus grande image ».
    var shortSide: Int? {
        switch self {
        case .p720: 720
        case .p1080: 1080
        case .p2160: 2160
        case .matchLargest: nil
        }
    }
}

/// Shape of the slideshow frame. `auto` (the CLI's default) is 16:9, turned to the way most inputs face.
enum SlideshowAspect: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, r16x9, r4x3, r1x1, r9x16, r3x2, custom
    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: "Automatique (16:9 ou 9:16)"
        case .r16x9: "16:9"
        case .r4x3: "4:3"
        case .r1x1: "1:1"
        case .r9x16: "9:16"
        case .r3x2: "3:2"
        case .custom: "Personnalisé"
        }
    }

    var ratio: (w: Int, h: Int)? {
        switch self {
        case .r16x9: (16, 9)
        case .r4x3: (4, 3)
        case .r1x1: (1, 1)
        case .r9x16: (9, 16)
        case .r3x2: (3, 2)
        case .auto, .custom: nil
        }
    }
}

enum SlideshowFit: String, Codable, CaseIterable, Identifiable, Sendable {
    case fit, fill
    var id: String { rawValue }
    var label: String { self == .fit ? "Ajuster" : "Remplir" }
}

enum SlideshowCodec: String, Codable, CaseIterable, Identifiable, Sendable {
    case h264, h265
    var id: String { rawValue }
    var label: String { self == .h264 ? "H.264 (compatible partout)" : "HEVC (H.265, plus léger)" }
}

/// Diaporama 4b: each picture shown on the screen of a drawn phone, or of a mockup picture chosen by the user.
enum SlideshowDevice: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, phone, mockup
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: "Aucun"
        case .phone: "Téléphone"
        case .mockup: "Maquette"
        }
    }
}

enum SlideshowDeviceFinish: String, Codable, CaseIterable, Identifiable, Sendable {
    case black, silver, natural
    var id: String { rawValue }
    var label: String {
        switch self {
        case .black: "Noir"
        case .silver: "Argent"
        case .natural: "Titane"
        }
    }
    /// Frame colour (sRGB).
    var rgb: (r: Int, g: Int, b: Int) {
        switch self {
        case .black: (46, 46, 50)
        case .silver: (214, 215, 220)
        case .natural: (186, 178, 166)
        }
    }
}

enum SlideshowPhoneStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case island, punchHole
    var id: String { rawValue }
    var label: String { self == .island ? "Pilule" : "Poinçon" }
}

/// A rectangle of the frame, top-left origin, in pixels.
struct SlideshowRect: Equatable, Hashable, Sendable {
    var x: Int
    var y: Int
    var w: Int
    var h: Int
}

/// Everything drawn for one picture: where it goes, the rounded area that shows it and, with a device, the
/// device's outline.
struct SlideshowLayout: Equatable, Hashable, Sendable {
    var picture: SlideshowPlacement
    /// The rounded area the picture shows through (the picture itself without a device, the screen with one).
    var screen: SlideshowRect
    var screenRadius: Double
    /// The device's outline; nil without a device.
    var body: SlideshowRect?
    var bodyRadius = 0.0
    /// Width of the border around the screen.
    var bezel = 0.0
    /// The device lies on its side (wide picture): the camera is on the left.
    var landscape = false
    /// The device is a mockup picture (drawn from the file, not by Forma).
    var mockup = false

    /// Clips need a still laid over them (corners, device).
    var needsOverlay: Bool { body != nil || screenRadius >= 1 }
}

/// Where one picture sits in the frame: scaled to `scaleW × scaleH`, cut (centred) to `visibleW × visibleH`, its
/// top-left corner at `x, y`. All even, for 4:2:0 video.
struct SlideshowPlacement: Equatable, Hashable, Sendable {
    var scaleW: Int
    var scaleH: Int
    var visibleW: Int
    var visibleH: Int
    var x: Int
    var y: Int

    var isCropped: Bool { scaleW != visibleW || scaleH != visibleH }
}

enum SlideshowGeometry {
    static let frameRate = 30
    /// The most images and videos in one slideshow.
    static let maxItems = 500
    /// The most videos in one slideshow (each one is an input of the same ffmpeg run).
    static let maxClips = 50
    static let marginRange = 0.0...40.0
    static let cornerRange = 0.0...50.0
    /// Longest side and largest area of the frame (what H.264 hardware encoders take).
    static let maxSide = 4096
    static let maxArea = 3840 * 2160

    static func even(_ v: Double) -> Int { max(2, Int((v / 2).rounded()) * 2) }

    /// Ratio of the frame. `auto` is 16:9, turned to 9:16 when more inputs are taller than wide.
    static func ratio(_ aspect: SlideshowAspect, customW: Int, customH: Int, sizes: [CGSize]) -> (w: Int, h: Int) {
        switch aspect {
        case .custom: return (max(1, customW), max(1, customH))
        case .auto:
            let tall = sizes.filter { $0.height > $0.width }.count
            let wide = sizes.filter { $0.width > $0.height }.count
            return tall > wide ? (9, 16) : (16, 9)
        default: return aspect.ratio ?? (16, 9)
        }
    }

    /// Frame size in pixels. A preset gives the short side; « comme la plus grande image » makes the frame just big
    /// enough to show the largest input at its own size inside the margin. Capped for the encoder.
    static func canvas(ratio: (w: Int, h: Int), resolution: SlideshowResolution, largest: CGSize, marginPercent: Double) -> CGSize {
        let rw = Double(max(1, ratio.w)), rh = Double(max(1, ratio.h))
        var w: Double, h: Double
        if let short = resolution.shortSide.map(Double.init) {
            if rw >= rh { h = short; w = short * rw / rh } else { w = short; h = short * rh / rw }
        } else {
            let keep = max(0.2, 1 - 2 * clampMargin(marginPercent) / 100)
            let needW = max(2, largest.width) / keep, needH = max(2, largest.height) / keep
            w = max(needW, needH * rw / rh)
            h = w * rh / rw
        }
        let scale = min(1, Double(maxSide) / max(w, h), (Double(maxArea) / (w * h)).squareRoot())
        return CGSize(width: even(w * scale), height: even(h * scale))
    }

    static func clampMargin(_ m: Double) -> Double { min(max(m, marginRange.lowerBound), marginRange.upperBound) }
    static func clampCorner(_ c: Double) -> Double { min(max(c, cornerRange.lowerBound), cornerRange.upperBound) }

    /// Where a picture of `media` pixels goes in the frame. A margin of 10 % insets every edge by 10 % of the frame,
    /// leaving the picture 80 % of it. Fit shows all of it (the background fills the rest); fill covers the inset area
    /// and cuts what overflows, centred.
    static func placement(media: CGSize, canvas: CGSize, fit: SlideshowFit, marginPercent: Double) -> SlideshowPlacement {
        let m = clampMargin(marginPercent) / 100
        let boxW = canvas.width * (1 - 2 * m), boxH = canvas.height * (1 - 2 * m)
        let mw = max(1, media.width), mh = max(1, media.height)
        switch fit {
        case .fit:
            let s = min(boxW / mw, boxH / mh)
            let w = min(even(mw * s), Int(canvas.width)), h = min(even(mh * s), Int(canvas.height))
            return SlideshowPlacement(scaleW: w, scaleH: h, visibleW: w, visibleH: h,
                                      x: evenFloor((canvas.width - Double(w)) / 2), y: evenFloor((canvas.height - Double(h)) / 2))
        case .fill:
            let s = max(boxW / mw, boxH / mh)
            let vw = min(even(boxW), Int(canvas.width)), vh = min(even(boxH), Int(canvas.height))
            let sw = max(vw, even(mw * s)), sh = max(vh, even(mh * s))
            return SlideshowPlacement(scaleW: sw, scaleH: sh, visibleW: vw, visibleH: vh,
                                      x: evenFloor((canvas.width - Double(vw)) / 2), y: evenFloor((canvas.height - Double(vh)) / 2))
        }
    }

    private static func evenFloor(_ v: Double) -> Int { max(0, Int(v / 2) * 2) }

    /// Corner radius in pixels: a percentage of the visible picture's short side (50 % makes a pill).
    static func cornerRadius(percent: Double, placement p: SlideshowPlacement) -> Double {
        clampCorner(percent) / 100 * Double(min(p.visibleW, p.visibleH))
    }

    // MARK: Device (4b)

    /// Screen of the drawn phone: 9 × 19.5, turned like the picture.
    static let phoneScreenRatio = 19.5 / 9
    /// Border around the screen, as a share of the screen's short side.
    static let phoneBezel = 0.05
    /// Corners of the screen, as a share of its short side.
    static let phoneScreenCorner = 0.14
    /// With a device, at least this margin, so it never touches the edges.
    static let deviceMinimumMargin = 5.0

    /// Where a picture goes: on its own (rounded by `cornerPercent`) or on the screen of a device, which then takes
    /// the place of the picture (fit or fill apply inside the screen; the corners are the device's). A mockup needs
    /// `mockup` (its size and screen); without it, the picture goes on its own.
    static func layout(media: CGSize, canvas: CGSize, fit: SlideshowFit, marginPercent: Double, cornerPercent: Double,
                       device: SlideshowDevice, mockup: SlideshowMockup? = nil) -> SlideshowLayout {
        if device == .mockup, let mockup {
            return mockupLayout(media: media, canvas: canvas, fit: fit, marginPercent: marginPercent, mockup: mockup)
        }
        guard device == .phone else {
            let p = placement(media: media, canvas: canvas, fit: fit, marginPercent: marginPercent)
            return SlideshowLayout(picture: p, screen: SlideshowRect(x: p.x, y: p.y, w: p.visibleW, h: p.visibleH),
                                   screenRadius: cornerRadius(percent: cornerPercent, placement: p))
        }
        let landscape = media.width > media.height
        // Body in units of the screen's short side.
        let long = phoneScreenRatio + 2 * phoneBezel, short = 1 + 2 * phoneBezel
        let shape = landscape ? CGSize(width: long, height: short) : CGSize(width: short, height: long)
        let body = placement(media: shape, canvas: canvas, fit: .fit, marginPercent: max(marginPercent, deviceMinimumMargin))
        let unit = Double(landscape ? body.visibleH : body.visibleW) / short
        let bezel = max(2, even(phoneBezel * unit))
        let screen = SlideshowRect(x: body.x + bezel, y: body.y + bezel, w: max(2, body.visibleW - 2 * bezel), h: max(2, body.visibleH - 2 * bezel))
        var picture = placement(media: media, canvas: CGSize(width: screen.w, height: screen.h), fit: fit, marginPercent: 0)
        picture.x += screen.x
        picture.y += screen.y
        let radius = phoneScreenCorner * Double(min(screen.w, screen.h))
        return SlideshowLayout(picture: picture, screen: screen, screenRadius: radius,
                               body: SlideshowRect(x: body.x, y: body.y, w: body.visibleW, h: body.visibleH),
                               bodyRadius: radius + Double(bezel), bezel: Double(bezel), landscape: landscape)
    }

    /// A mockup picture, upright as it is (never turned), fitted inside the margin; the picture fits or fills its
    /// screen. The screen is rounded outwards to even pixels, so a filled picture always covers it.
    static func mockupLayout(media: CGSize, canvas: CGSize, fit: SlideshowFit, marginPercent: Double, mockup m: SlideshowMockup) -> SlideshowLayout {
        let body = placement(media: CGSize(width: max(1, m.width), height: max(1, m.height)), canvas: canvas, fit: .fit,
                             marginPercent: marginPercent)
        let sx = Double(body.visibleW) / Double(max(1, m.width)), sy = Double(body.visibleH) / Double(max(1, m.height))
        let s = m.screen
        let x0 = evenFloor(Double(body.x) + Double(s.x) * sx), y0 = evenFloor(Double(body.y) + Double(s.y) * sy)
        let x1 = min(Int(canvas.width), evenCeil(Double(body.x) + Double(s.x + s.width) * sx))
        let y1 = min(Int(canvas.height), evenCeil(Double(body.y) + Double(s.y + s.height) * sy))
        let screen = SlideshowRect(x: x0, y: y0, w: max(2, x1 - x0), h: max(2, y1 - y0))
        var picture = placement(media: media, canvas: CGSize(width: screen.w, height: screen.h), fit: fit, marginPercent: 0)
        picture.x += screen.x
        picture.y += screen.y
        return SlideshowLayout(picture: picture, screen: screen, screenRadius: s.cornerRadius * min(sx, sy),
                               body: SlideshowRect(x: body.x, y: body.y, w: body.visibleW, h: body.visibleH), mockup: true)
    }

    private static func evenCeil(_ v: Double) -> Int { Int((v / 2).rounded(.up)) * 2 }

    // MARK: ffmpeg filters

    /// Video of one clip on the frame: picture scaled, cut, put on the background at its place, 30 im/s, exactly
    /// `duration` seconds. With rounded corners, `overlayInput` is a still of the frame (background outside the
    /// rounded picture, transparent inside) laid on top. `fix` squares the pixels first, and brings HDR colours to
    /// SDR once the picture has its final size (4 times fewer pixels to convert for a 4K clip in a 1080p film).
    static func clipVideoFilter(input: Int, placement p: SlideshowPlacement, canvas: CGSize, background: String,
                                overlayInput: Int?, duration: Double, label: String, fix: VideoFix = VideoFix()) -> String {
        let d = seconds(duration)
        var chain = "[\(input):v]setpts=PTS-STARTPTS,"
        if let head = fix.head { chain += head + "," }
        chain += "scale=\(p.scaleW):\(p.scaleH):flags=lanczos" + (fix.scaleColors ?? "")
        if p.isCropped { chain += ",crop=\(p.visibleW):\(p.visibleH)" }
        chain += ",setsar=1,fps=\(frameRate)"
        if let sdr = fix.toSDR { chain += "," + sdr }
        chain += ",pad=\(Int(canvas.width)):\(Int(canvas.height)):\(p.x):\(p.y):color=\(background)"
        let tail = "format=yuv420p,tpad=stop_mode=clone:stop_duration=1,trim=duration=\(d),setpts=PTS-STARTPTS[\(label)]"
        if let o = overlayInput {
            return chain + "[\(label)b];[\(label)b][\(o):v]overlay=0:0:format=auto," + tail
        }
        return chain + "," + tail
    }

    /// Video of a run of stills (one concat-demuxer input, each still already drawn on the frame), 30 im/s,
    /// exactly `duration` seconds.
    static func stillsVideoFilter(input: Int, secondsPerImage: Double, duration: Double, label: String) -> String {
        // Colour conversion first, once per still; fps then repeats the converted frames.
        "[\(input):v]scale=in_range=full:in_color_matrix=bt601:out_range=limited:out_color_matrix=bt709,format=yuv420p,setsar=1,"
            + "fps=\(frameRate),tpad=stop_mode=clone:stop_duration=\(seconds(secondsPerImage + 1)),"
            + "trim=duration=\(seconds(duration)),setpts=PTS-STARTPTS[\(label)]"
    }

    /// Sound of one clip, brought to 48 kHz stereo and made exactly `duration` seconds (silence after a short track).
    static func clipAudioFilter(input: Int, duration: Double, label: String) -> String {
        "[\(input):a]asetpts=PTS-STARTPTS,aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo,"
            + "apad,atrim=duration=\(seconds(duration)),asetpts=PTS-STARTPTS[\(label)]"
    }

    /// Silence for a run of stills or a clip without sound.
    static func silence(duration: Double, label: String) -> String {
        "aevalsrc=0:c=stereo:s=48000:d=\(seconds(duration)),aformat=sample_fmts=fltp:channel_layouts=stereo[\(label)]"
    }

    static func seconds(_ v: Double) -> String { String(format: "%.3f", max(0, v)) }
}

/// `#RRGGBB` or `#RGB` → its components (0…255 or 0…1), normalised text, or ffmpeg's `0xRRGGBB`.
enum HexColor {
    static func parse(_ text: String) -> (r: Int, g: Int, b: Int)? {
        var s = text.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() } else if s.lowercased().hasPrefix("0x") { s.removeFirst(2) }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = Int(s, radix: 16) else { return nil }
        return ((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF)
    }

    /// Normalised `#RRGGBB` (upper case), or nil.
    static func normalized(_ text: String) -> String? {
        parse(text).map { String(format: "#%02X%02X%02X", $0.r, $0.g, $0.b) }
    }

    static func ffmpeg(_ text: String) -> String {
        let c = parse(text) ?? (0, 0, 0)
        return String(format: "0x%02X%02X%02X", c.r, c.g, c.b)
    }

    /// Components from 0 to 1 (Core Graphics, AppKit).
    static func unit(_ text: String) -> (r: Double, g: Double, b: Double)? {
        parse(text).map { (Double($0.r) / 255, Double($0.g) / 255, Double($0.b) / 255) }
    }

    /// `#RRGGBB` from components between 0 and 1.
    static func string(r: Double, g: Double, b: Double) -> String {
        func c(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }
}

// MARK: - Labels

enum MediaFormatting {
    static func fps(_ rational: String?) -> Double {
        guard let r = rational else { return 0 }
        let parts = r.split(separator: "/").compactMap { Double($0) }
        if parts.count == 2 { return parts[1] > 0 ? parts[0] / parts[1] : 0 }
        return parts.first ?? 0
    }

    static func fpsLabel(_ fps: Double) -> String {
        let rounded = (fps * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.2f", rounded).replacingOccurrences(of: ".", with: ",")
    }

    static func kHz(_ rate: Int) -> String {
        let k = Double(rate) / 1000
        return (k == k.rounded() ? String(Int(k)) : String(format: "%.1f", k).replacingOccurrences(of: ".", with: ",")) + " kHz"
    }

    static func channels(_ n: Int) -> String {
        switch n {
        case 1: "mono"
        case 2: "stéréo"
        case 6: "5.1"
        case 8: "7.1"
        default: "\(n) canaux"
        }
    }

    /// `0:42`, `12:05`, `1:02:03`.
    static func duration(_ seconds: Double) -> String {
        let t = Int(max(0, seconds).rounded())
        let h = t / 3600, m = (t % 3600) / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// `12,5 s` for short lengths (trims), with one decimal.
    static func shortSeconds(_ seconds: Double) -> String {
        String(format: "%.1f s", seconds).replacingOccurrences(of: ".", with: ",")
    }
}
