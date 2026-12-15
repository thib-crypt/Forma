import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Size of a result before processing, with the real encoders and settings:
/// - images: a mosaic of 16 tiles spread over the picture at output resolution, encoded, then scaled to the output's
///   pixel count (the encoder's fixed part, measured on a tiny picture, and the kept metadata are counted once);
/// - video: a 4 s excerpt (like the preview), scaled to the duration; a remux keeps the source's bitrate;
/// - audio: two excerpts (5 s and 10 s), so the fixed part (cover art, container) is counted once.
/// It is an estimate: the actual size may vary, mostly for images with uneven detail.
enum SizeEstimator {
    struct Estimate: Sendable, Equatable {
        var bytes: Int64
        var method: Method
    }

    enum Method: String, Sendable {
        case sample        // image mosaic
        case excerpt       // audio / video excerpt
        case remux         // streams copied: same bitrate
    }

    /// Side of each sampled tile; the mosaic is `grid` × `grid` tiles, taken on a regular grid (no bias to the centre).
    static let tile = 112
    static let grid = 4

    static var scratch: URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("FormaEstimates", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// nil when there is nothing to estimate (documents, PDF, SVG, animations, Agrandir).
    static func estimate(input: URL, mode: ProcessMode, snapshot: ProcessingSnapshot,
                         format override: FormatDescriptor?) async throws -> Estimate? {
        let cls = FileDetection.classify(input)
        guard mode != .upscale, let kind = cls.mediaKind,
              let format = override ?? snapshot.target(for: input, kind: kind, mode: mode) else { return nil }
        let compress = mode == .compress || (mode == .convert && snapshot.compressWhileConverting)
        switch kind {
        case .image:
            guard format.kind == .image, cls == .raster || cls == .raw else { return nil }
            var e = try await imageEstimate(input: input, cls: cls, format: format, mode: mode, compress: compress, snapshot: snapshot)
            if let k = snapshot.image.targetFileSizeKB, compress, let v = e?.bytes { e?.bytes = min(v, Int64(k) * 1024) }
            return e
        case .video, .audio:
            if kind == .audio && format.kind != .audio { return nil }
            if kind == .video && format.kind == .image { return nil }   // animated GIF / WebP from a video
            return try await mediaEstimate(input: input, kind: kind, format: format, mode: mode, compress: compress, snapshot: snapshot)
        case .document, .office:
            return nil
        }
    }

    // MARK: Images

    static func imageEstimate(input: URL, cls: InputClass, format: FormatDescriptor, mode: ProcessMode, compress: Bool,
                              snapshot: ProcessingSnapshot) async throws -> Estimate? {
        let settings = snapshot.resolvedImage
        guard let (mosaic, outPixels) = try samplePixels(input: input, cls: cls, settings: settings, format: format, compress: compress) else {
            return nil
        }
        try Task.checkCancellation()
        // The mosaic goes through the real encoder, without what does not depend on the pixels.
        let dir = scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sample = dir.appendingPathComponent("sample.tiff")
        guard let dest = CGImageDestinationCreateWithURL(sample as CFURL, UTType.tiff.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, mosaic, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }

        var s = settings
        s.resizeMode = .none
        s.trimBorders = false
        s.watermark.enabled = false
        s.watermark.resolved = nil
        s.targetFileSizeKB = nil   // metadata settings stay: they change the encoders' options (pngquant, strip flags)
        s.dpi = nil
        func encode(_ url: URL) async throws -> Int64 {
            let job = ImageEngine.Job(input: url, inputClass: .raster, format: format, settings: s, mode: mode, compress: compress, near: dir)
            // The encoder writes next to the system's temp folder, not in `dir`: its results are removed here.
            let produced = try await ImageEngine.process(job, progress: { _ in })
            defer { produced.forEach { try? FileManager.default.removeItem(at: $0.url) } }
            return produced.reduce(Int64(0)) { $0 + $1.url.fileSize }
        }
        let bytes = try await encode(sample)
        guard bytes > 0 else { return nil }
        let samplePixels = Double(mosaic.width * mosaic.height)
        if Double(outPixels) <= samplePixels { return Estimate(bytes: bytes + metadataBytes(input, settings: settings), method: .sample) }
        // Fixed part of the format (headers, profile): a 16 × 16 piece of the mosaic is almost only that.
        // It depends on the format, the settings and the color space, not on the picture: measured once.
        let fixedKey = "\(format.id)|\(mode.rawValue)|\(compress)|\(mosaic.colorSpace?.name as String? ?? "")|\(mosaic.alphaInfo.rawValue)|"
            + String(((try? JSONEncoder().encode(s)) ?? Data()).hashValue)
        var fixed: Int64 = FixedParts.shared.value(fixedKey) ?? -1
        if fixed < 0 {
            fixed = 0
            let tinyURL = dir.appendingPathComponent("tiny.tiff")
            if let tiny = mosaic.cropping(to: CGRect(x: 0, y: 0, width: min(16, mosaic.width), height: min(16, mosaic.height))),
               let d = CGImageDestinationCreateWithURL(tinyURL as CFURL, UTType.tiff.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(d, tiny, nil)
                if CGImageDestinationFinalize(d) { fixed = (try? await encode(tinyURL)) ?? 0 }
            }
            FixedParts.shared.set(fixedKey, fixed)
        }
        fixed = min(bytes / 2, fixed)
        let estimate = Double(fixed) + Double(bytes - fixed) * Double(outPixels) / max(1, samplePixels)
        return Estimate(bytes: Int64(estimate.rounded()) + metadataBytes(input, settings: settings), method: .sample)
    }

    /// Fixed parts already measured (thread-safe, for the life of the process).
    final class FixedParts: @unchecked Sendable {
        static let shared = FixedParts()
        private let lock = NSLock()
        private var values: [String: Int64] = [:]
        func value(_ key: String) -> Int64? { lock.withLock { values[key] } }
        func set(_ key: String, _ v: Int64) { lock.withLock { values[key] = v } }
    }

    /// Metadata the result carries over from a JPEG source (EXIF, XMP, IPTC, profile segments), unless it is all removed.
    static func metadataBytes(_ url: URL, settings: ImageSettings) -> Int64 {
        guard settings.metadata != .stripAll, ["jpg", "jpeg"].contains(url.pathExtension.lowercased()),
              let h = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? h.close() }
        let head = [UInt8]((try? h.read(upToCount: 262_144)) ?? Data())
        guard head.count > 4, head[0] == 0xFF, head[1] == 0xD8 else { return 0 }
        var i = 2, total = 0
        while i + 4 <= head.count, head[i] == 0xFF {
            let marker = head[i + 1]
            if marker == 0xDA || marker == 0xD9 { break }                       // start of the image data
            let length = Int(head[i + 2]) << 8 | Int(head[i + 3])
            if (0xE1...0xEF).contains(marker) || marker == 0xFE { total += length + 2 }   // APP1…APP15, comments
            i += length + 2
        }
        return Int64(total)
    }

    /// The mosaic of tiles at output resolution, and the output's pixel count. A small image is taken whole.
    static func samplePixels(input: URL, cls: InputClass, settings: ImageSettings, format: FormatDescriptor,
                             compress: Bool) throws -> (CGImage, Int)? {
        try autoreleasepool { () throws -> (CGImage, Int)? in
            guard let src = CGImageSourceCreateWithURL(input as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(src) > 0 else { return nil }
            if CGImageSourceGetCount(src) > 1, settings.animatedFrames,
               ["gif", "webp", "png", "apng"].contains(input.pathExtension.lowercased()) { return nil }   // animation: copied as is
            let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
            let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
            let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            let (ow, oh) = orientation >= 5 ? (h, w) : (w, h)
            let target = ImageEngine.targetSize(sourceW: ow, sourceH: oh, settings: settings, format: format, compress: compress)
            guard target.drawW > 0, target.drawH > 0 else { return nil }
            let outPixels = max(1, target.canvasW) * max(1, target.canvasH)
            // Decoded at the output size: the tiles have the detail of the result.
            let maxSide = max(target.drawW, target.drawH)
            let image: CGImage?
            if maxSide < max(ow, oh) || cls == .raw || orientation != 1 {
                image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxSide,
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary)
            } else {
                image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
            guard let img = image else { return nil }
            let t = tile, n = grid
            if img.width * img.height <= n * n * t * t { return (img, img.width * img.height) }
            let tw = min(t, img.width / n), th = min(t, img.height / n)
            let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(img.alphaInfo)
            let space = img.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
            guard let ctx = CGContext(data: nil, width: tw * n, height: th * n, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: hasAlpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return nil }
            // One tile at the centre of each cell of an n × n grid over the picture.
            for row in 0..<n {
                for col in 0..<n {
                    let cx = (Double(col) + 0.5) / Double(n), cy = (Double(row) + 0.5) / Double(n)
                    let x = min(img.width - tw, max(0, Int(Double(img.width) * cx) - tw / 2))
                    let y = min(img.height - th, max(0, Int(Double(img.height) * cy) - th / 2))
                    guard let crop = img.cropping(to: CGRect(x: x, y: y, width: tw, height: th)) else { continue }
                    ctx.draw(crop, in: CGRect(x: col * tw, y: row * th, width: tw, height: th))
                }
            }
            guard let mosaic = ctx.makeImage() else { return nil }
            return (mosaic, outPixels)
        }
    }

    // MARK: Audio and video

    static func mediaEstimate(input: URL, kind: MediaKind, format: FormatDescriptor, mode: ProcessMode, compress: Bool,
                              snapshot: ProcessingSnapshot) async throws -> Estimate? {
        let info = await MediaEngine.probe(input)
        guard info.duration > 0 else { return nil }
        let full = MediaEngine.effectiveDuration(info.duration, snapshot.video)
        let dir = scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let job = MediaEngine.Job(input: input, inputKind: kind, format: format, video: snapshot.video, audio: snapshot.audio,
                                  image: snapshot.resolvedImage, mode: mode, compress: compress, near: dir)
        if kind == .video, MediaEngine.remuxArguments(job, info: info, out: dir.appendingPathComponent("x.\(format.ext)")) != nil {
            return Estimate(bytes: Int64(Double(input.fileSize) * min(1, full / info.duration)), method: .remux)
        }
        let lo = snapshot.video.trimStart ?? 0, hi = snapshot.video.trimEnd ?? info.duration
        let span = max(0.1, hi - lo)

        func excerpt(_ length: Double) async throws -> (Int64, Double) {
            let len = min(length, span)
            let start = max(lo, min(hi - len, lo + span * 0.4 - len / 2))
            var j = job
            j.video.trimStart = start
            j.video.trimEnd = start + len
            let out = try await MediaEngine.process(j, progress: { _ in })
            defer { try? FileManager.default.removeItem(at: out) }
            return (out.fileSize, MediaEngine.effectiveDuration(info.duration, j.video))
        }

        if kind == .video {
            let (bytes, d) = try await excerpt(4)
            guard bytes > 0 else { return nil }
            return Estimate(bytes: Int64(Double(bytes) * full / max(0.01, d)), method: .excerpt)
        }
        // Audio: the difference between 10 s and 5 s gives the bitrate; what remains is fixed (cover art, headers).
        if span <= 10.5 {
            let (b, d) = try await excerpt(10)
            return b > 0 ? Estimate(bytes: Int64(Double(b) * full / max(0.01, d)), method: .excerpt) : nil
        }
        async let long = excerpt(10)
        async let short = excerpt(5)
        let (b10, d10) = try await long, (b5, d5) = try await short
        guard b10 > 0 else { return nil }
        let rate = max(0, Double(b10 - b5) / max(0.01, d10 - d5))
        let fixed = max(0, Double(b5) - rate * d5)
        return Estimate(bytes: Int64(fixed + rate * full), method: .excerpt)
    }
}
