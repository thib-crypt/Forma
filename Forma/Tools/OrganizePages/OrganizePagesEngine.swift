import Foundation

/// Organiser les pages: one PDF → a new PDF with the pages in the order given, some removed or turned.
/// The source stays untouched; the result is `<name> (modifié).pdf` next to it.
struct OrganizePagesRunner: ToolRunner {
    static let tool = ToolID.organizePages
    static var defaults: OrganizePagesOptions { OrganizePagesOptions() }

    func run(_ inputs: [URL], _ options: OrganizePagesOptions, _ ctx: ToolContext) async throws -> [URL] {
        guard let input = inputs.first else { throw ToolError("Ajoutez un PDF dont organiser les pages.") }
        guard inputs.count == 1 else { throw ToolError("Organiser les pages travaille sur un seul PDF à la fois.") }
        guard FileDetection.classify(input) == .pdf else {
            throw ToolError("« \(input.lastPathComponent) » n'est pas un PDF : seuls des PDF s'organisent.")
        }
        let started = Date()
        let base = ToolNaming.custom(options.outputName, ext: "pdf") ?? ToolNaming.organizedPDF(input)
        let destination = try ctx.destination(base: base, ext: "pdf", near: input)
        let temp = ctx.temporary(for: destination)
        defer { ctx.cleanUp() }
        let pages = try PDFTools.organize(input, pages: options.pages, to: temp) { ctx.progress($0 * 0.98) }
        try ctx.checkCancelled()
        let out = try ctx.commit(temp, to: destination)
        ctx.record(inputs: [input], outputs: [out], note: "\(pages) page\(pages > 1 ? "s" : "")", started: started)
        ctx.progress(1)
        return [out]
    }
}
