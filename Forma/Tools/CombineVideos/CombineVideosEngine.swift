import Foundation

/// Assembler des vidéos: N videos, in list order → `<first> (combiné).<ext>` next to the first. Streams are copied
/// when the clips match (codec, size, frame rate), otherwise they are fitted to the first clip's canvas and encoded.
struct CombineVideosRunner: ToolRunner {
    static let tool = ToolID.combineVideos
    static var defaults: CombineVideosOptions { CombineVideosOptions() }

    func run(_ inputs: [URL], _ options: CombineVideosOptions, _ ctx: ToolContext) async throws -> [URL] {
        guard inputs.count >= 2 else { throw ToolError("Il faut au moins deux vidéos à assembler, dans l'ordre voulu.") }
        let started = Date()
        let infos = try await MediaTools.probe(inputs, for: .combineVideos)
        let first = inputs[0]
        var ext = options.format.ext(for: first.pathExtension)
        if !ConcatPlanner.video(infos, outputExt: ext).isCopy, !VideoOutputFormat.encodable.contains(ext) { ext = "mp4" }
        let base = ToolNaming.custom(options.outputName, ext: ext) ?? ToolNaming.combinedVideo(first: first)
        let destination = try ctx.destination(base: base, ext: ext, near: first)
        // An explicit output file (CLI -o) sets the container.
        let path = ConcatPlanner.video(infos, outputExt: destination.pathExtension.lowercased())
        let temp = ctx.temporary(for: destination)
        defer { ctx.cleanUp() }
        try await ctx.cancellable {
            try await MediaAssembly.concatVideos(inputs, infos: infos, path: path, to: temp) { ctx.progress($0 * 0.98) }
        }
        try ctx.checkCancelled()
        let out = try ctx.commit(temp, to: destination)
        let length = MediaFormatting.duration(infos.reduce(0) { $0 + $1.pictureDuration })
        var note = "\(inputs.count) vidéos · \(length) · \(path.isCopy ? "copie sans perte" : "ré-encodé")"
        if !path.isCopy, infos.contains(where: \.needsSDRConversion) {
            note += await MediaAssembly.canConvertColors() ? " · HDR converti en SDR" : " · \(VideoFix.unconvertedNote)"
        }
        ctx.record(inputs: inputs, outputs: [out], formatName: destination.pathExtension.uppercased(), note: note, started: started)
        ctx.progress(1)
        return [out]
    }
}
