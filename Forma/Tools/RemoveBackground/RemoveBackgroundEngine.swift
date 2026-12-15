import Foundation

/// Supprimer l'arrière-plan: each image → `<name>_détouré.png` (or .heic), its subjects on a transparent background
/// (Vision foreground mask), next to the image. An image without a subject is skipped, the others go on.
/// Forma adds: crop to the subject, a plain background colour, HEIC output.
struct RemoveBackgroundRunner: ToolRunner {
    static let tool = ToolID.removeBackground
    static var defaults: RemoveBackgroundOptions { RemoveBackgroundOptions() }

    func run(_ inputs: [URL], _ o: RemoveBackgroundOptions, _ ctx: ToolContext) async throws -> [URL] {
        try await PerInputRun.each(inputs, ctx) { input, progress in
            let started = Date()
            let loaded = try ImageToolIO.load(input)
            progress(0.25)
            guard let cut = try VisionTools.cutout(loaded.image, cropToSubject: o.cropToSubject) else {
                throw ToolSkip("Aucun sujet détecté")
            }
            try ctx.checkCancelled()
            progress(0.6)
            var image = cut.image
            if let rgb = o.backgroundRGB, let flat = VisionTools.flatten(image, on: rgb) { image = flat }
            let dest = try ctx.destination(base: ToolNaming.cutout(input), ext: o.format.ext, near: input)
            let temp = ctx.temporary(for: dest)
            defer { ctx.cleanUp() }
            try ImageToolIO.write(image, props: loaded.props, type: o.format.uti, quality: 0.9, to: temp)
            try ctx.checkCancelled()
            let out = try ctx.commit(temp, to: dest)
            var note = cut.subjects > 1 ? "\(cut.subjects) sujets" : "1 sujet"
            if o.cropToSubject { note += " · recadré (\(image.width) × \(image.height) px)" }
            if o.backgroundRGB != nil { note += " · fond \(o.background.uppercased())" }
            ctx.record(inputs: [input], outputs: [out], formatName: o.format.label, note: note, started: started)
            return [out]
        }
    }
}
