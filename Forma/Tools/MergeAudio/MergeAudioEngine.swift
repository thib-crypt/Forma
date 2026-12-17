import Foundation

/// Fusionner l'audio: N audio files, in list order → `<first> (fusionné).<ext>` next to the first. Streams are copied
/// when the files match (codec, sample rate, channels, profile, depth, codec setup), otherwise encoded for the output
/// format (lossless files stay lossless where the format allows it). Optional chapter markers, one per file: with
/// M4B, an audiobook.
struct MergeAudioRunner: ToolRunner {
    static let tool = ToolID.mergeAudio
    static var defaults: MergeAudioOptions { MergeAudioOptions() }

    func run(_ inputs: [URL], _ options: MergeAudioOptions, _ ctx: ToolContext) async throws -> [URL] {
        guard inputs.count >= 2 else { throw ToolError("Il faut au moins deux fichiers audio à fusionner, dans l'ordre voulu.") }
        let started = Date()
        let infos = try await MediaTools.probe(inputs, for: .mergeAudio)
        let first = inputs[0]
        var ext = options.format.ext(for: first.pathExtension)
        if !ConcatPlanner.audio(infos, outputExt: ext).isCopy, !AudioEncoding.encodable.contains(ext) { ext = "m4a" }
        let base = ToolNaming.custom(options.outputName, ext: ext) ?? ToolNaming.mergedAudio(first: first)
        let destination = try ctx.destination(base: base, ext: ext, near: first)
        let outExt = destination.pathExtension.lowercased()
        let path = ConcatPlanner.audio(infos, outputExt: outExt)
        let chapters = options.addChapters
            ? FFMetadata.chapters(durations: infos.map { $0.audioDuration > 0 ? $0.audioDuration : $0.duration },
                                  titles: zip(infos, inputs).map { FFMetadata.chapterTitle(tags: $0.tags, fileName: $1.lastPathComponent) })
            : nil
        let temp = ctx.temporary(for: destination)
        defer { ctx.cleanUp() }
        try await ctx.cancellable {
            try await MediaAssembly.concatAudio(inputs, infos: infos, path: path, chapters: chapters, to: temp) { ctx.progress($0 * 0.98) }
        }
        try ctx.checkCancelled()
        let out = try ctx.commit(temp, to: destination)
        var note = "\(inputs.count) fichiers · \(MediaFormatting.duration(infos.reduce(0) { $0 + $1.duration })) · "
            + (path.isCopy ? "copie sans perte" : AudioReencoding.keepsEverything(ext: outExt, inputs: infos) ? "réécrit sans perte" : "ré-encodé")
        if chapters != nil { note += AudioOutputFormat.storesChapters(outExt) ? " · \(inputs.count) chapitres" : " · sans chapitres (format)" }
        ctx.record(inputs: inputs, outputs: [out], formatName: outExt.uppercased(), note: note, started: started)
        ctx.progress(1)
        return [out]
    }
}
