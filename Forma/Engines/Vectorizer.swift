import Foundation
import CoreGraphics
import UniformTypeIdentifiers

/// Vectoriser: raster → SVG with vtracer (MIT), shipped in `Forma.app/Contents/Helpers/vtracer` and built by
/// `scripts/build-vtracer.sh`. A build without it (the helper is not in git) says the tool is unavailable.
///
/// Every image is first read by macOS (orientation applied, HEIC and RAW included) and handed to vtracer as a PNG:
/// vtracer itself only reads the common formats and ignores the EXIF orientation.
enum Vectorizer {
    /// The helper inside the app, or a vtracer installed on this Mac (development builds).
    static let executable: URL? = {
        let fm = FileManager.default
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/vtracer")
        let candidates = [bundled.path, "/opt/homebrew/bin/vtracer", "/usr/local/bin/vtracer"]
        return candidates.first(where: fm.isExecutableFile(atPath:)).map(URL.init(fileURLWithPath:))
    }()

    static var isAvailable: Bool { executable != nil }

    static let unavailableMessage = "Le vectoriseur (vtracer) n'est pas inclus dans cette copie de Forma."

    /// Traces `input` into the SVG file `output`. Returns the pixel size that was traced.
    @discardableResult
    static func trace(_ input: URL, style: VectorizeStyle, to output: URL) async throws -> CGSize {
        guard let exe = executable else { throw ToolError(unavailableMessage) }
        let loaded = try ImageToolIO.load(input)
        let png = OutputResolver.tempURL(ext: "png", near: output)
        defer { try? FileManager.default.removeItem(at: png) }
        try ImageToolIO.write(loaded.image, type: UTType.png.identifier, to: png)
        let r = try await ProcessRunner.run(exe.path, VectorizeOptions.arguments(input: png.path, output: output.path, style: style),
                                            timeout: 1800)
        try Task.checkCancellation()
        guard r.status == 0, (try? output.checkResourceIsReachable()) == true else {
            let last = r.stderr.split(separator: "\n").last.map(String.init) ?? ""
            throw ToolError("La vectorisation a échoué\(last.isEmpty ? "." : " : \(last.prefix(200))")")
        }
        return CGSize(width: loaded.image.width, height: loaded.image.height)
    }
}
