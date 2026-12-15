import Foundation

/// Diviser un PDF: each input → one PDF per range (`<name>-1-3.pdf`, `<name>-5.pdf`…), or one per page (`<name>-1.pdf`…),
/// next to the input. One history entry per input.
struct SplitPDFRunner: ToolRunner {
    static let tool = ToolID.splitPDF
    static var defaults: SplitPDFOptions { SplitPDFOptions() }

    func run(_ inputs: [URL], _ options: SplitPDFOptions, _ ctx: ToolContext) async throws -> [URL] {
        guard !inputs.isEmpty else { throw ToolError("Ajoutez un PDF à diviser.") }
        var written: [URL] = []
        for (n, input) in inputs.enumerated() {
            try ctx.checkCancelled()
            guard FileDetection.classify(input) == .pdf else {
                throw ToolError("« \(input.lastPathComponent) » n'est pas un PDF : seuls des PDF se divisent.")
            }
            let started = Date()
            let count = try PDFTools.open(input).pageCount
            let ranges = try PageRanges.parse(options.pageRange, pageCount: count)
            let destinations = try ranges.map {
                try ctx.destination(base: ToolNaming.splitPDF(input, range: $0), ext: "pdf", near: input)
            }
            let temps = destinations.map(ctx.temporary(for:))
            defer { ctx.cleanUp() }
            let share = 1 / Double(inputs.count)
            try PDFTools.split(input, ranges: ranges, to: temps, progress: { ctx.progress((Double(n) + $0 * 0.98) * share) },
                               shouldStop: { ctx.isCancelled })
            try ctx.checkCancelled()
            let outs = try zip(temps, destinations).map { try ctx.commit($0, to: $1) }
            let what = outs.count > 1 ? "\(outs.count) fichiers" : "1 fichier"
            ctx.record(inputs: [input], outputs: outs, note: options.pageRange.trimmingCharacters(in: .whitespaces).isEmpty
                       ? "\(what) · une page par fichier" : "\(what) · pages \(ranges.map(\.label).joined(separator: ", "))",
                       started: started)
            written += outs
        }
        ctx.progress(1)
        return written
    }
}
