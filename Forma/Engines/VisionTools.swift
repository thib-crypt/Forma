import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
import Vision

/// Vision on this Mac: the subject's mask (Supprimer l'arrière-plan) and the area that draws the eye (Rogner,
/// intelligent anchor). Images are passed upright; every rectangle returned is in pixels, top-left origin.
enum VisionTools {
    /// Requests run one at a time: the Neural Engine is shared, parallel requests only add memory.
    private static let lock = NSLock()

    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// The salient area of an upright image: the union of the salient objects, or nil when Vision finds none.
    static func salientRect(_ image: CGImage) -> CGRect? {
        lock.withLock {
            let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
            let request = VNGenerateAttentionBasedSaliencyImageRequest()
            guard (try? handler.perform([request])) != nil,
                  let objects = request.results?.first?.salientObjects, !objects.isEmpty else { return nil }
            let box = objects.map(\.boundingBox).reduce(CGRect.null) { $0.union($1) }
            let w = CGFloat(image.width), h = CGFloat(image.height)
            // Vision: normalized, bottom-left origin.
            return CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
        }
    }

    struct Cutout {
        /// The image with its background transparent (premultiplied RGBA), cropped to the subject when asked.
        var image: CGImage
        /// Number of subjects Vision separated.
        var subjects: Int
    }

    /// Separates the subjects of an upright image from its background. Nil when Vision finds no subject.
    static func cutout(_ image: CGImage, cropToSubject: Bool) throws -> Cutout? {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return try lock.withLock { () throws -> Cutout? in
            let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
            let request = VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([request])
            guard let observation = request.results?.first, !observation.allInstances.isEmpty else { return nil }
            let buffer = try observation.generateMaskedImage(ofInstances: observation.allInstances, from: handler,
                                                            croppedToInstancesExtent: cropToSubject)
            // Vision copies the source's pixel values: read and write them in the source's colour space, unchanged.
            let masked = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: space])
            guard let out = ciContext.createCGImage(masked, from: masked.extent, format: .RGBA8, colorSpace: space) else {
                throw ToolError("Le rendu du détourage a échoué.")
            }
            return Cutout(image: out, subjects: observation.allInstances.count)
        }
    }

    /// The cut-out on a plain colour (no transparency left).
    static func flatten(_ image: CGImage, on rgb: (r: Double, g: Double, b: Double)) -> CGImage? {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let srgb = CGColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        ctx.setFillColor(srgb)
        ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }
}
