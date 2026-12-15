import Foundation

/// Découper par chapitres: each chaptered audiobook → `Livre - 01 - Titre.<ext>`… next to it, tagged with the title
/// and the track number. Copied without re-encoding unless the output format changes the codec. A file without
/// chapters stops with `noChapters` (the window and the CLI report it and go on with the others).
struct SplitChaptersRunner: ToolRunner {
    static let tool = ToolID.splitChapters
    static var defaults: SplitChaptersOptions { SplitChaptersOptions() }

    func run(_ inputs: [URL], _ options: SplitChaptersOptions, _ ctx: ToolContext) async throws -> [URL] {
        guard !inputs.isEmpty else { throw ToolError("Ajoutez un livre audio à découper.") }
        var written: [URL] = []
        for (n, input) in inputs.enumerated() {
            try ctx.checkCancelled()
            let started = Date()
            let info = try await MediaTools.probe([input], for: .splitChapters)[0]
            let chapters = await MediaAssembly.chapters(input, probe: info)
            guard !chapters.isEmpty else { throw MediaToolError.noChapters(input.lastPathComponent) }
            var ext = options.format.ext(for: input.pathExtension)
            let copy = info.audioCodec.map { ConcatPlanner.containerTakes(audio: $0, ext: ext) } ?? false
            if !copy, !AudioEncoding.encodable.contains(ext) { ext = "m4a" }
            let book = ToolNaming.base(input)
            let titles = chapters.enumerated().map { i, c in
                (c.title?.isEmpty == false ? c.title! : "Chapitre \(i + 1)")
            }
            let destinations = try chapters.indices.map {
                try ctx.destination(base: ToolNaming.chapter(book: book, number: $0 + 1, count: chapters.count, title: chapters[$0].title),
                                    ext: ext, near: input)
            }
            let temps = destinations.map(ctx.temporary(for:))
            defer { ctx.cleanUp() }
            let share = 1 / Double(inputs.count)
            let done = ChapterCounter()
            try await ctx.cancellable {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    var next = 0
                    func add() {
                        let i = next
                        next += 1
                        group.addTask {
                            try await MediaAssembly.extractChapter(input, info: info, chapter: chapters[i], number: i + 1, count: chapters.count,
                                                                   title: titles[i], book: book, to: temps[i])
                            let k = done.increment()
                            ctx.progress((Double(n) + 0.98 * Double(k) / Double(chapters.count)) * share)
                        }
                    }
                    for _ in 0..<min(copy ? 4 : SystemInfo.performanceCores, chapters.count) { add() }
                    while try await group.next() != nil {
                        if next < chapters.count { add() }
                    }
                }
            }
            try ctx.checkCancelled()
            let outs = try zip(temps, destinations).map { try ctx.commit($0, to: $1) }
            ctx.record(inputs: [input], outputs: outs, formatName: ext.uppercased(),
                       note: "\(outs.count) chapitre\(outs.count > 1 ? "s" : "") · " + (copy ? "copie sans perte" : "converti en \(ext.uppercased())"),
                       started: started)
            written += outs
        }
        ctx.progress(1)
        return written
    }
}

private final class ChapterCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func increment() -> Int { lock.withLock { n += 1; return n } }
}
