import Foundation

/// Icônes d'app: one image → a folder `<name> (icônes d'app)` next to it, holding `AppIcon.icns`, `AppIcon.ico` and
/// `AppIcon.appiconset` (the formats chosen). Only when the CLI asks (`forma app-icons <image> -o <dossier>`) do the
/// icons go straight into the output folder; the other callers with an output folder (watched folders, the Finder, the
/// Share menu) keep one folder per image, named after it.
struct AppIconsRunner: ToolRunner {
    static let tool = ToolID.appIcons
    static var defaults: AppIconsOptions { AppIconsOptions() }

    func run(_ inputs: [URL], _ o: AppIconsOptions, _ ctx: ToolContext) async throws -> [URL] {
        guard o.hasTarget else { throw ToolError("Choisissez au moins un format d'icône (macOS, Windows ou iOS).") }
        let direct = o.writesIntoOutputFolder(hasOutputFolder: ctx.outputOverride != nil, inputs: inputs.count)
        return try await PerInputRun.each(inputs, ctx) { input, progress in
            let started = Date()
            let loaded = try ImageToolIO.load(input)
            let side = min(loaded.image.width, loaded.image.height)
            progress(0.1)
            var outputs: [URL] = []
            var note = ""
            if direct {
                // Built aside, then each icon moved into the chosen folder under a free name.
                let staging = OutputResolver.tempURL(ext: "", near: ctx.outputOverride!)
                defer { try? FileManager.default.removeItem(at: staging) }
                let made = try await IconMaker.make(from: loaded.image, options: o, into: staging) { progress(0.1 + $0 * 0.8) }
                try ctx.checkCancelled()
                for file in made.files {
                    let dest = try ctx.destination(base: file.deletingPathExtension().lastPathComponent, ext: file.pathExtension, near: input)
                    outputs.append(try ctx.commit(file, to: dest))
                }
                note = made.note
            } else {
                let dest = try ctx.destination(base: ToolNaming.appIconsFolder(input), ext: "", near: input)
                let temp = ctx.temporary(for: dest)
                defer { ctx.cleanUp() }
                let made = try await IconMaker.make(from: loaded.image, options: o, into: temp) { progress(0.1 + $0 * 0.8) }
                try ctx.checkCancelled()
                outputs = [try ctx.commit(temp, to: dest)]
                note = made.note
            }
            if side < IconSizes.recommendedSource { note += " · source \(side) px, agrandie" }
            ctx.record(inputs: [input], outputs: outputs, formatName: "Icônes", note: note, started: started)
            return outputs
        }
    }
}
