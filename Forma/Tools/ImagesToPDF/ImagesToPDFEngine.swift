import Foundation

/// Images en PDF: images, in list order → one PDF, one page per image, named after the first image.
struct ImagesToPDFRunner: ToolRunner {
    static let tool = ToolID.imagesToPDF
    static var defaults: ImagesToPDFOptions { ImagesToPDFOptions() }

    func run(_ inputs: [URL], _ options: ImagesToPDFOptions, _ ctx: ToolContext) async throws -> [URL] {
        guard let first = inputs.first else { throw PDFToolError.nothingToCreate }
        let started = Date()
        let base = ToolNaming.custom(options.outputName, ext: "pdf") ?? ToolNaming.imagesPDF(first: first)
        let destination = try ctx.destination(base: base, ext: "pdf", near: first)
        let temp = ctx.temporary(for: destination)
        defer { ctx.cleanUp() }
        try PDFTools.imagesToPDF(inputs, options: options, to: temp) { ctx.progress($0 * 0.98) }
        try ctx.checkCancelled()
        let out = try ctx.commit(temp, to: destination)
        var note = "\(inputs.count) page\(inputs.count > 1 ? "s" : "") · \(options.pageSize.label) · JPEG \(options.clampedQuality) %"
        if !options.password.isEmpty { note += " · mot de passe" }
        ctx.record(inputs: inputs, outputs: [out], note: note, started: started)
        ctx.progress(1)
        return [out]
    }
}
