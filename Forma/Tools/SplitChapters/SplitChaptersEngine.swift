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
            // Names fit in 255 bytes with the watched folder's prefix and suffix and a collision number: a longer one
            // would only fail at the end, once the chapter is encoded.
            let budget = ToolNaming.baseNameBudget(ext: ext, around: ctx.namePrefix + ctx.nameSuffix)
            let destinations = try chapters.indices.map {
                try ctx.destination(base: ToolNaming.chapter(book: book, number: $0 + 1, count: chapters.count, title: chapters[$0].title,
                                                             maxBytes: budget),
                                    ext: ext, near: input)
            }
            let temps = destinations.map(ctx.temporary(for:))
            defer { ctx.cleanUp() }
            let share = 1 / Double(inputs.count)
            // Each chapter goes into place as soon as it is encoded: a stop or a failure keeps those already done, and
            // they are recorded (so undo removes them) before the run reports how it ended.
            var outs = [URL?](repeating: nil, count: chapters.count)
            var failure: Error?
            await ctx.cancellable {
                await withTaskGroup(of: (Int, Error?).self) { group in
                    var next = 0
                    func add() {
                        let i = next
                        next += 1
                        group.addTask {
                            do {
                                try await MediaAssembly.extractChapter(input, info: info, chapter: chapters[i], number: i + 1, count: chapters.count,
                                                                       title: titles[i], book: book, to: temps[i])
                                return (i, nil)
                            } catch {
                                return (i, error)
                            }
                        }
                    }
                    for _ in 0..<min(copy ? 4 : SystemInfo.performanceCores, chapters.count) { add() }
                    while let (i, error) = await group.next() {
                        if let error {
                            if failure == nil { failure = error }
                            group.cancelAll()
                        } else {
                            do {
                                outs[i] = try ctx.commit(temps[i], to: destinations[i])
                            } catch {
                                if failure == nil { failure = error }
                                group.cancelAll()
                            }
                        }
                        let k = outs.lazy.filter { $0 != nil }.count
                        ctx.progress((Double(n) + 0.98 * Double(k) / Double(chapters.count)) * share)
                        if failure == nil, !ctx.isCancelled, next < chapters.count { add() }
                    }
                }
            }
            let made = outs.compactMap { $0 }
            let whole = made.count == chapters.count
            if !made.isEmpty {
                var note = "\(made.count) chapitre\(made.count > 1 ? "s" : "")" + (whole ? "" : " sur \(chapters.count)")
                note += " · " + (copy ? "copie sans perte" : "converti en \(ext.uppercased())")
                if !whole { note += ctx.isCancelled ? " · arrêté" : " · inachevé" }
                ctx.record(inputs: [input], outputs: made, formatName: ext.uppercased(), note: note, started: started)
                written += made
            }
            guard !whole else { continue }
            // Partial: a stop ends the run (what is done stays); an error fails this book, saying what was kept.
            if let failure, !(failure is CancellationError), !ctx.isCancelled {
                guard !made.isEmpty else { throw failure }
                throw ToolError("\(made.count) chapitre\(made.count > 1 ? "s" : "") sur \(chapters.count) écrit\(made.count > 1 ? "s" : "")"
                                + " (gardé\(made.count > 1 ? "s" : "") dans l'Historique), puis : \(failure.localizedDescription)")
            }
            throw CancellationError()
        }
        ctx.progress(1)
        return written
    }
}
