import Foundation

/// Diaporama: images and videos, in list order → one MP4 `<first> (diaporama).mp4` next to the first. Each image is
/// held the same time, each video plays its own length (or the part chosen in its trim sheet), all on one frame.
struct SlideshowRunner: ToolRunner {
    static let tool = ToolID.slideshow
    static var defaults: SlideshowOptions { SlideshowOptions() }

    func run(_ inputs: [URL], _ options: SlideshowOptions, _ ctx: ToolContext) async throws -> [URL] {
        guard let first = inputs.first else { throw ToolError("Ajoutez au moins une image ou une vidéo.") }
        guard inputs.count <= SlideshowGeometry.maxItems else {
            throw ToolError("Un diaporama prend au plus \(SlideshowGeometry.maxItems) images et vidéos.")
        }
        let started = Date()
        let items = try await Self.items(inputs, trims: options.trims)
        let clips = items.filter(\.isVideo).count
        guard clips <= SlideshowGeometry.maxClips else {
            throw ToolError("Un diaporama prend au plus \(SlideshowGeometry.maxClips) vidéos.")
        }
        let ratio = SlideshowGeometry.ratio(options.aspect, customW: options.customAspectWidth, customH: options.customAspectHeight,
                                           sizes: items.map(\.size))
        let largest = items.map(\.size).max { $0.width * $0.height < $1.width * $1.height } ?? .zero
        let canvas = SlideshowGeometry.canvas(ratio: ratio, resolution: options.resolution, largest: largest,
                                              marginPercent: options.marginPercent)
        let mockup = options.device == .mockup ? try Self.mockup(options) : nil
        var settings = MediaAssembly.SlideshowSettings(
            canvas: canvas, secondsPerImage: options.clampedSeconds, fit: options.fit,
            marginPercent: SlideshowGeometry.clampMargin(options.marginPercent),
            cornerPercent: SlideshowGeometry.clampCorner(options.cornerRadiusPercent),
            backgroundHex: HexColor.normalized(options.backgroundHex) ?? "#000000",
            keepSound: options.keepSound, codec: options.codec,
            device: options.device, finish: options.deviceFinish, phoneStyle: options.phoneStyle)
        settings.mockup = mockup
        let base = ToolNaming.custom(options.outputName, ext: "mp4") ?? ToolNaming.slideshow(first: first)
        let destination = try ctx.destination(base: base, ext: "mp4", near: first)
        let temp = ctx.temporary(for: destination)
        defer { ctx.cleanUp() }
        try await ctx.cancellable {
            try await MediaAssembly.slideshow(items, settings: settings, to: temp, progress: { ctx.progress($0 * 0.98) },
                                              isCancelled: { ctx.isCancelled })
        }
        try ctx.checkCancelled()
        let out = try ctx.commit(temp, to: destination)
        let images = items.count - clips
        let total = Double(images) * settings.secondsPerImage + items.filter(\.isVideo).reduce(0) { $0 + $1.duration }
        var parts: [String] = []
        if images > 0 { parts.append("\(images) image\(images > 1 ? "s" : "")") }
        if clips > 0 { parts.append("\(clips) vidéo\(clips > 1 ? "s" : "")") }
        parts += ["\(Int(canvas.width)) × \(Int(canvas.height))", MediaFormatting.duration(total)]
        if items.contains(where: \.fix.unconverted) { parts.append(VideoFix.unconvertedNote) }
        ctx.record(inputs: inputs, outputs: [out], formatName: "MP4", note: parts.joined(separator: " · "), started: started)
        ctx.progress(1)
        return [out]
    }

    /// The mockup picture of the options, read, with its screen found (or set by hand).
    static func mockup(_ options: SlideshowOptions) throws -> DeviceMockup {
        let path = options.mockupPath.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else {
            throw ToolError("Choisissez l'image de la maquette : Options › Appareil › Choisir une maquette…")
        }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ToolError("La maquette « \(url.lastPathComponent) » est introuvable. Choisissez-la de nouveau.")
        }
        return try MockupLibrary.load(url, manualScreen: options.mockupScreen)
    }

    /// What the engine needs of each input: images upright, videos rotated and with square pixels, with their part to
    /// show (the trim of that position first: a video given twice has two trims) and what their colours need.
    static func items(_ inputs: [URL], trims: [String: MediaTrim]) async throws -> [MediaAssembly.SlideshowItem] {
        let isVideo = inputs.map { FileDetection.classify($0) == .video }
        let videos = inputs.enumerated().filter { isVideo[$0.offset] }.map(\.element)
        let infos = await MediaAssembly.probeAll(videos)
        var probed: [URL: MediaInfo] = [:]
        for (u, i) in zip(videos, infos) { if let i { probed[u] = i } }
        let colors = probed.values.contains(where: \.needsSDRConversion) ? await MediaAssembly.canConvertColors() : false
        return try inputs.enumerated().map { n, url in
            if isVideo[n] {
                guard let info = probed[url], info.hasVideo, info.width > 0, info.height > 0 else {
                    throw ToolError("« \(url.lastPathComponent) » n'a pas pu être lue comme une vidéo.")
                }
                var start = 0.0, length = info.pictureDuration
                if let trim = trims[SlideshowOptions.trimKey(position: n, path: url.path)] ?? trims[url.path] {
                    guard let t = trim.clamped(to: info.pictureDuration) else {
                        throw ToolError("La découpe de « \(url.lastPathComponent) » sort de la vidéo (\(MediaFormatting.shortSeconds(info.pictureDuration))).")
                    }
                    start = t.start
                    length = t.duration
                }
                return MediaAssembly.SlideshowItem(url: url, isVideo: true, size: CGSize(width: info.displayWidth, height: info.displayHeight),
                                                   start: start, duration: length, hasAudio: info.hasAudio,
                                                   fix: VideoFix(info, canConvertColors: colors))
            }
            guard let size = MediaAssembly.imageSize(url) else {
                throw ToolError("« \(url.lastPathComponent) » n'a pas pu être lue comme une image.")
            }
            return MediaAssembly.SlideshowItem(url: url, isVideo: false, size: size)
        }
    }
}
