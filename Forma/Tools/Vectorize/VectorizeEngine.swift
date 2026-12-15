import Foundation

/// Vectoriser: each image → `<name>.svg` next to it, traced by vtracer with the row's style (Logo, Photo, Noir et
/// blanc). HEIC and RAW are read by macOS first, so they work too.
struct VectorizeRunner: ToolRunner {
    static let tool = ToolID.vectorize
    static var defaults: VectorizeOptions { VectorizeOptions() }

    func run(_ inputs: [URL], _ o: VectorizeOptions, _ ctx: ToolContext) async throws -> [URL] {
        guard Vectorizer.isAvailable else { throw ToolError(Vectorizer.unavailableMessage) }
        // vtracer uses one core: a batch traces several images at once.
        let width = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        return try await PerInputRun.eachConcurrently(inputs, ctx, width: width) { input, progress in
            let started = Date()
            let style = o.style(for: input)
            let dest = try ctx.destination(base: ToolNaming.vectorized(input), ext: "svg", near: input)
            let temp = ctx.temporary(for: dest)
            // Only this input's temporary file: other images are being traced at the same time.
            defer { try? FileManager.default.removeItem(at: temp) }
            progress(0.05)
            let size = try await Vectorizer.trace(input, style: style, to: temp)
            try ctx.checkCancelled()
            let out = try ctx.commit(temp, to: dest)
            ctx.record(inputs: [input], outputs: [out], formatName: "SVG",
                       note: "\(style.label) · \(Int(size.width)) × \(Int(size.height)) px", started: started)
            return [out]
        }
    }
}
