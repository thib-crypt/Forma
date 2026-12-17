import Foundation

/// Audio & video through FFmpeg, tuned for Apple Silicon: VideoToolbox decode + encode (media engines),
/// AudioToolbox AAC, instant remux when no re-encode is needed, automatic software fallback.
enum MediaEngine {

    struct Job: Sendable {
        var input: URL
        var inputKind: MediaKind
        var format: FormatDescriptor
        var video: VideoSettings
        var audio: AudioSettings
        var image: ImageSettings        // watermark / metadata
        var mode: ProcessMode
        var compress: Bool
        var near: URL
        /// Subtitles attached to this video in Convertir: they replace the sidecar file and its burn setting.
        var subtitle: SubtitleAttachment? = nil
        /// The copy of the subtitles that ffmpeg reads (`subtitleCopy`), set by `process` for the time of the job.
        var subtitleCopy: URL? = nil

        /// Burned into the picture: the row's own choice, else Réglages › Vidéo.
        var burnsSubtitles: Bool { subtitle?.burn ?? video.burnSubtitles }
    }

    // MARK: Probe

    struct Probe: Sendable {
        var duration: Double = 0
        var videoCodec: String?
        var width = 0, height = 0
        var fps: Double = 0
        var audioCodec: String?
        var audioChannels = 0
        var sampleRate = 0
        var hasCoverArt = false
        var hasSubtitles = false
        var bitrate = 0
        var tags: [String: String] = [:]
    }

    static func probe(_ url: URL) async -> Probe {
        var p = Probe()
        guard Tool.ffprobe.isAvailable,
              let r = try? await ProcessRunner.run(Tool.ffprobe.path!, ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path], timeout: 30),
              let json = try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any] else { return p }
        if let f = json["format"] as? [String: Any] {
            p.duration = Double(f["duration"] as? String ?? "") ?? 0
            p.bitrate = Int(f["bit_rate"] as? String ?? "") ?? 0
            p.tags = (f["tags"] as? [String: String]) ?? [:]
        }
        for s in (json["streams"] as? [[String: Any]]) ?? [] {
            let type = s["codec_type"] as? String
            let disp = s["disposition"] as? [String: Any]
            let attached = (disp?["attached_pic"] as? Int) == 1
            if type == "video" && attached { p.hasCoverArt = true; continue }
            if type == "video" && p.videoCodec == nil {
                p.videoCodec = s["codec_name"] as? String
                p.width = s["width"] as? Int ?? 0
                p.height = s["height"] as? Int ?? 0
                if let r = s["avg_frame_rate"] as? String {
                    let parts = r.split(separator: "/").compactMap { Double($0) }
                    if parts.count == 2, parts[1] > 0 { p.fps = parts[0] / parts[1] }
                }
                if p.duration == 0 { p.duration = Double(s["duration"] as? String ?? "") ?? 0 }
            } else if type == "audio" && p.audioCodec == nil {
                p.audioCodec = s["codec_name"] as? String
                p.audioChannels = s["channels"] as? Int ?? 0
                p.sampleRate = Int(s["sample_rate"] as? String ?? "") ?? 0
                if p.duration == 0 { p.duration = Double(s["duration"] as? String ?? "") ?? 0 }
            } else if type == "subtitle" { p.hasSubtitles = true }
        }
        return p
    }

    // MARK: Entry

    static func process(_ job: Job, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard Tool.ffmpeg.isAvailable else { throw ToolError("FFmpeg n'est pas installé — `brew install ffmpeg`.") }
        if let s = job.subtitle, !FileManager.default.fileExists(atPath: s.url.path) {
            throw ToolError("Les sous-titres « \(s.url.lastPathComponent) » n'existent plus. Retirez-les ou choisissez-en d'autres dans les options de la vidéo.")
        }
        let info = await probe(job.input)
        if job.format.kind == .audio && info.audioCodec == nil && job.inputKind == .video {
            throw ToolError("Cette vidéo n'a pas de piste audio à extraire.")
        }
        // ffmpeg reads a UTF-8 copy of the subtitles under a plain name, removed whatever happens (stop included).
        var job = job
        job.subtitleCopy = try subtitleCopy(job)
        defer { if let copy = job.subtitleCopy { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) } }
        let out = OutputResolver.tempURL(ext: job.format.ext, near: job.near)
        let duration = max(0.01, effectiveDuration(info.duration, job.video))

        // 1) Instant remux when possible (MOV → MP4, MKV → MP4 …)
        if let remux = remuxArguments(job, info: info, out: out) {
            if (try? await run(remux, duration: duration, progress: progress)) != nil, out.fileSize > 0 { return out }
            try? FileManager.default.removeItem(at: out)
        }
        // 2) Hardware encode, 3) software fallback
        let hw = job.video.hardwareAcceleration
        do {
            try await encode(try arguments(job, info: info, out: out, hardware: hw), out: out, duration: duration, progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard hw, job.format.kind == .video else { throw error }
            try? FileManager.default.removeItem(at: out)
            progress(0)
            try await encode(try arguments(job, info: info, out: out, hardware: false), out: out, duration: duration, progress: progress)
        }
        guard out.fileSize > 0 else { throw ToolError("Le fichier de sortie n'a pas été créé.") }
        return out
    }

    static func effectiveDuration(_ d: Double, _ v: VideoSettings) -> Double {
        var d = d
        if let e = v.trimEnd { d = min(d, e) }
        if let s = v.trimStart { d -= s }
        return d / max(0.25, v.playbackSpeed)
    }

    private static func run(_ args: [String], duration: Double, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let ffmpeg = Tool.ffmpeg.path else {
            throw ToolError("\(Tool.ffmpeg.label) n'est pas installé — `brew install \(Tool.ffmpeg.brewFormula)`")
        }
        let r = try await ProcessRunner.run(ffmpeg, args, timeout: 6 * 3600) { line in
            if line.hasPrefix("out_time_us=") || line.hasPrefix("out_time_ms="), let v = Double(line.split(separator: "=").last ?? "") {
                progress(min(0.99, (v / 1_000_000) / duration))
            }
        }
        try Task.checkCancellation()
        guard r.status == 0 else {
            if args.contains("aac_at"), AudioEncoderLimits.appleAACRefused(stderr: r.stderr) { throw AppleAACRefused() }
            throw ToolError(ProcessRunner.humanize(tool: .ffmpeg, stderr: r.stderr, status: r.status))
        }
    }

    /// Apple's AAC encoder would not open for this sound (a sample rate or channel count it does not take).
    private struct AppleAACRefused: Error {}

    /// One encode. When Apple's AAC encoder refuses the sound, once more with ffmpeg's own AAC encoder.
    private static func encode(_ args: [String], out: URL, duration: Double, progress: @escaping @Sendable (Double) -> Void) async throws {
        do {
            try await run(args, duration: duration, progress: progress)
        } catch is AppleAACRefused {
            try? FileManager.default.removeItem(at: out)
            progress(0)
            try await run(AudioEncoderLimits.nativeAAC(args), duration: duration, progress: progress)
        }
    }

    // MARK: Remux

    static func remuxArguments(_ job: Job, info: Probe, out: URL) -> [String]? {
        guard job.mode == .convert, !job.compress, job.format.kind == .video,
              case .video(let container, let forcedV, let forcedA, let extra) = job.format.writer,
              let vcodec = info.videoCodec, job.video.resolution == .original, job.video.frameRate == nil,
              job.video.playbackSpeed == 1, job.video.trimStart == nil, job.video.trimEnd == nil,
              !job.burnsSubtitles, job.image.watermark.resolved?.applyToVideos != true else { return nil }
        if let forcedV, normalizedCodec(forcedV) != vcodec { return nil }
        let ok: [String: Set<String>] = [
            "mp4": ["h264", "hevc", "av1", "mpeg4"], "mov": ["h264", "hevc", "prores", "mpeg4", "mjpeg"], "ipod": ["h264", "hevc"],
            "matroska": ["h264", "hevc", "av1", "vp9", "vp8", "mpeg4", "mpeg2video", "prores", "theora"], "webm": ["vp8", "vp9", "av1"],
            "mpegts": ["h264", "hevc", "mpeg2video"], "avi": ["h264", "mpeg4", "mjpeg"], "flv": ["h264"], "f4v": ["h264"],
            "3gp": ["h264"], "3g2": ["h264"],
        ]
        guard let c = container, ok[c]?.contains(vcodec) == true else { return nil }
        var args = ["-hide_banner", "-nostdin", "-y", "-progress", "pipe:1", "-nostats", "-i", job.input.path]
        // A subtitle track (the row's, else the sidecar file) goes in as is: the streams are still copied.
        let softSub = subtitleInput(job).flatMap { url in softSubtitleCodec(container: c).map { (url, $0) } }
        if let softSub { args += ["-i", softSub.0.path] }
        args += ["-map", "0:v:0", "-map", "0:a:0?", "-c:v", "copy"]
        let audioOK: [String: Set<String>] = ["mp4": ["aac", "mp3", "alac", "ac3", "eac3", "opus", "flac"], "mov": ["aac", "mp3", "alac", "pcm_s16le", "pcm_s24le", "ac3"],
                                              "ipod": ["aac", "alac"], "matroska": [], "webm": ["opus", "vorbis"], "mpegts": ["aac", "mp3", "ac3", "mp2"]]
        if forcedA == "-" { args += ["-an"] }
        else if let a = info.audioCodec, c == "matroska" || audioOK[c]?.contains(a) == true { args += ["-c:a", "copy"] }
        else { args += audioCodecArgs(defaultAudio(container: c, forced: forcedA), settings: job.audio, bitrate: job.video.audioBitrate,
                                      sampleRate: info.sampleRate, channels: info.audioChannels) }
        if let softSub { args += ["-map", "1:s", "-c:s", softSub.1] }
        if vcodec == "hevc" && ["mp4", "mov", "ipod"].contains(c) { args += ["-tag:v", "hvc1"] }
        args += metadataArgs(job.image)
        args += extra.filter { $0 != "-tag:v" && $0 != "hvc1" }
        args += ["-f", c, out.path]
        return args
    }

    /// The subtitles of a video: those attached to its row, else the sidecar file (movie.srt / movie.vtt / movie.fr.srt …).
    static func subtitleFile(_ job: Job) -> URL? {
        job.subtitle?.url ?? (job.video.autoAttachSubtitles ? sidecarSubtitle(for: job.input) : nil)
    }

    /// What ffmpeg reads: the copy made by `process`, else the file itself (arguments built only to be looked at).
    static func subtitleInput(_ job: Job) -> URL? {
        job.subtitleCopy ?? subtitleFile(job)
    }

    /// The subtitles of a video output, ready for ffmpeg: read in any encoding and written as UTF-8 under a plain name
    /// (`subtitles.srt`) in a new temporary folder, so neither an accented line nor the user's path ("L'été.srt",
    /// "a=b", "c:d") can trip ffmpeg. A track of a trimmed or faster video is retimed to follow it (SRT and WebVTT);
    /// ASS and SSA cannot be, so they are refused as a track there. Nil when the output takes no subtitles. The caller
    /// removes the folder.
    static func subtitleCopy(_ job: Job) throws -> URL? {
        guard case .video(let container, _, _, _) = job.format.writer, let source = subtitleFile(job) else { return nil }
        let v = job.video
        let ext = source.pathExtension.lowercased()
        let retime = !job.burnsSubtitles && softSubtitleCodec(container: container) != nil
            && SubtitleFile.needsRetiming(start: v.trimStart, end: v.trimEnd, speed: v.playbackSpeed)
        if retime && (ext == "ass" || ext == "ssa") {
            throw ToolError("Les sous-titres « \(source.lastPathComponent) » (\(ext.uppercased())) ne peuvent pas suivre une découpe ou un changement de vitesse en piste séparée. Incrustez-les dans l'image (options de la vidéo, ou Réglages › Vidéo), ou retirez la découpe et la vitesse.")
        }
        let data: Data
        do { data = try Data(contentsOf: source) } catch {
            throw ToolError("Impossible de lire les sous-titres « \(source.lastPathComponent) » : \(error.localizedDescription)")
        }
        var text = SubtitleFile.decode(data).text
        if retime {
            text = SubtitleFile.retime(text, vtt: ext == "vtt", start: v.trimStart ?? 0, end: v.trimEnd, speed: v.playbackSpeed)
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("forma-subtitles-\(UUID().uuidString)", isDirectory: true)
        let copy = folder.appendingPathComponent(SubtitleFile.copyName(for: source))
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: copy, atomically: false, encoding: .utf8)
        } catch {
            try? fm.removeItem(at: folder)
            throw ToolError("Impossible de préparer les sous-titres « \(source.lastPathComponent) » : \(error.localizedDescription)")
        }
        return copy
    }

    /// The text codec of a subtitle track in a container, nil when it has none.
    static func softSubtitleCodec(container: String?) -> String? {
        ["mp4": "mov_text", "mov": "mov_text", "ipod": "mov_text", "matroska": "srt", "webm": "webvtt"][container ?? ""]
    }

    static func normalizedCodec(_ c: String) -> String {
        ["libx264": "h264", "libx265": "hevc", "libvpx-vp9": "vp9", "libtheora": "theora", "prores": "prores", "vp9": "vp9", "h264": "h264", "hevc": "hevc"][c] ?? c
    }

    // MARK: Full encode

    static func arguments(_ job: Job, info: Probe, out: URL, hardware: Bool) throws -> [String] {
        var a = ["-hide_banner", "-nostdin", "-y", "-progress", "pipe:1", "-nostats"]
        let isVideoIn = job.inputKind == .video
        if isVideoIn && hardware { a += ["-hwaccel", "videotoolbox"] }
        if let s = job.video.trimStart, s > 0 { a += ["-ss", String(format: "%.3f", s)] }
        if let e = job.video.trimEnd { a += ["-to", String(format: "%.3f", e)] }
        a += ["-i", job.input.path]
        var inputCount = 1

        switch job.format.writer {
        case .animated(let kind):
            a += animatedArgs(kind: kind, job: job)
            a += [out.path]
            return a

        case .audio(let codec, let muxer, let extra):
            // Cover art: keep the embedded one, or take the first listed file of the source folder (cover.jpg…).
            // With « ignorer si déjà présente » off, the folder's picture replaces the embedded one.
            let coverCapable = CoverArtNames.formats.contains(job.format.id)
            let hasArt = info.hasCoverArt && !isVideoIn
            var coverInput: Int?
            if coverCapable, job.audio.embedCoverArt, !hasArt || !job.audio.skipIfArtwork,
               let cover = folderCover(near: job.input, names: CoverArtNames.names(from: job.audio.coverArtNames)) {
                a += ["-i", cover.path]; coverInput = inputCount; inputCount += 1
            }
            a += ["-map", "0:a:0"]
            if coverCapable && hasArt && coverInput == nil {
                a += ["-map", "0:v?", "-c:v", "copy", "-disposition:v:0", "attached_pic"]
            } else if let ci = coverInput {
                a += ["-map", "\(ci):v", "-c:v", job.format.id == "FLAC" ? "png" : "mjpeg", "-disposition:v:0", "attached_pic"]
            } else {
                a += ["-vn"]
            }
            a += audioCodecArgs(codec, settings: job.audio, bitrate: nil, compress: job.compress,
                                sampleRate: job.audio.sampleRate ?? (codec == "libopus" ? 48_000 : info.sampleRate),
                                channels: job.audio.effectiveMono ? 1 : info.audioChannels)
            var af: [String] = []
            if job.video.playbackSpeed != 1 { af += atempo(job.video.playbackSpeed) }
            if job.audio.normalize { af.append("loudnorm=I=-16:TP=-1.5:LRA=11") }
            if !af.isEmpty { a += ["-af", af.joined(separator: ",")] }
            if let sr = job.audio.sampleRate { a += ["-ar", "\(sr)"] }
            else if codec == "libopus" { a += ["-ar", "48000"] }
            if job.audio.effectiveMono { a += ["-ac", "1"] }
            a += metadataArgs(job.image)
            a += extra
            if let muxer { a += ["-f", muxer] }
            a += [out.path]
            return a

        case .video(let container, let forcedV, let forcedA, let extra):
            let sub = subtitleInput(job)
            let burn = job.burnsSubtitles
            var subInput: Int?
            if let sub, !burn { a += ["-i", sub.path]; subInput = inputCount; inputCount += 1 }
            var wmInput: Int?
            let mark = job.image.watermark.resolved.flatMap { $0.applyToVideos ? $0 : nil }
            if let mark, FileManager.default.fileExists(atPath: mark.imagePath) {
                a += ["-i", mark.imagePath]; wmInput = inputCount; inputCount += 1
            }

            // Video filters
            var vf: [String] = []
            if burn, let sub {
                // On the source's timeline: before a speed change, and shifted by a trimmed start (`-ss` before `-i`
                // starts the frames at 0). SRT/VTT take the style of Réglages › Vidéo; ASS/SSA keep their own.
                let shift = job.video.trimStart.flatMap { $0 > 0 ? $0 : nil }
                if let shift { vf.append(String(format: "setpts=PTS+%.3f/TB", shift)) }
                var style = ""
                if ["srt", "vtt"].contains(sub.pathExtension.lowercased()) {
                    var forced = job.video.subtitleStyle.forceStyle
                    if let font = (try? String(contentsOf: sub, encoding: .utf8)).flatMap(SubtitleFile.burnFont(for:)) {
                        forced += ",FontName=\(font)"
                    }
                    style = ":force_style='\(forced)'"
                }
                vf.append("subtitles=filename=\(SubtitleFile.filterValue(sub.path))" + style)
                if shift != nil { vf.append("setpts=PTS-STARTPTS") }
            }
            if let h = job.video.resolution.height, info.height > h { vf.append("scale=-2:\(h):flags=lanczos") }
            if let fps = job.video.frameRate, info.fps == 0 || Double(fps) < info.fps { vf.append("fps=\(fps)") }
            if job.video.playbackSpeed != 1 { vf.append("setpts=PTS/\(job.video.playbackSpeed)") }
            let codecName = videoEncoder(job: job, forced: forcedV, hardware: hardware)
            if codecName == "libx264" || codecName == "h264_videotoolbox" || codecName == "mpeg2video" || codecName == "wmv2" { vf.append("format=yuv420p") }

            if let wi = wmInput, let w = mark {
                let base = vf.isEmpty ? "[0:v]null" : "[0:v]" + vf.joined(separator: ",")
                let (x, y) = overlayPosition(w)
                let alpha = "[\(wi):v]format=rgba,colorchannelmixer=aa=\(w.opacity)[wm0]"
                let fc: String
                if let scale = w.scale {
                    // In scale2ref, iw / ih are the video's (the reference) and mdar the watermark's own aspect ratio:
                    // a share of the video's height (or width), never distorted.
                    let size = w.scaleBase == .height ? "w=oh*mdar:h=ih*\(scale)" : "w=iw*\(scale):h=ow/mdar"
                    fc = "\(base)[base];\(alpha);[wm0][base]scale2ref=\(size)[wm][b2];[b2][wm]overlay=\(x):\(y)[vout]"
                } else {
                    fc = "\(base)[base];\(alpha);[base][wm0]overlay=\(x):\(y)[vout]"
                }
                a += ["-filter_complex", fc, "-map", "[vout]"]
            } else {
                a += ["-map", "0:v:0"]
                if !vf.isEmpty { a += ["-vf", vf.joined(separator: ",")] }
            }
            a += videoCodecArgs(codecName, job: job)

            // Audio
            let audioCodec = defaultAudio(container: container ?? "mp4", forced: forcedA)
            if job.video.removeAudio || forcedA == "-" || info.audioCodec == nil {
                a += ["-an"]
            } else {
                a += ["-map", "0:a:0?"]
                a += audioCodecArgs(audioCodec, settings: job.audio, bitrate: job.video.audioBitrate,
                                    sampleRate: info.sampleRate, channels: info.audioChannels)
                if job.video.playbackSpeed != 1 { a += ["-af", atempo(job.video.playbackSpeed).joined(separator: ",")] }
            }
            // Soft subtitles
            if let si = subInput, let sc = softSubtitleCodec(container: container) {
                a += ["-map", "\(si):s", "-c:s", sc]
            }
            a += metadataArgs(job.image) + ["-max_muxing_queue_size", "4096"]
            if (codecName.contains("hevc") || codecName == "libx265"), ["mp4", "mov", "ipod"].contains(container ?? "") { a += ["-tag:v", "hvc1"] }
            a += extra.filter { $0 != "-tag:v" && $0 != "hvc1" }
            if let container { a += ["-f", container] }
            a += [out.path]
            return a

        default:
            throw ToolError("Format de sortie incompatible avec ce média.")
        }
    }

    static func videoEncoder(job: Job, forced: String?, hardware: Bool) -> String {
        let codec: VideoCodec?
        switch forced {
        case nil: codec = job.compress ? job.video.effectiveCodec : job.video.codec
        case "h264": codec = .h264
        case "hevc": codec = .hevc
        case "vp9": codec = .vp9
        case "prores": codec = .prores
        default: return forced!
        }
        guard let codec else { return "libx264" }
        if hardware, let hw = codec.hardware { return hw }
        return codec.software
    }

    static func videoCodecArgs(_ enc: String, job: Job) -> [String] {
        let q = job.compress ? job.video.effectiveQuality : max(job.video.quality, 70)
        let speed = job.video.speed
        switch enc {
        case "h264_videotoolbox", "hevc_videotoolbox":
            // Constant-quality mode of Apple's media engine; realtime off for best quality.
            var a = ["-c:v", enc, "-q:v", "\(max(1, min(100, q)))", "-allow_sw", "1", "-realtime", "0"]
            if enc == "hevc_videotoolbox" { a += ["-profile:v", "main"] }
            return a
        case "prores_videotoolbox": return ["-c:v", enc, "-profile:v", "2"]
        case "prores_ks": return ["-c:v", enc, "-profile:v", "2", "-vendor", "apl0"]
        case "libx264": return ["-c:v", enc, "-crf", "\(Int(40 - Double(q) * 0.24))", "-preset", speed.rawValue]
        case "libx265": return ["-c:v", enc, "-crf", "\(Int(42 - Double(q) * 0.24))", "-preset", speed.rawValue, "-x265-params", "log-level=error"]
        case "libsvtav1": return ["-c:v", enc, "-crf", "\(Int(55 - Double(q) * 0.33))", "-preset", "\(speed.svtPreset)"]
        case "libvpx-vp9": return ["-c:v", enc, "-crf", "\(Int(55 - Double(q) * 0.3))", "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "\(speed.vpxSpeed)"]
        case "libtheora": return ["-c:v", enc, "-q:v", "\(max(1, min(10, q / 10)))"]
        default: return ["-c:v", enc, "-q:v", "\(max(2, min(31, Int(31 - Double(q) * 0.29))))"]
        }
    }

    static func defaultAudio(container: String, forced: String?) -> String {
        if let forced, forced != "-" { return forced }
        switch container {
        case "webm", "ogg": return "libopus"
        case "matroska": return "libopus"
        case "mpegts": return "aac"
        default: return "aac_at"
        }
    }

    /// `sampleRate` and `channels`: those of the encoded sound when known (0 otherwise), to keep Apple's AAC encoder
    /// within the bitrates it takes.
    static func audioCodecArgs(_ codec: String, settings s: AudioSettings, bitrate: Int?, compress: Bool = false,
                               sampleRate: Int = 0, channels: Int = 0) -> [String] {
        var br = bitrate ?? s.effectiveBitrate
        if codec == "aac_at" { br = AudioEncoderLimits.appleAACBitrate(br, sampleRate: sampleRate, channels: channels) }
        var a = ["-c:a", codec]
        switch codec {
        case "libmp3lame":
            switch s.mode {
            case .cbr: a += ["-b:a", "\(br)k"]
            case .abr: a += ["-b:a", "\(br)k", "-abr", "1"]
            case .vbr: a += ["-q:a", "\(max(0, min(9, Int((320 - Double(br)) / 32))))"]
            }
        case "aac_at", "aac":
            a += ["-b:a", "\(br)k"]
            if codec == "aac_at" { a += ["-aac_at_mode", s.mode == .cbr ? "cbr" : s.mode == .abr ? "abr" : "cvbr", "-aac_at_quality", "0"] }
        case "libopus": a += ["-b:a", "\(min(br, 256))k", "-vbr", s.mode == .cbr ? "off" : s.mode == .abr ? "constrained" : "on"]
        case "libvorbis":
            if s.mode == .vbr { a += ["-q:a", "\(max(0, min(10, br / 32)))"] } else { a += ["-b:a", "\(br)k"] }
        case "ac3", "eac3", "mp2", "wmav2", "dca": a += ["-b:a", "\(max(br, codec == "dca" ? 768 : 96))k"]
        default: break // lossless / PCM
        }
        return a
    }

    static func atempo(_ speed: Double) -> [String] {
        var s = speed, parts: [String] = []
        while s > 2 { parts.append("atempo=2.0"); s /= 2 }
        while s < 0.5 { parts.append("atempo=0.5"); s /= 0.5 }
        parts.append("atempo=\(String(format: "%.4f", s))")
        return parts
    }

    static func scaleFilter(width: Int?) -> String {
        guard let width else { return "" }
        return "scale='min(\(width),iw)':-2:flags=lanczos,"
    }

    static func animatedArgs(kind: String, job: Job) -> [String] {
        let v = job.video
        var pre = "fps=\(v.gifFPS),scale='min(\(v.gifWidth),iw)':-2:flags=lanczos"
        if v.playbackSpeed != 1 { pre = "setpts=PTS/\(v.playbackSpeed)," + pre }
        switch kind {
        case "gif":
            return ["-filter_complex", "[0:v]\(pre),split[a][b];[a]palettegen=max_colors=\(v.gifColors):stats_mode=diff[p];[b][p]paletteuse=dither=sierra2_4a:diff_mode=rectangle",
                    "-loop", v.gifLoop ? "0" : "-1", "-an"]
        case "webp":
            return ["-vf", pre, "-c:v", "libwebp_anim", "-quality", "\(job.compress ? job.image.quality() : 80)", "-compression_level", "6", "-loop", v.gifLoop ? "0" : "1", "-an"]
        default:
            return ["-vf", pre, "-f", "apng", "-plays", v.gifLoop ? "0" : "1", "-an"]
        }
    }

    /// Overlay position of a library watermark (a tiled one is centered in videos).
    static func overlayPosition(_ w: WatermarkPreset) -> (String, String) {
        let mx: String, my: String
        switch w.marginUnit {
        case .pixels: mx = "\(Int(w.marginX.rounded()))"; my = "\(Int(w.marginY.rounded()))"
        case .percent: mx = "min(main_w\\,main_h)*\(w.marginX / 100)"; my = "min(main_w\\,main_h)*\(w.marginY / 100)"
        }
        let column = w.tiled ? 1 : w.anchor.column, row = w.tiled ? 1 : w.anchor.row
        let x = column == 0 ? mx : column == 1 ? "(main_w-overlay_w)/2" : "main_w-overlay_w-\(mx)"
        let y = row == 0 ? my : row == 1 ? "(main_h-overlay_h)/2" : "main_h-overlay_h-\(my)"
        return (x, y)
    }

    /// Metadata of audio and video: everything, nothing, or everything but the categories left out
    /// (position, date, camera are blanked; the other categories have no equivalent in these files).
    static func metadataArgs(_ s: ImageSettings) -> [String] {
        if s.metadata == .stripAll { return ["-map_metadata", "-1"] }
        var a = ["-map_metadata", "0"]
        guard s.metadata == .keepEssential || s.metadata == .custom else { return a }
        if !s.keeps(.location) {
            a += ["-metadata", "location=", "-metadata", "location-eng=", "-metadata", "com.apple.quicktime.location.ISO6709="]
        }
        if !s.keeps(.dateTime) {
            a += ["-metadata", "creation_time=", "-metadata", "date=", "-metadata", "com.apple.quicktime.creationdate="]
        }
        if !s.keeps(.camera) {
            a += ["-metadata", "com.apple.quicktime.make=", "-metadata", "com.apple.quicktime.model=",
                  "-metadata", "com.apple.quicktime.software="]
        }
        return a
    }

    static func sidecarSubtitle(for url: URL) -> URL? {
        let base = url.deletingPathExtension()
        let fm = FileManager.default
        for ext in ["srt", "vtt", "ass", "ssa"] {
            let c = base.appendingPathExtension(ext)
            if fm.fileExists(atPath: c.path) { return c }
        }
        // movie.fr.srt, movie.en.srt …
        let dir = url.deletingLastPathComponent()
        let name = base.lastPathComponent
        let items = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        if let m = items.first(where: { $0.hasPrefix(name + ".") && ["srt", "vtt"].contains(($0 as NSString).pathExtension.lowercased()) }) {
            return dir.appendingPathComponent(m)
        }
        return nil
    }

    /// The first picture of `names` found in the folder of `url` (Settings › Audio › Pochette).
    static func folderCover(near url: URL, names: [String]) -> URL? {
        let dir = url.deletingLastPathComponent()
        let listing = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return CoverArtNames.find(in: listing, names: names.isEmpty ? CoverArtNames.parse(CoverArtNames.defaultList) : names)
            .map { dir.appendingPathComponent($0) }
    }
}
