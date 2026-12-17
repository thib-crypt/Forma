import Foundation

/// Rogner: each image or PDF → `<name>_rogné.<ext>` next to it. Margins (px for images, mm for PDF pages), auto-trim
/// of the blank border, or the largest area of a ratio placed by an anchor. A PDF only gets new page boxes: its text,
/// links and bookmarks stay.
struct CropRunner: ToolRunner {
    static let tool = ToolID.crop
    static var defaults: CropOptions { CropOptions() }

    func run(_ inputs: [URL], _ o: CropOptions, _ ctx: ToolContext) async throws -> [URL] {
        if let problem = o.problem { throw ToolError(problem + ".") }
        return try await PerInputRun.each(inputs, ctx) { input, progress in
            let started = Date()
            let cls = FileDetection.classify(input)
            guard cls == .pdf || cls.mediaKind == .image else {
                throw ToolError("« \(input.lastPathComponent) » n'est ni une image ni un PDF.")
            }
            let isPDF = cls == .pdf
            let ext = isPDF ? "pdf" : Cropper.outputExtension(input)
            let dest = try ctx.destination(base: ToolNaming.cropped(input), ext: ext, near: input)
            let temp = ctx.temporary(for: dest)
            defer { ctx.cleanUp() }
            let outcome = isPDF
                ? try Cropper.cropPDF(input, options: o, to: temp, progress: progress, shouldStop: { ctx.isCancelled })
                : try Cropper.cropImage(input, options: o, to: temp)
            try ctx.checkCancelled()
            let out = try ctx.commit(temp, to: dest)
            ctx.record(inputs: [input], outputs: [out], formatName: isPDF ? "PDF" : ext.uppercased(),
                       note: Self.note(outcome, options: o, pdf: isPDF), started: started)
            return [out]
        }
    }

    static func note(_ r: Cropper.Outcome, options o: CropOptions, pdf: Bool) -> String {
        func dims(_ s: CGSize) -> String {
            pdf ? "\(Int(CropGeometry.millimetres(points: s.width).rounded())) × \(Int(CropGeometry.millimetres(points: s.height).rounded())) mm"
                : "\(Int(s.width)) × \(Int(s.height)) px"
        }
        var parts: [String] = []
        if pdf || r.pages > 1 { parts.append("\(r.pages) page\(r.pages > 1 ? "s" : "")") }
        if r.frames > 1 { parts.append("\(r.frames) images") }
        parts.append("\(dims(r.size)) → \(dims(r.cropped))")
        switch o.mode {
        case .aspectRatio: parts.append("\(o.ratio) · \(o.anchor.label.lowercased())")
        case .margins: if o.autoTrim { parts.append("bords \(o.clampedFuzz) %") }
        }
        return parts.joined(separator: " · ")
    }
}
