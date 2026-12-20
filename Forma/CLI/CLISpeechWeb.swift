import Foundation

/// `forma transcribe` and `forma download`: the same code as the « Transcrire » and « Télécharger une vidéo » tools,
/// with the tools' defaults (not the window's saved choices).
extension CLI {
    static let speechWebUsage = """
    PAROLE & WEB
      forma transcribe <audio|vidéo…> [--language auto|fr|en…] [--format txt|srt|vtt] [--model rapide|hq] [--terms "…"]
                               « <nom>.txt|srt|vtt » à côté de chaque fichier (-o <dossier> pour ailleurs).
                               rapide : transcription d'Apple (défaut) ; hq : whisper.cpp (brew install whisper-cpp
                               + modèle téléchargé depuis l'outil). Sans parole : rien n'est écrit (pas une erreur).
      forma download <liens…|-> [--quality best|2160|1440|1080|720|480|360|audio] [-o <dossier>] [--subs]
                     [--format txt|srt|vtt] [--model rapide|hq]
                               MP4 lisible par QuickTime, nommé d'après le titre (« - » : liens lus sur l'entrée).
                               --subs : transcription à côté (sous-titres du site, sinon transcription sur ce Mac).
                               Contenus protégés (DRM) refusés. Pour un usage personnel.
      forma download --check | --install
                               yt-dlp utilisé (version, origine) ; installe ou met à jour la copie de Forma.
      Ces commandes acceptent aussi --overwrite (transcribe), --json et --quiet. Les résultats vont dans l'historique.
    """

    static func speechWeb(_ command: String, _ args: [String]) -> Int32 {
        command == "transcribe" ? transcribe(args) : download(args)
    }

    // MARK: transcribe

    static func transcribe(_ args: [String]) -> Int32 {
        var rest = args
        var options = TranscribeOptions()
        var io = CLIFileOptions()
        func value() -> String? { rest.isEmpty ? nil : rest.removeFirst() }
        func usageError(_ message: String) -> Int32 { fputs("\(message)\n\n\(speechWebUsage)\n", stderr); return 2 }

        while !rest.isEmpty {
            let a = rest.removeFirst()
            switch io.parse(a, &rest, allowsPattern: true) {
            case .consumed: continue
            case .error(let m): return usageError(m)
            case .notMine: break
            }
            switch a {
            case "--language", "-l":
                guard let v = value(), let code = TranscriptionLanguages.normalize(v) else { return usageError("Langue inconnue. Exemples : auto, fr, en, de, es.") }
                options.language = code
            case "--format", "-f":
                guard let v = value()?.lowercased(), let f = TranscriptFormat(rawValue: v) else { return usageError("--format attend txt, srt ou vtt.") }
                options.format = f
            case "--model", "-m":
                guard let v = value(), let m = TranscriptionModelKind(cli: v) else { return usageError("--model attend rapide ou hq.") }
                options.model = m
            case "--terms":
                guard let v = value() else { return usageError("--terms attend des noms séparés par des virgules.") }
                options.terms = v
            case "-h", "--help": print(speechWebUsage); return 0
            default:
                if a.hasPrefix("-") && a != "-" { return usageError("Option inconnue : \(a)") }
                io.addPath(a)
            }
        }
        // -o is always a folder here: one transcript per file.
        if let o = io.output, !o.hasDirectoryPath { io.output = URL(fileURLWithPath: o.path, isDirectory: true) }
        let inputs: [CLIInput]
        switch checkedInputs(io, usage: speechWebUsage) {
        case .success(let list): inputs = list
        case .failure(let status): return status.code
        }
        let files = inputs.map(\.url)
        if let other = files.first(where: { !ToolID.transcribe.takes($0) }) {
            fputs("✗ Transcrire prend de l'audio ou de la vidéo, pas « \(other.lastPathComponent) ».\n", stderr); return CLIExitCode.unsupportedFormat.rawValue
        }
        guard !files.isEmpty else { return usageError("Aucun fichier.") }

        HistoryStore.shared.enabled = PreferencesStore.loadSnapshot().historyEnabled
        let reporter = CLIReporter(command: "transcribe", options: io)
        let json = reporter.isJSON, quiet = reporter.mode != .text || io.quiet
        let showProgress = !quiet && isatty(fileno(stderr)) != 0
        let current = SpeechWebBox<String>()
        reporter.start(inputs: files.count)
        let optionValues: [String: JSONValue] = ["format": .string(options.format.ext)]
        let planned = inputs.map { input -> String in
            let folder = io.outputFolder(for: input) ?? input.url.deletingLastPathComponent()
            let base = io.pattern.map { renderPattern($0, input: input.url, ext: options.format.ext, index: 1) } ?? ToolNaming.base(input.url)
            return folder.appendingPathComponent(base + "." + options.format.ext).path
        }
        if !(io.pattern ?? "").contains("{sequence"), !(io.pattern ?? "").contains("{index") {
            warnCollisions(planned, inputs: files, reporter: reporter)
        }
        // One context per output folder (a folder given with -o keeps its tree), all in one batch of the history.
        let batch = UUID()
        var contexts: [String: ToolContext] = [:]
        func context(for input: CLIInput, index: Int) -> ToolContext {
            let folder = io.outputFolder(for: input)
            let key = folder?.path ?? ""
            if let c = contexts[key] { return c }
            let c = ToolContext(tool: .transcribe, origin: io.origin, batch: batch, outputOverride: folder, overwrite: io.overwrite) { p in
                guard case .success(let path)? = current.value else { return }
                reporter.progress(URL(fileURLWithPath: path), p)
                if showProgress { fputs("\r\((path as NSString).lastPathComponent) · \(Int(p * 100)) %   ", stderr) }
            }
            if let pattern = io.pattern {
                let indices = Dictionary(files.enumerated().map { ($1.path, $0 + 1) }, uniquingKeysWith: { a, _ in a })
                c.renamer = { url, _ in renderPattern(pattern, input: url, ext: optionValues["format"]?.stringValue ?? "txt", index: indices[url.path] ?? 1) }
            }
            contexts[key] = c
            return c
        }
        let runner = TranscribeRunner()
        var results: [[String: Any]] = []
        var written = 0
        var entries: [UUID] = []
        let started = Date()
        for (n, input) in inputs.enumerated() {
            let file = input.url
            let opts = options
            let ctx = context(for: input, index: n + 1)
            let t0 = Date()
            current.value = .success(file.path)
            let before = ctx.entries.count
            let outcome: Result<[URL], Error> = blocking { try await runner.run([file], opts, ctx) }
            entries += ctx.entries.dropFirst(before)
            if showProgress { fputs("\r\u{1B}[K", stderr) }
            let seconds = (Date().timeIntervalSince(t0) * 100).rounded() / 100
            switch outcome {
            case .success(let outs):
                written += outs.count
                reporter.done(file, outputs: outs, seconds: seconds)
                for o in outs where !quiet { print("✓ \(o.path) · \(o.fileSize.formattedBytes) · \(String(format: "%.1f", seconds)) s") }
                results.append(["input": file.path, "outputs": outs.map(\.path), "seconds": seconds])
            case .failure(let skip as ToolSkipped):
                reporter.skipped(file, skip.reason)
                if !quiet { print("– \(file.lastPathComponent) : \(skip.reason.lowercased())") }
                results.append(["input": file.path, "outputs": [], "noSpeech": true, "seconds": seconds])
            case .failure(let error):
                if error is CancellationError {
                    if reporter.isText { fputs("Interrompu.\n", stderr) }
                    return reporter.finish(.cancelled)
                }
                reporter.failed(file, error)
                if reporter.isText { fputs("✗ \(file.lastPathComponent) : \(error.localizedDescription)\n", stderr) }
                results.append(["input": file.path, "error": error.localizedDescription])
            }
        }
        if json {
            printJSON(["tool": ToolID.transcribe.rawValue, "model": options.model.rawValue, "format": options.format.rawValue,
                       "results": results, "seconds": (Date().timeIntervalSince(started) * 100).rounded() / 100,
                       "history": entries.map(\.uuidString)])
        } else if !quiet, files.count > 1 {
            print("Transcrire : \(written) fichier\(written > 1 ? "s" : "") écrit\(written > 1 ? "s" : "") en \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        }
        return reporter.finish()
    }

    // MARK: download

    static func download(_ args: [String]) -> Int32 {
        var rest = args
        var links: [String] = []
        var quality = DownloadQuality.best
        var io = CLIFileOptions()
        var subs = false
        var transcription = TranscribeOptions()
        var formatGiven = false
        var action: String?
        func value() -> String? { rest.isEmpty ? nil : rest.removeFirst() }
        func usageError(_ message: String) -> Int32 { fputs("\(message)\n\n\(speechWebUsage)\n", stderr); return 2 }

        while !rest.isEmpty {
            let a = rest.removeFirst()
            if a == "--overwrite" { return usageError("--overwrite ne s'applique pas à download : un fichier existant n'est jamais remplacé.") }
            switch io.parse(a, &rest) {
            case .consumed: continue
            case .error(let m): return usageError(m)
            case .notMine: break
            }
            switch a {
            case "--quality", "-q":
                guard let v = value(), let q = DownloadQuality(cli: v) else { return usageError("--quality attend best, 2160, 1440, 1080, 720, 480, 360 ou audio.") }
                quality = q
            case "--subs", "--transcript": subs = true
            case "--format", "-f":
                guard let v = value()?.lowercased(), let f = TranscriptFormat(rawValue: v) else { return usageError("--format attend txt, srt ou vtt.") }
                transcription.format = f
                formatGiven = true
            case "--model", "-m":
                guard let v = value(), let m = TranscriptionModelKind(cli: v) else { return usageError("--model attend rapide ou hq.") }
                transcription.model = m
            case "--language", "-l":
                guard let v = value(), let code = TranscriptionLanguages.normalize(v) else { return usageError("Langue inconnue.") }
                transcription.language = code
            case "--check", "--install": action = a
            case "-h", "--help": print(speechWebUsage); return 0
            case "-":
                let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                links += DownloadLinks.extract(input)
            default:
                if a.hasPrefix("-") { return usageError("Option inconnue : \(a)") }
                let found = DownloadLinks.extract(a)
                guard !found.isEmpty else { return usageError("Ce n'est pas un lien web : \(a)") }
                links += found
            }
        }
        if !formatGiven { transcription.format = .srt }   // --subs: subtitles unless told otherwise
        // `-i <lien>` and `-i -` (one link per line on stdin) give links too.
        links += io.paths.flatMap { DownloadLinks.extract($0) }
        let reporter = CLIReporter(command: "download", options: io)
        let json = reporter.isJSON, quiet = reporter.mode != .text || io.quiet
        let output = io.output

        if action == "--check" { return ytDlpCheck(json: json) }
        if action == "--install" {
            let r: Result<YtDlpUpdate, Error> = blocking { try await YtDlp.installOrUpdate() }
            switch r {
            case .success(let u):
                if json { printJSON(["ytDlp": u.message]) } else { print("✓ \(u.message)") }
                return 0
            case .failure(let e):
                fputs("✗ \(e.localizedDescription)\n", stderr); return exitCode(for: e).rawValue
            }
        }
        var seen = Set<String>()
        links = links.filter { seen.insert($0).inserted }
        guard !links.isEmpty else { return usageError("Aucun lien.") }

        let found: Result<YtDlpBinary?, Error> = blocking { await YtDlp.locate() }
        guard case .success(let binary?) = found else {
            fputs("✗ \(DownloadFailure.toolMissing.message) (forma download --install)\n", stderr); return CLIExitCode.toolMissing.rawValue
        }
        if YtDlp.jsRuntime() == nil, !quiet {
            fputs("! Aucun moteur JavaScript (deno, node ou bun) : certaines vidéos YouTube peuvent manquer de qualités.\n", stderr)
        }
        HistoryStore.shared.enabled = PreferencesStore.loadSnapshot().historyEnabled
        let folder = output ?? VideoDownloadOptions().destination
        let ctx = ToolContext(tool: .videoDownload, origin: io.origin)
        let showProgress = !quiet && isatty(fileno(stderr)) != 0
        var results: [[String: Any]] = []
        reporter.start(inputs: links.count)
        for link in links {
            let t0 = Date()
            let transcript = subs ? transcription : nil
            let quality = quality
            let r: Result<DownloadedVideo, Error> = blocking {
                try await DownloadJob.run(link: link, probe: nil, quality: quality, folder: folder, transcript: transcript,
                                          binary: binary, ctx: ctx) { p in
                    if let f = p.fraction { reporter.progress(URL(string: link), f) }
                    guard showProgress else { return }
                    let pct = p.fraction.map { "\(Int($0 * 100)) % · " } ?? ""
                    fputs("\r\u{1B}[K\(pct)\(p.label)", stderr)
                }
            }
            if showProgress { fputs("\r\u{1B}[K", stderr) }
            let seconds = (Date().timeIntervalSince(t0) * 100).rounded() / 100
            switch r {
            case .success(let v):
                var extra: [String: JSONValue] = ["link": .string(link)]
                if let w = v.warning { extra["warning"] = .string(w) }
                reporter.done(nil, outputs: [v.file] + (v.transcript.map { [$0] } ?? []), seconds: seconds, extra: extra)
                if !quiet {
                    print("✓ \(v.file.path) · \(v.file.fileSize.formattedBytes) · \(String(format: "%.1f", seconds)) s")
                    if let t = v.transcript { print("✓ \(t.path)\(v.transcriptSource == .captions ? " (sous-titres du site)" : " (transcription)")") }
                    if let w = v.warning { print("! \(w)") }
                }
                var entry: [String: Any] = ["link": link, "file": v.file.path, "size": v.file.fileSize, "seconds": seconds]
                if let t = v.transcript { entry["transcript"] = t.path; entry["transcriptSource"] = v.transcriptSource == .captions ? "site" : "local" }
                if let w = v.warning { entry["warning"] = w }
                results.append(entry)
            case .failure(let error):
                if error is CancellationError {
                    if reporter.isText { fputs("Interrompu.\n", stderr) }
                    return reporter.finish(.cancelled)
                }
                let failure = (error as? DownloadError)?.failure
                reporter.failed(URL(string: link), error)
                if reporter.isText {
                    let hint = failure == .outdatedTool ? " (forma download --install)" : ""
                    fputs("✗ \(link) : \(error.localizedDescription)\(hint)\n", stderr)
                }
                var entry: [String: Any] = ["link": link, "error": error.localizedDescription]
                if let failure { entry["reason"] = failure.rawValue }
                if let d = (error as? DownloadError)?.detail, !d.isEmpty { entry["detail"] = d }
                results.append(entry)
            }
        }
        if json {
            printJSON(["tool": ToolID.videoDownload.rawValue, "ytDlp": ["path": binary.path, "version": binary.version?.description ?? "",
                                                                       "source": binary.source.rawValue],
                       "results": results, "history": ctx.entries.map(\.uuidString)])
        }
        return reporter.finish()
    }

    private static func ytDlpCheck(json: Bool) -> Int32 {
        let r: Result<(YtDlpBinary?, YtDlpBinary?), Error> = blocking { (await YtDlp.locate(), await YtDlp.managed()) }
        guard case .success(let (best, managed)) = r else { return 1 }
        let js = YtDlp.jsRuntime()
        if json {
            var o: [String: Any] = ["managedFolder": YtDlp.managedFolder.path, "av1Hardware": YtDlp.av1Playable,
                                    "jsRuntime": js.map { "\($0.name):\($0.path)" } ?? "", "ffmpeg": YtDlp.ffmpeg ?? ""]
            if let best { o["ytDlp"] = ["path": best.path, "version": best.version?.description ?? "", "source": best.source.rawValue] }
            if let managed { o["managed"] = managed.version?.description ?? "" }
            printJSON(o)
        } else {
            if let best {
                print("yt-dlp \(best.version?.description ?? "?") · \(best.source.label) · \(best.path)")
            } else {
                print("yt-dlp absent : forma download --install")
            }
            print("Copie de Forma : \(managed.map { $0.version?.description ?? "?" } ?? "non installée") · \(YtDlp.managedFolder.path)")
            print("Moteur JavaScript : \(js.map { "\($0.name) (\($0.path))" } ?? "aucun")")
            print("ffmpeg : \(YtDlp.ffmpeg ?? "absent") · AV1 matériel : \(YtDlp.av1Playable ? "oui" : "non")")
        }
        return best == nil ? CLIExitCode.toolMissing.rawValue : 0
    }

    /// Runs async work from the CLI's (blocked) main thread.
    private static func blocking<T>(_ body: @escaping @Sendable () async throws -> T) -> Result<T, Error> {
        let box = SpeechWebBox<T>()
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.value = .success(try await body()) } catch { box.value = .failure(error) }
            sem.signal()
        }
        sem.wait()
        return box.value ?? .failure(CancellationError())
    }
}

private final class SpeechWebBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<T, Error>?
    var value: Result<T, Error>? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
