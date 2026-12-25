import Foundation
import AVFoundation
import CoreGraphics
import ImageIO
import os
import UniformTypeIdentifiers

/// The audio and video tools' engine: joining clips or audio files, chapter markers, cutting an audiobook at its
/// chapters, and slideshows. ffmpeg does the work, with VideoToolbox for video like the rest of Forma;
/// AVFoundation reads chapters, ImageIO and CoreGraphics draw the slideshow's stills.
///
/// Independent of the windows: it takes plain values and closures for progress, so it compiles on its own with
/// `Forma/Shared` and `Forma/Core/Tools.swift` (for benchmarks).
enum MediaAssembly {

    // MARK: - Probe

    /// What ffprobe reads of a file, or nil when it is not a media file ffmpeg can open.
    static func probe(_ url: URL) async -> MediaInfo? {
        guard let ffprobe = Tool.ffprobe.path,
              let r = try? await ProcessRunner.run(ffprobe, ["-v", "error", "-print_format", "json", "-show_format", "-show_streams",
                                                             "-show_chapters", "-show_data_hash", "sha256", url.path], timeout: 60),
              r.status == 0,
              let json = try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any] else { return nil }
        return parse(json)
    }

    /// Probes several files at once; the result keeps the order (nil for a file that cannot be read).
    static func probeAll(_ urls: [URL]) async -> [MediaInfo?] {
        await withTaskGroup(of: (Int, MediaInfo?).self) { group in
            var next = 0
            var out = [MediaInfo?](repeating: nil, count: urls.count)
            func add() { let i = next; next += 1; group.addTask { (i, await probe(urls[i])) } }
            for _ in 0..<min(6, urls.count) { add() }
            while let (i, info) = await group.next() {
                out[i] = info
                if next < urls.count { add() }
            }
            return out
        }
    }

    static func parse(_ json: [String: Any]) -> MediaInfo { MediaInfo(ffprobe: json) }

    /// Whether this ffmpeg can bring HDR colours to SDR (`zscale` and `tonemap`, in the embedded ffmpeg and Homebrew's).
    /// Asked once per ffmpeg.
    static func canConvertColors() async -> Bool {
        guard let ffmpeg = Tool.ffmpeg.path else { return false }
        if let known = colorSupport.withLock({ $0[ffmpeg] }) { return known }
        var ok = false
        if let r = try? await ProcessRunner.run(ffmpeg, ["-hide_banner", "-filters"], timeout: 20), r.status == 0 {
            let names = Set(String(decoding: r.stdout, as: UTF8.self).split(separator: "\n").compactMap { line in
                line.split(separator: " ", omittingEmptySubsequences: true).dropFirst().first.map(String.init)
            })
            ok = names.contains("zscale") && names.contains("tonemap")
        }
        colorSupport.withLock { $0[ffmpeg] = ok }
        return ok
    }

    private static let colorSupport = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])

    // MARK: - Chapters

    /// The chapter markers of an audiobook, read by AVFoundation (QuickTime and Nero chapters of M4B/M4A, ID3 chapters
    /// of MP3); ffprobe's reading when AVFoundation finds none. Empty when the file has none.
    static func chapters(_ url: URL, probe: MediaInfo? = nil) async -> [MediaChapter] {
        var list = await avChapters(url)
        var p = probe
        if list.isEmpty {
            if p == nil { p = await self.probe(url) }
            list = p?.chapters ?? []
        }
        if p == nil, list.contains(where: { $0.end <= $0.start }) { p = await self.probe(url) }
        // Keep real, ordered chapters; the last one runs to the end of the file when it says nothing.
        let length = p?.duration ?? 0
        return list.sorted { $0.start < $1.start }.compactMap { c in
            var c = c
            if c.end <= c.start, length > c.start { c.end = length }
            return c.duration >= 0.05 ? c : nil
        }
    }

    private static func avChapters(_ url: URL) async -> [MediaChapter] {
        let asset = AVURLAsset(url: url)
        guard let locales = try? await asset.load(.availableChapterLocales), !locales.isEmpty else { return [] }
        let languages = locales.map(\.identifier) + Locale.preferredLanguages
        guard let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: languages) else { return [] }
        var out: [MediaChapter] = []
        for g in groups {
            let start = g.timeRange.start.seconds, length = g.timeRange.duration.seconds
            guard start.isFinite else { continue }
            // The last chapter of an Ogg file comes without a length: it runs to the end of the file (below).
            let item = AVMetadataItem.metadataItems(from: g.items, filteredByIdentifier: .commonIdentifierTitle).first
            let title = try? await item?.load(.stringValue)
            out.append(MediaChapter(start: start, end: length.isFinite ? start + length : start,
                                    title: title?.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return out
    }

    // MARK: - Joining videos

    /// Joins `inputs` end to end into `out` (whose extension sets the container). `.copy`: the concat demuxer copies
    /// the streams. `.reencode`: every clip is fitted to the first clip's canvas as it shows (`scale` + `pad`, square
    /// pixels, its frame rate, 4:2:0, BT.709 SDR colours), its sound brought to 48 kHz stereo (silence for a clip
    /// without sound), then encoded again.
    static func concatVideos(_ inputs: [URL], infos: [MediaInfo], path: ConcatPath, to out: URL,
                             progress: @escaping @Sendable (Double) -> Void) async throws {
        try requireFFmpeg()
        let total = infos.reduce(0) { $0 + $1.pictureDuration }
        let ext = out.pathExtension.lowercased()
        let work = try WorkFolder()
        defer { work.remove() }
        if path.isCopy {
            let list = try work.concatList(inputs)
            var args = ["-f", "concat", "-safe", "0", "-i", list.path, "-map", "0:v:0", "-map", "0:a:0?", "-c", "copy"]
            if infos.first?.videoCodec == "hevc", ["mp4", "m4v", "mov"].contains(ext) { args += ["-tag:v", "hvc1"] }
            if ["mp4", "m4v", "mov"].contains(ext) { args += ["-movflags", "+faststart"] }
            args += [out.path]
            try await ffmpeg(args, duration: total, progress: progress)
            return
        }

        guard let first = infos.first else { throw ToolError("Aucune vidéo à assembler.") }
        // The canvas is the first clip as it shows (an HDV clip of 1440 × 1080 makes a 1920 × 1080 film).
        let w = SlideshowGeometry.even(Double(max(16, first.displayWidth))), h = SlideshowGeometry.even(Double(max(16, first.displayHeight)))
        let rate = (1...120).contains(first.fps) ? (first.frameRate ?? "30") : "30"
        let withSound = infos.contains(where: \.hasAudio)
        let colors = infos.contains(where: \.needsSDRConversion) ? await canConvertColors() : false
        var args: [String] = []
        for url in inputs { args += ["-hwaccel", "videotoolbox", "-i", url.path] }
        var graph: [String] = []
        var pads = ""
        let fixes = infos.map { VideoFix($0, canConvertColors: colors) }
        for (i, info) in infos.enumerated() {
            let d = SlideshowGeometry.seconds(info.pictureDuration)
            let fix = fixes[i]
            graph.append("[\(i):v]setpts=PTS-STARTPTS," + (fix.head.map { $0 + "," } ?? "")
                         + "scale=\(w):\(h):force_original_aspect_ratio=decrease:force_divisible_by=2:flags=lanczos\(fix.scaleColors ?? ""),"
                         + (fix.toSDR.map { $0 + "," } ?? "")
                         + "pad=\(w):\(h):(ow-iw)/2:(oh-ih)/2:color=black,setsar=1,fps=\(rate),format=yuv420p,"
                         + "tpad=stop_mode=clone:stop_duration=1,trim=duration=\(d),setpts=PTS-STARTPTS[v\(i)]")
            pads += "[v\(i)]"
            if withSound {
                graph.append(info.hasAudio
                             ? SlideshowGeometry.clipAudioFilter(input: i, duration: info.pictureDuration, label: "a\(i)")
                             : SlideshowGeometry.silence(duration: info.pictureDuration, label: "a\(i)"))
                pads += "[a\(i)]"
            }
        }
        // Every clip was brought to BT.709 (SDR by its scaling, HDR by zscale): say so for the whole film, ffmpeg takes
        // the tags from the frames. Not when HDR clips were left as they are (no zscale).
        let bt709 = !fixes.contains(where: \.unconverted)
        graph.append("\(pads)concat=n=\(inputs.count):v=1:a=\(withSound ? 1 : 0)[\(bt709 ? "vc" : "v")]" + (withSound ? "[a]" : ""))
        if bt709 { graph.append("[vc]setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv[v]") }
        args += ["-filter_complex", graph.joined(separator: ";"), "-map", "[v]"]
        if withSound { args += ["-map", "[a]"] }
        let webm = ext == "webm"
        let video: VideoEncoder = webm ? .vp9 : first.videoCodec == "hevc" ? .hevc : (first.videoCodec == "prores" && ext == "mov") ? .prores : .h264
        let audio: [String] = withSound ? (webm ? ["-c:a", "libopus", "-b:a", "160k"] : ["-c:a", "aac_at", "-b:a", "192k"]) : []
        var tail = audio
        if ["mp4", "m4v", "mov"].contains(ext) { tail += ["-movflags", "+faststart"] }
        tail += ["-max_muxing_queue_size", "4096", out.path]
        try await encode(args, video: video, tail: tail, duration: total, progress: progress)
    }

    // MARK: - Joining audio

    /// Joins audio files end to end into `out`. Tags of the first file are kept (its album becomes the title), plus
    /// one chapter per file when `chapters` is given. The first file's cover follows when the format stores one.
    /// `.copy`: concat demuxer, streams copied. `.reencode`: decoded, brought to one rate and layout, encoded for `out`.
    static func concatAudio(_ inputs: [URL], infos: [MediaInfo], path: ConcatPath, chapters: [MediaChapter]?,
                            to out: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try requireFFmpeg()
        guard let first = infos.first, let firstURL = inputs.first else { throw ToolError("Aucun fichier audio à fusionner.") }
        let total = infos.reduce(0) { $0 + ($1.audioDuration > 0 ? $1.audioDuration : $1.duration) }
        let ext = out.pathExtension.lowercased()
        let work = try WorkFolder()
        defer { work.remove() }

        var args: [String] = []
        var graph = ""
        if path.isCopy {
            args += ["-f", "concat", "-safe", "0", "-i", try work.concatList(inputs).path]
        } else {
            for url in inputs { args += ["-i", url.path] }
            let rate = AudioEncoding.sampleRate(first.sampleRate, ext: ext)
            let layout = infos.allSatisfy { $0.channels == 1 } ? "mono" : "stereo"
            var pads = ""
            for i in inputs.indices {
                graph += "[\(i):a]aresample=\(rate),aformat=sample_fmts=fltp:sample_rates=\(rate):channel_layouts=\(layout)[a\(i)];"
                pads += "[a\(i)]"
            }
            graph += "\(pads)concat=n=\(inputs.count):v=0:a=1[a]"
        }
        let metaIndex = path.isCopy ? 1 : inputs.count
        let meta = work.url("tags.txt")
        let storesChapters = chapters != nil && AudioOutputFormat.storesChapters(ext)
        try FFMetadata.document(tags: carriedTags(first.tags), chapters: storesChapters ? chapters ?? [] : [])
            .write(to: meta, atomically: true, encoding: .utf8)
        args += ["-i", meta.path]
        let cover = first.hasCoverArt && AudioOutputFormat.storesCover(ext)
        if cover { args += ["-i", firstURL.path] }

        if path.isCopy {
            args += ["-map", "0:a"]
        } else {
            args += ["-filter_complex", graph, "-map", "[a]"]
        }
        if cover { args += ["-map", "\(metaIndex + 1):v:0", "-c:v", "copy", "-disposition:v:0", "attached_pic"] }
        // Encoded again: lossless files stay lossless where the format allows it (ALAC, FLAC, PCM at their depth).
        args += path.isCopy ? ["-c:a", "copy"] : AudioReencoding.codecArgs(ext: ext, inputs: infos) ?? AudioEncoding.codecArgs(ext: ext)
        args += ["-map_metadata", "\(metaIndex)", "-map_chapters", storesChapters ? "\(metaIndex)" : "-1"]
        args += AudioEncoding.muxerArgs(ext: ext) + [out.path]
        try await ffmpeg(args, duration: total, progress: progress)
    }

    /// The tags of the first file that describe the whole (artist, album…), not the file itself (title, track).
    static func carriedTags(_ tags: [String: String]) -> [(key: String, value: String)] {
        var out: [(key: String, value: String)] = []
        if let album = tags["album"], !album.isEmpty { out.append(("title", album)) }
        for key in ["artist", "album_artist", "album", "composer", "genre", "date", "copyright"] {
            if let v = tags[key], !v.isEmpty { out.append((key, v)) }
        }
        return out
    }

    // MARK: - Cutting at chapters

    /// Writes one chapter of `input` to `out`: the streams are copied when `out`'s format takes the input's codec,
    /// otherwise encoded for it. Tagged with the chapter's title and its track number; the album is the book.
    static func extractChapter(_ input: URL, info: MediaInfo, chapter: MediaChapter, number: Int, count: Int,
                               title: String, book: String, to out: URL) async throws {
        try requireFFmpeg()
        let ext = out.pathExtension.lowercased()
        // Never copied into FLAC: its header would keep the whole book's length (encoded again, without loss).
        let copy = ext != "flac" && (info.audioCodec.map { ConcatPlanner.containerTakes(audio: $0, ext: ext) } ?? false)
        // A stream copy that seeks on the input can start at the packet before the chapter, or at the start of the book
        // (Matroska: the chapter kept everything before it). Only MP4 hides that lead-in (edit list). Elsewhere the copy
        // seeks a little before the chapter on the input, then drops the packets before it on the output.
        let leadIn = copy && !["m4a", "m4b", "mp4", "mov"].contains(ext) ? min(chapter.start, 10) : 0
        var args = ["-ss", SlideshowGeometry.seconds(chapter.start - leadIn), "-i", input.path]
        if leadIn > 0 { args += ["-ss", SlideshowGeometry.seconds(leadIn)] }
        args += ["-t", SlideshowGeometry.seconds(chapter.duration), "-map", "0:a:0"]
        if info.hasCoverArt, AudioOutputFormat.storesCover(ext) {
            args += ["-map", "0:v:0?", "-c:v", "copy", "-disposition:v:0", "attached_pic"]
        }
        let lossless = ext == "flac" ? AudioReencoding.codecArgs(ext: ext, inputs: [info]) : nil
        args += copy ? ["-c:a", "copy"] : lossless ?? AudioEncoding.codecArgs(ext: ext)
        args += ["-map_metadata", "0", "-map_chapters", "-1", "-metadata", "title=\(title)", "-metadata", "track=\(number)/\(count)"]
        if (info.tags["album"] ?? "").isEmpty { args += ["-metadata", "album=\(info.tags["title"].flatMap { $0.isEmpty ? nil : $0 } ?? book)"] }
        args += AudioEncoding.muxerArgs(ext: ext) + [out.path]
        try await ffmpeg(args, duration: chapter.duration, progress: { _ in })
    }

    // MARK: - Slideshow

    struct SlideshowItem: Sendable {
        var url: URL
        var isVideo: Bool
        /// Displayed size in pixels (image upright, video rotated).
        var size: CGSize
        /// Videos: length of the part shown, and where it starts.
        var start: Double = 0
        var duration: Double = 0
        var hasAudio = false
        /// Videos: square pixels and SDR colours before placing.
        var fix = VideoFix()
    }

    struct SlideshowSettings: Sendable {
        var canvas: CGSize
        var secondsPerImage: Double
        var fit: SlideshowFit
        var marginPercent: Double
        var cornerPercent: Double
        var backgroundHex: String
        var keepSound: Bool
        var codec: SlideshowCodec
        var device: SlideshowDevice = .none
        var finish: SlideshowDeviceFinish = .black
        var phoneStyle: SlideshowPhoneStyle = .island
        /// The mockup picture when `device` is `.mockup`, already read and with its screen found.
        var mockup: DeviceMockup?

        func layout(_ media: CGSize) -> SlideshowLayout {
            SlideshowGeometry.layout(media: media, canvas: canvas, fit: fit, marginPercent: marginPercent, cornerPercent: cornerPercent,
                                     device: device, mockup: mockup?.geometry)
        }

        var look: StillRenderer.Look {
            StillRenderer.Look(background: HexColor.parse(backgroundHex) ?? (0, 0, 0), finish: finish.rgb, phoneStyle: phoneStyle)
        }
    }

    /// Makes one MP4: stills drawn on the frame by CoreGraphics (orientation, fit or fill, margin, corners,
    /// background), held `secondsPerImage` each, and clips placed the same way by ffmpeg, all at 30 im/s, joined in
    /// order. Clips keep their sound when asked; stills are silent.
    static func slideshow(_ items: [SlideshowItem], settings s: SlideshowSettings, to out: URL,
                          progress: @escaping @Sendable (Double) -> Void, isCancelled: @escaping @Sendable () -> Bool) async throws {
        try requireFFmpeg()
        guard !items.isEmpty else { throw ToolError("Ajoutez au moins une image ou une vidéo.") }
        let work = try WorkFolder()
        defer { work.remove() }
        let canvas = s.canvas
        var look = s.look
        if s.device == .mockup, let mockup = s.mockup {
            // The mockup sits at the same place for every picture: drawn once on the frame.
            guard let body = s.layout(CGSize(width: 16, height: 9)).body, let placed = mockup.placed(canvas: canvas, body: body) else {
                throw ToolError("Impossible de préparer la maquette « \(mockup.url.lastPathComponent) ».")
            }
            look.mockup = placed
        }

        // 1. Stills, drawn in parallel (about 15 % of the work).
        let stills = items.indices.filter { !items[$0].isVideo }
        let failures = FailureBox()
        let done = Counter()
        DispatchQueue.concurrentPerform(iterations: stills.count) { k in
            guard !isCancelled(), failures.first == nil else { return }
            let item = items[stills[k]]
            if !StillRenderer.render(item.url, layout: s.layout(item.size), canvas: canvas, look: look,
                                     to: work.url(String(format: "still-%04d.jpg", stills[k]))) {
                failures.set(item.url.lastPathComponent)
            }
            progress(0.15 * Double(done.increment()) / Double(max(1, stills.count)))
        }
        if isCancelled() { throw CancellationError() }
        if let bad = failures.first { throw ToolError("« \(bad) » n'a pas pu être lue comme une image.") }

        // 2. The ffmpeg graph: one input per run of stills, one per clip (plus its corner mask).
        let soundtrack = s.keepSound && items.contains { $0.isVideo && $0.hasAudio }
        let bg = HexColor.ffmpeg(s.backgroundHex)
        var args: [String] = []
        var graph: [String] = []
        var pads = ""
        var input = 0, segment = 0
        var total = 0.0
        var masks: [SlideshowLayout: Int] = [:]
        var i = 0
        while i < items.count {
            if !items[i].isVideo {
                var j = i
                var list = "ffconcat version 1.0\n"
                while j < items.count, !items[j].isVideo {
                    list += "file '\(WorkFolder.quoted(work.url(String(format: "still-%04d.jpg", j)).path))'\nduration \(SlideshowGeometry.seconds(s.secondsPerImage))\n"
                    j += 1
                }
                let file = work.url("run-\(segment).txt")
                try list.write(to: file, atomically: true, encoding: .utf8)
                let d = Double(j - i) * s.secondsPerImage
                args += ["-f", "concat", "-safe", "0", "-i", file.path]
                graph.append(SlideshowGeometry.stillsVideoFilter(input: input, secondsPerImage: s.secondsPerImage, duration: d, label: "v\(segment)"))
                if soundtrack { graph.append(SlideshowGeometry.silence(duration: d, label: "a\(segment)")) }
                input += 1
                total += d
                i = j
            } else {
                let item = items[i]
                let layout = s.layout(item.size)
                if item.start > 0 { args += ["-ss", SlideshowGeometry.seconds(item.start)] }
                args += ["-t", SlideshowGeometry.seconds(item.duration), "-i", item.url.path]
                let clipInput = input
                input += 1
                var mask: Int?
                if layout.needsOverlay {
                    if let m = masks[layout] {
                        mask = m
                    } else {
                        let file = work.url("mask-\(masks.count).png")
                        guard StillRenderer.overlay(layout: layout, canvas: canvas, look: look, to: file) else {
                            throw ToolError("Impossible de préparer le cadre des vidéos.")
                        }
                        args += ["-i", file.path]
                        mask = input
                        masks[layout] = input
                        input += 1
                    }
                }
                graph.append(SlideshowGeometry.clipVideoFilter(input: clipInput, placement: layout.picture, canvas: canvas, background: bg,
                                                               overlayInput: mask, duration: item.duration, label: "v\(segment)", fix: item.fix))
                if soundtrack {
                    graph.append(s.keepSound && item.hasAudio
                                 ? SlideshowGeometry.clipAudioFilter(input: clipInput, duration: item.duration, label: "a\(segment)")
                                 : SlideshowGeometry.silence(duration: item.duration, label: "a\(segment)"))
                }
                total += item.duration
                i += 1
            }
            pads += soundtrack ? "[v\(segment)][a\(segment)]" : "[v\(segment)]"
            segment += 1
        }
        graph.append("\(pads)concat=n=\(segment):v=1:a=\(soundtrack ? 1 : 0)[vc]" + (soundtrack ? "[a]" : ""))
        // ffmpeg 8 takes the colour tags from the frames, not from -color_primaries: set them on the frames.
        graph.append("[vc]setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv[v]")
        args += ["-filter_complex", graph.joined(separator: ";"), "-map", "[v]"]
        if soundtrack { args += ["-map", "[a]"] }
        var tail = soundtrack ? ["-c:a", "aac_at", "-b:a", "192k"] : ["-an"]
        tail += ["-r", "\(SlideshowGeometry.frameRate)", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
                 "-movflags", "+faststart", "-max_muxing_queue_size", "4096", "-f", "mp4", out.path]
        try await encode(args, video: s.codec == .h265 ? .hevc : .h264Stills, tail: tail, duration: total,
                         progress: { progress(0.15 + 0.85 * $0) })
    }

    // MARK: - Images

    /// Pixel size of an image, upright (EXIF orientation applied); nil when ImageIO cannot read it.
    static func imageSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { return nil }
        let o = props[kCGImagePropertyOrientation] as? Int ?? 1
        return o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    // MARK: - ffmpeg

    enum VideoEncoder: Sendable {
        case h264, hevc, prores, vp9
        /// H.264 for a slideshow, x264 first: on frames that mostly repeat it runs 2.4 to 3 times faster than the media
        /// engine and writes files 3 to 5 times smaller, at the same look (measured, lot 4).
        case h264Stills

        /// Apple's media engine first (as Convertir does), software when it refuses.
        func args(hardware: Bool) -> [String] {
            switch (self, hardware) {
            case (.h264, true), (.h264Stills, true): ["-c:v", "h264_videotoolbox", "-q:v", "70", "-allow_sw", "1", "-realtime", "0", "-profile:v", "high"]
            case (.hevc, true): ["-c:v", "hevc_videotoolbox", "-q:v", "70", "-allow_sw", "1", "-realtime", "0", "-profile:v", "main", "-tag:v", "hvc1"]
            case (.prores, true): ["-c:v", "prores_videotoolbox", "-profile:v", "2"]
            case (.h264, false): ["-c:v", "libx264", "-crf", "20", "-preset", "fast", "-pix_fmt", "yuv420p"]
            case (.h264Stills, false): ["-c:v", "libx264", "-crf", "20", "-preset", "veryfast", "-pix_fmt", "yuv420p"]
            case (.hevc, false): ["-c:v", "libx265", "-crf", "22", "-preset", "fast", "-tag:v", "hvc1", "-x265-params", "log-level=error"]
            case (.prores, false): ["-c:v", "prores_ks", "-profile:v", "2", "-vendor", "apl0"]
            case (.vp9, _): ["-c:v", "libvpx-vp9", "-crf", "32", "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4"]
            }
        }
    }

    /// Encodes with VideoToolbox, then once more in software if the hardware encoder fails (busy, size it refuses).
    /// `.h264Stills` goes the other way round when an ffmpeg with x264 is installed: x264 first, the media engine if x264 fails.
    private static func encode(_ head: [String], video: VideoEncoder, tail: [String], duration: Double,
                               progress: @escaping @Sendable (Double) -> Void) async throws {
        var hardwareFirst = video != .h264Stills
        if !hardwareFirst { hardwareFirst = await Tool.gplFFmpeg() == nil }
        do {
            try await ffmpeg(head + video.args(hardware: hardwareFirst) + tail, duration: duration, progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if video == .vp9 || Task.isCancelled { throw error }
            progress(0)
            try await ffmpeg(head + video.args(hardware: !hardwareFirst) + tail, duration: duration, progress: progress)
        }
    }

    /// Runs ffmpeg with progress read from `-progress` (time written / `duration`).
    static func ffmpeg(_ args: [String], duration: Double, progress: @escaping @Sendable (Double) -> Void) async throws {
        let base = ["-hide_banner", "-nostdin", "-y", "-progress", "pipe:1", "-nostats"]
        try await ProcessRunner.check(.ffmpeg, base + args, timeout: 12 * 3600) { line in
            guard duration > 0, line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)) else { return }
            progress(min(0.99, max(0, us / 1_000_000 / duration)))
        }
    }

    private static func requireFFmpeg() throws {
        guard Tool.ffmpeg.isAvailable else { throw ToolError("FFmpeg n'est pas installé — `brew install ffmpeg`.") }
    }

    // MARK: - Helpers

    /// A private folder for lists, tags and stills, removed afterwards.
    final class WorkFolder: @unchecked Sendable {
        let url: URL
        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("Forma/media-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        func url(_ name: String) -> URL { url.appendingPathComponent(name) }
        func remove() { try? FileManager.default.removeItem(at: url) }

        /// A list for ffmpeg's concat demuxer.
        func concatList(_ files: [URL]) throws -> URL {
            let list = url("list.txt")
            try ("ffconcat version 1.0\n" + files.map { "file '\(Self.quoted($0.path))'" }.joined(separator: "\n") + "\n")
                .write(to: list, atomically: true, encoding: .utf8)
            return list
        }

        /// A path inside single quotes for the concat demuxer: `'` becomes `'\''`.
        static func quoted(_ path: String) -> String { path.replacingOccurrences(of: "'", with: "'\\''") }
    }

    private final class FailureBox: @unchecked Sendable {
        private let lock = NSLock()
        private var name: String?
        var first: String? { lock.withLock { name } }
        func set(_ n: String) { lock.withLock { if name == nil { name = n } } }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func increment() -> Int { lock.withLock { n += 1; return n } }
    }
}

// MARK: - Audio encoding

/// How Forma writes audio for a given extension when it has to encode (AAC through AudioToolbox, as Convertir does).
enum AudioEncoding {
    /// Extensions Forma can encode audio into; others fall back to M4A.
    static let encodable: Set<String> = ["m4a", "m4b", "mp4", "aac", "mp3", "flac", "wav", "aiff", "aif", "caf", "opus", "ogg", "mka"]

    static func codecArgs(ext: String) -> [String] {
        switch ext {
        case "mp3": ["-c:a", "libmp3lame", "-b:a", "192k"]
        case "flac", "mka": ["-c:a", "flac"]
        case "wav": ["-c:a", "pcm_s16le"]
        case "aiff", "aif": ["-c:a", "pcm_s16be"]
        case "caf": ["-c:a", "alac"]
        case "opus", "ogg": ["-c:a", "libopus", "-b:a", "160k"]
        default: ["-c:a", "aac_at", "-b:a", "192k"]
        }
    }

    static func muxerArgs(ext: String) -> [String] {
        switch ext {
        case "m4a", "m4b": ["-f", "ipod", "-movflags", "+faststart"]
        case "mp4": ["-movflags", "+faststart"]
        case "ogg": ["-f", "ogg"]
        default: []
        }
    }

    /// The sample rate to encode at: the first file's, within what the codec takes.
    static func sampleRate(_ rate: Int, ext: String) -> Int {
        let r = rate > 0 ? rate : 44100
        switch ext {
        case "mp3": return [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000].contains(r) ? r : 44100
        case "opus", "ogg": return 48000
        case "flac", "wav", "aiff", "aif", "caf", "mka": return min(r, 192_000)
        default: return [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000].contains(r) ? r : 48000
        }
    }
}

// MARK: - Stills

/// Draws one still of a slideshow on the whole frame with CoreGraphics, and the overlays of clips (corners, device).
enum StillRenderer {
    struct Look: Sendable {
        var background: (r: Int, g: Int, b: Int)
        var finish: (r: Int, g: Int, b: Int)
        var phoneStyle: SlideshowPhoneStyle
        /// A mockup picture, drawn on the frame (layouts with `mockup`).
        var mockup: PlacedMockup?
    }

    /// The image at its place, then the overlay on top, as a JPEG.
    static func render(_ url: URL, layout: SlideshowLayout, canvas: CGSize, look: Look, to out: URL) -> Bool {
        let p = layout.picture
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return false }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: max(p.scaleW, p.scaleH),
                                     kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
              let ctx = context(canvas) else { return false }
        let visible = flip(SlideshowRect(x: p.x, y: p.y, w: p.visibleW, h: p.visibleH), canvas)
        let full = CGRect(origin: .zero, size: canvas)
        let mockup = layout.mockup ? look.mockup : nil
        // The background first: the transparent parts of a picture (logo, window capture, cut-out subject) show it.
        // On a device, they show its black screen. The JPEG written at the end would make them white otherwise.
        ctx.setFillColor(color(look.background))
        ctx.fill(full)
        if let mockup {
            // Black screen, the picture inside the screen's shape, then the mockup on top.
            ctx.saveGState()
            ctx.clip(to: full, mask: mockup.clip)
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(full)
        } else {
            if layout.body != nil {
                ctx.addPath(rounded(flip(layout.screen, canvas), layout.screenRadius))
                ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                ctx.fillPath()
            }
            ctx.saveGState()
        }
        ctx.clip(to: visible)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: visible.midX - Double(p.scaleW) / 2, y: visible.midY - Double(p.scaleH) / 2,
                                   width: Double(p.scaleW), height: Double(p.scaleH)))
        ctx.restoreGState()
        if let mockup {
            ctx.draw(mockup.layer, in: full)
        } else {
            drawOverlay(ctx, layout: layout, canvas: canvas, look: look)
        }
        guard let frame = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, frame, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    /// A frame-sized PNG, transparent where the picture shows. Laid over a clip, it rounds its corners or puts it in
    /// the device.
    static func overlay(layout: SlideshowLayout, canvas: CGSize, look: Look, to out: URL) -> Bool {
        guard let ctx = context(canvas) else { return false }
        if layout.mockup, let mockup = look.mockup {
            // Background, black screen with a hole where the clip shows, then the mockup on top.
            let full = CGRect(origin: .zero, size: canvas)
            let p = layout.picture
            ctx.setFillColor(color(look.background))
            ctx.fill(full)
            ctx.saveGState()
            ctx.clip(to: full, mask: mockup.clip)
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(full)
            ctx.setBlendMode(.clear)
            ctx.fill(flip(SlideshowRect(x: p.x, y: p.y, w: p.visibleW, h: p.visibleH), canvas))
            ctx.restoreGState()
            ctx.draw(mockup.layer, in: full)
        } else {
            drawOverlay(ctx, layout: layout, canvas: canvas, look: look)
        }
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }

    /// Everything but the picture: background (corners included), device, black screen around a fitted picture,
    /// camera. The picture's area inside the rounded screen is left untouched.
    private static func drawOverlay(_ ctx: CGContext, layout l: SlideshowLayout, canvas: CGSize, look: Look) {
        let screen = flip(l.screen, canvas)
        let screenPath = rounded(screen, l.screenRadius)
        let outside = CGMutablePath()
        outside.addRect(CGRect(origin: .zero, size: canvas))
        outside.addPath(screenPath)
        ctx.addPath(outside)
        ctx.setFillColor(color(look.background))
        ctx.fillPath(using: .evenOdd)
        guard let body = l.body.map({ flip($0, canvas) }) else { return }
        // A fitted picture leaves part of the screen: black, like a phone's screen.
        let picture = flip(SlideshowRect(x: l.picture.x, y: l.picture.y, w: l.picture.visibleW, h: l.picture.visibleH), canvas)
        let shown = picture.intersection(screen)
        ctx.saveGState()
        ctx.addPath(screenPath)
        ctx.clip()
        let around = CGMutablePath()
        around.addRect(screen)
        if !shown.isNull { around.addRect(shown) }
        ctx.addPath(around)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
        drawDevice(ctx, body: body, screen: screen, layout: l, look: look)
    }

    /// Side buttons, frame in the finish colour, black glass border, camera.
    private static func drawDevice(_ ctx: CGContext, body: CGRect, screen: CGRect, layout l: SlideshowLayout, look: Look) {
        let finish = look.finish
        let dark = (r: finish.r * 3 / 4, g: finish.g * 3 / 4, b: finish.b * 3 / 4)
        let b = l.bezel
        let unit = min(screen.width, screen.height)
        // Buttons: action and volume on one long side, power on the other.
        ctx.setFillColor(color(dark))
        let thick = max(2, b * 0.35), long = l.landscape ? body.width : body.height
        func button(at t: Double, length: Double, onStart: Bool) {
            let r: CGRect
            if l.landscape {
                // Lying on its side, camera on the left: the buttons go on the top and bottom edges.
                let x = body.minX + long * t
                r = CGRect(x: x, y: onStart ? body.maxY - thick * 0.3 : body.minY - thick * 0.7, width: long * length, height: thick)
            } else {
                let y = body.maxY - long * t - long * length
                r = CGRect(x: onStart ? body.minX - thick * 0.7 : body.maxX - thick * 0.3, y: y, width: thick, height: long * length)
            }
            ctx.addPath(rounded(r, thick / 2))
            ctx.fillPath()
        }
        button(at: 0.17, length: 0.05, onStart: true)
        button(at: 0.25, length: 0.09, onStart: true)
        button(at: 0.37, length: 0.09, onStart: true)
        button(at: 0.27, length: 0.13, onStart: false)
        // Frame, then black glass up to the screen.
        let ring = CGMutablePath()
        ring.addPath(rounded(body, l.bodyRadius))
        let glass = body.insetBy(dx: b * 0.3, dy: b * 0.3)
        ring.addPath(rounded(glass, l.bodyRadius - b * 0.3))
        ctx.addPath(ring)
        ctx.setFillColor(color(finish))
        ctx.fillPath(using: .evenOdd)
        let border = CGMutablePath()
        border.addPath(rounded(glass, l.bodyRadius - b * 0.3))
        border.addPath(rounded(screen, l.screenRadius))
        ctx.addPath(border)
        ctx.setFillColor(CGColor(gray: 0.02, alpha: 1))
        ctx.fillPath(using: .evenOdd)
        // Camera, on the top edge (left edge lying down).
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        let gap = unit * 0.035
        switch look.phoneStyle {
        case .island:
            let w = unit * 0.3, h = unit * 0.085
            let r = l.landscape ? CGRect(x: screen.minX + gap, y: screen.midY - w / 2, width: h, height: w)
                                : CGRect(x: screen.midX - w / 2, y: screen.maxY - gap - h, width: w, height: h)
            ctx.addPath(rounded(r, h / 2))
        case .punchHole:
            let d = unit * 0.07
            let r = l.landscape ? CGRect(x: screen.minX + gap, y: screen.midY - d / 2, width: d, height: d)
                                : CGRect(x: screen.midX - d / 2, y: screen.maxY - gap - d, width: d, height: d)
            ctx.addEllipse(in: r)
        }
        ctx.fillPath()
    }

    /// Top-left rectangle → CoreGraphics (y from the bottom).
    private static func flip(_ r: SlideshowRect, _ canvas: CGSize) -> CGRect {
        CGRect(x: r.x, y: Int(canvas.height) - r.y - r.h, width: r.w, height: r.h)
    }

    private static func rounded(_ r: CGRect, _ radius: Double) -> CGPath {
        let c = max(0, min(radius, r.width / 2, r.height / 2))
        return CGPath(roundedRect: r, cornerWidth: c, cornerHeight: c, transform: nil)
    }

    private static func context(_ size: CGSize) -> CGContext? {
        CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func color(_ c: (r: Int, g: Int, b: Int)) -> CGColor {
        CGColor(srgbRed: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255, alpha: 1)
    }
}
