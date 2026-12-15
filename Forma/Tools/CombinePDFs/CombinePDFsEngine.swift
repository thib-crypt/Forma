import Foundation

/// Combiner des PDF: N PDF, in list order → `<first> (combiné).pdf` next to the first.
struct CombinePDFsRunner: ToolRunner {
    static let tool = ToolID.combinePDFs
    static var defaults: CombinePDFsOptions { CombinePDFsOptions() }

    func run(_ inputs: [URL], _ options: CombinePDFsOptions, _ ctx: ToolContext) async throws -> [URL] {
        guard inputs.count >= 2 else { throw PDFToolError.nothingToMerge }
        if let other = inputs.first(where: { FileDetection.classify($0) != .pdf }) {
            throw ToolError("« \(other.lastPathComponent) » n'est pas un PDF : seuls des PDF se combinent.")
        }
        let started = Date()
        let base = ToolNaming.custom(options.outputName, ext: "pdf") ?? ToolNaming.combinedPDF(first: inputs[0])
        let destination = try ctx.destination(base: base, ext: "pdf", near: inputs[0])
        let temp = ctx.temporary(for: destination)
        defer { ctx.cleanUp() }
        let pages = try PDFTools.combine(inputs, to: temp) { ctx.progress($0 * 0.98) }
        try ctx.checkCancelled()
        let out = try ctx.commit(temp, to: destination)
        ctx.record(inputs: inputs, outputs: [out], note: "\(inputs.count) PDF · \(pages) pages", started: started)
        ctx.progress(1)
        return [out]
    }
}
