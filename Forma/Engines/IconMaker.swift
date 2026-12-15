import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// Icônes d'app: one image → `AppIcon.icns` (macOS), `AppIcon.ico` (Windows) and `AppIcon.appiconset` (iOS).
///
/// The source is fitted into a square, never cropped (transparent padding). Every size is drawn from the source itself,
/// with high-quality interpolation. ImageIO's ICNS writer drops the 64 and 1024 px sizes and its ICO writer refuses
/// more than four, so the .icns goes through `iconutil` (part of macOS) and the .ico is assembled here (PNG entries).
enum IconMaker {
    struct Written {
        var files: [URL]
        var note: String
    }

    static let iconutil = "/usr/bin/iconutil"

    /// Writes the chosen icons into `folder` (created if needed). `name` is the base name of the files.
    static func make(from source: CGImage, options o: AppIconsOptions, into folder: URL, name: String = "AppIcon",
                     progress: (Double) -> Void = { _ in }) async throws -> Written {
        guard o.hasTarget else { throw ToolError("Choisissez au moins un format d'icône.") }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var files: [URL] = []
        var parts: [String] = []
        let steps = Double([o.macOS, o.windows, o.iOS].filter { $0 }.count)
        var step = 0.0

        if o.macOS {
            let master = o.shape == .continuous ? try shaped(source) : source
            let iconset = folder.appendingPathComponent("\(name).iconset", isDirectory: true)
            try? fm.removeItem(at: iconset)
            try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: iconset) }
            for entry in IconSizes.iconset {
                try autoreleasepool {
                    try writePNG(square(master, side: entry.pixels), to: iconset.appendingPathComponent(entry.name))
                }
            }
            let icns = folder.appendingPathComponent("\(name).icns")
            let r = try await ProcessRunner.run(iconutil, ["-c", "icns", iconset.path, "-o", icns.path], timeout: 120)
            guard r.status == 0, fm.fileExists(atPath: icns.path) else {
                throw ToolError("iconutil n'a pas pu créer l'icône macOS\(r.stderr.isEmpty ? "." : " : \(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")")
            }
            files.append(icns)
            parts.append(".icns 16–1024 px" + (o.shape == .continuous ? " (coins continus)" : ""))
            step += 1; progress(step / steps)
        }

        if o.windows {
            let images = try IconSizes.ico.map { side in
                try autoreleasepool { (side: side, png: try pngData(square(source, side: side))) }
            }
            guard let data = ICOFile.build(images) else { throw ToolError("L'icône Windows n'a pas pu être assemblée.") }
            let ico = folder.appendingPathComponent("\(name).ico")
            try data.write(to: ico)
            files.append(ico)
            parts.append(".ico 16–256 px")
            step += 1; progress(step / steps)
        }

        if o.iOS {
            let set = folder.appendingPathComponent("\(name).appiconset", isDirectory: true)
            try fm.createDirectory(at: set, withIntermediateDirectories: true)
            // The App Store refuses transparency in iOS icons: the padding becomes white.
            try writePNG(square(source, side: IconSizes.iOS, opaque: true), to: set.appendingPathComponent(IconSizes.iOSFileName))
            try IconSizes.iOSContentsJSON().write(to: set.appendingPathComponent("Contents.json"))
            files.append(set)
            parts.append("iOS 1024 px")
            step += 1; progress(step / steps)
        }
        return Written(files: files, note: parts.joined(separator: " · "))
    }

    /// The source fitted (never cropped) into a `side` square, centred. Transparent padding, or white when `opaque`.
    static func square(_ image: CGImage, side: Int, opaque: Bool = false) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue) else {
            throw ToolError("Mémoire insuffisante pour l'icône.")
        }
        if opaque {
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: fitted(CGSize(width: image.width, height: image.height), in: CGFloat(side)))
        guard let out = ctx.makeImage() else { throw ToolError("Le rendu de l'icône a échoué.") }
        return out
    }

    /// The macOS grid shape at 1024 px: the source fitted into the 824 px rounded square with continuous corners,
    /// clipped to it, on a soft shadow.
    static func shaped(_ image: CGImage) throws -> CGImage {
        let side = 1024
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ToolError("Mémoire insuffisante pour l'icône.")
        }
        let inner = CGFloat(side) * IconGeometry.gridScale
        let rect = CGRect(x: (CGFloat(side) - inner) / 2, y: (CGFloat(side) - inner) / 2, width: inner, height: inner)
        let path = CGMutablePath()
        path.addLines(between: IconGeometry.continuousSquare(in: rect))
        path.closeSubpath()
        // Shadow under the shape (as in the macOS template: dark, soft, a little lower).
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(gray: 0, alpha: 0.32))
        ctx.addPath(path)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
        // The image inside the shape (white shows only where a non-square image leaves room).
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.interpolationQuality = .high
        let size = CGSize(width: image.width, height: image.height)
        let fit = fitted(size, in: inner)
        ctx.draw(image, in: fit.offsetBy(dx: rect.minX, dy: rect.minY))
        ctx.restoreGState()
        guard let out = ctx.makeImage() else { throw ToolError("Le rendu de l'icône a échoué.") }
        return out
    }

    /// `size` fitted into a `side` square, centred.
    private static func fitted(_ size: CGSize, in side: CGFloat) -> CGRect {
        guard size.width > 0, size.height > 0 else { return CGRect(x: 0, y: 0, width: side, height: side) }
        let s = min(side / size.width, side / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h)
    }

    static func pngData(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ToolError("L'encodage PNG a échoué.")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw ToolError("L'encodage PNG a échoué.") }
        return data as Data
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        try pngData(image).write(to: url)
    }
}
