import Foundation

// What every file command of `forma` shares: the common options (`-i`, `-o`, `--overwrite`, the output mode,
// `--origin`, `--pattern`), the inputs (stdin, folders that keep their tree under `-o`), the NDJSON events and the
// exit codes. The contract itself (codes, events, modes) is in Shared/CLIContract.swift, tested.

// MARK: - Common options

/// The options every file command reads the same way.
struct CLIFileOptions {
    var output: URL?
    var overwrite = false
    var json = false
    var ndjson = false
    var text = false
    var quiet = false
    var origin: HistoryOrigin = .cli
    var pattern: String?
    /// Inputs in the order given: positional paths, `-i <path>`, and the lines of stdin for `-i -` (or a bare `-`).
    var paths: [String] = []
    private var stdinRead = false

    enum Outcome { case notMine, consumed, error(String) }

    /// Reads `arg` when it is a shared option, taking its value from the front of `rest`. `allowsPattern`: the
    /// command names one result per input, so `--pattern` applies.
    mutating func parse(_ arg: String, _ rest: inout [String], allowsPattern: Bool = false) -> Outcome {
        func value() -> String? { rest.isEmpty ? nil : rest.removeFirst() }
        switch arg {
        case "-o", "--out", "--output":
            guard let v = value() else { return .error("\(arg) attend un dossier (ou un fichier).") }
            output = URL(fileURLWithPath: (v as NSString).expandingTildeInPath, isDirectory: v.hasSuffix("/"))
        case "-i", "--input":
            guard let v = value() else { return .error("\(arg) attend un chemin, ou - pour lire les chemins sur l'entrée standard.") }
            addPath(v)
        case "--overwrite": overwrite = true
        case "--json": json = true
        case "--ndjson": ndjson = true
        case "--text": text = true
        case "--quiet": quiet = true
        case "--origin":
            guard let v = value(), let o = HistoryOrigin(rawValue: v) else { return .error("Origine inconnue.") }
            origin = o
        case "--pattern" where allowsPattern:
            guard let v = value(), !v.trimmingCharacters(in: .whitespaces).isEmpty else {
                return .error("--pattern attend un motif, par exemple '{original}-{sequence:3}'.")
            }
            guard !v.contains("/") else { return .error("--pattern ne fait que nommer les fichiers : pas de « / ».") }
            pattern = v
        default:
            return .notMine
        }
        return .consumed
    }

    /// A positional path; `-` reads the paths on stdin (once).
    mutating func addPath(_ p: String) {
        if p == "-" {
            guard !stdinRead else { return }
            stdinRead = true
            let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            paths += CLIPaths.parseList(text)
        } else {
            paths.append((p as NSString).expandingTildeInPath)
        }
    }

    var mode: CLIOutputMode {
        CLIOutputMode.resolve(json: json, ndjson: ndjson, text: text, quiet: quiet, stdoutIsTerminal: isatty(STDOUT_FILENO) != 0,
                              environment: ProcessInfo.processInfo.environment)
    }

    /// The first given path that does not exist.
    var missing: String? { paths.first { !FileManager.default.fileExists(atPath: $0) } }

    /// The given files in their order, and the files of the given folders (Finder order, hidden files and packages
    /// skipped) with the folder they come from.
    func inputs(recursive: Bool = true) -> [CLIInput] {
        var out: [CLIInput] = []
        for p in paths {
            let url = URL(fileURLWithPath: p)
            if url.isDirectory {
                out += FinderOrder.sorted(Pipeline.expand([url], recursive: recursive)).map { CLIInput(url: $0, root: url) }
            } else if FileDetection.classify(url) != .unsupported {
                out.append(CLIInput(url: url, root: nil))
            }
        }
        return out
    }

    /// Whether `-o` names a folder (results go inside, the tree of a folder input is kept) rather than one file.
    var outputIsFolder: Bool {
        guard let o = output else { return false }
        return o.hasDirectoryPath || o.isDirectory || o.pathExtension.isEmpty
    }

    /// Where the result of `input` goes under `-o`: the folder itself, or the same subfolder as in the folder given.
    func outputFolder(for input: CLIInput) -> URL? {
        guard let o = output else { return nil }
        guard outputIsFolder, let root = input.root,
              let rel = CLIPaths.relativeFolder(of: input.url.path, under: root.path), !rel.isEmpty else { return o }
        return o.appendingPathComponent(rel, isDirectory: true)
    }
}

/// One input file, and the folder of the command line it was found in.
struct CLIInput: Sendable {
    let url: URL
    let root: URL?
}

// MARK: - Reporter

/// Writes what a file command does, in the chosen mode: nothing in text mode (each command keeps its 1.x lines),
/// one event per line in NDJSON mode, nothing either in JSON mode (the command prints its document). Counts the
/// results and failures, and gives the exit code.
final class CLIReporter: @unchecked Sendable {
    let command: String
    let mode: CLIOutputMode
    let quiet: Bool
    private let lock = NSLock()
    private let started = Date()
    private var produced = 0
    private var succeeded = 0
    private var failedCount = 0
    private var skippedCount = 0
    private var firstFailure: CLIExitCode?
    private var lastProgress: [String: (Double, Date)] = [:]

    init(command: String, options: CLIFileOptions) {
        self.command = command
        self.mode = options.mode
        self.quiet = options.quiet
    }

    init(command: String, mode: CLIOutputMode, quiet: Bool = false) {
        self.command = command
        self.mode = mode
        self.quiet = quiet
    }

    /// Lines for a person on stdout.
    var showsText: Bool { mode == .text && !quiet }
    /// Text mode (also quiet): per-file errors go to stderr as in 1.x.
    var isText: Bool { mode == .text }
    var isJSON: Bool { mode == .json }
    var isNDJSON: Bool { mode == .ndjson }

    func emit(_ event: CLIEvent) {
        guard mode == .ndjson else { return }
        let line = event.jsonLine + "\n"
        lock.withLock {
            FileHandle.standardOutput.write(Data(line.utf8))
        }
    }

    func start(inputs: Int) { emit(.start(command: command, inputs: inputs)) }

    /// A file's path, a link as typed.
    private static func label(_ url: URL?) -> String? { url.map { $0.isFileURL ? $0.path : $0.absoluteString } }

    /// At most ~10 events a second per input, and always the end.
    func progress(_ input: URL?, _ fraction: Double) {
        guard mode == .ndjson else { return }
        let key = input?.path ?? ""
        let now = Date()
        let send: Bool = lock.withLock {
            if let (last, at) = lastProgress[key], fraction < 1, now.timeIntervalSince(at) < 0.1 || abs(fraction - last) < 0.01 { return false }
            lastProgress[key] = (fraction, now)
            return true
        }
        if send { emit(.progress(input: Self.label(input), fraction: fraction)) }
    }

    func done(_ input: URL?, outputs: [URL], seconds: Double? = nil, extra: [String: JSONValue] = [:]) {
        lock.withLock { produced += outputs.count; succeeded += 1 }
        emit(.done(input: Self.label(input), outputs: outputs.map { CLIEventOutput(path: $0.path, size: $0.totalSize) }, seconds: seconds, extra: extra))
    }

    func skipped(_ input: URL?, _ reason: String) {
        lock.withLock { skippedCount += 1 }
        emit(.skipped(input: Self.label(input), reason: reason))
    }

    /// Counts a failed input; returns its code.
    @discardableResult
    func failed(_ input: URL?, _ error: Error) -> CLIExitCode {
        failed(input, message: error.localizedDescription, code: CLI.exitCode(for: error))
    }

    @discardableResult
    func failed(_ input: URL?, message: String, code: CLIExitCode) -> CLIExitCode {
        lock.withLock {
            failedCount += 1
            if firstFailure == nil { firstFailure = code }
        }
        emit(.failed(input: Self.label(input), error: message, code: code))
        return code
    }

    /// A warning: on stderr in text mode, an event in NDJSON mode.
    func warning(_ message: String) {
        switch mode {
        case .ndjson: emit(.warning(message))
        case .text: if !quiet { fputs("⚠︎ \(message)\n", stderr) }
        case .json: break
        }
    }

    var counts: (produced: Int, succeeded: Int, failed: Int, skipped: Int) {
        lock.withLock { (produced, succeeded, failedCount, skippedCount) }
    }

    /// The code of the batch so far.
    var code: CLIExitCode {
        // An input left as it was (already optimized, no speech…) is not a failure: next to a failure, the batch is partial.
        lock.withLock { CLIExitCode.batch(succeeded: succeeded + skippedCount, failed: failedCount, failure: firstFailure ?? .generic) }
    }

    /// Ends the stream with `completed` and returns the exit code (`override` for a run stopped as a whole).
    func finish(_ override: CLIExitCode? = nil) -> Int32 {
        let c = override ?? code
        let n = counts
        emit(.completed(produced: n.produced, failed: n.failed, skipped: n.skipped, seconds: Date().timeIntervalSince(started), code: c))
        return c.rawValue
    }
}

// MARK: - Exit codes of Forma's errors

extension CLI {
    /// The exit code of an error: Foundation's (missing file, disk, network, stop), then Forma's own types. Errors that
    /// are only a message (`ToolError`) are read for the few cases scripts care about: an engine to install, a file
    /// gone, a format refused.
    static func exitCode(for error: Error) -> CLIExitCode {
        if let c = CLIExitCode.classify(foundation: error) { return c }
        switch error {
        case let e as ImageToolError:
            switch e {
            case .unreadable: return .corruptInput
            case .unwritable: return .ioFailure
            case .locked: return .unsupportedFormat
            }
        case let e as PDFToolError:
            switch e {
            case .unreadable, .unreadableImage, .noPages: return .corruptInput
            case .locked: return .unsupportedFormat
            case .writeFailed: return .ioFailure
            case .nothingToMerge, .keepOnePage, .nothingToCreate: return .usage
            case .pageCopyFailed: return .generic
            }
        case let e as TranscriptionError:
            switch e {
            case .noAudio, .unsupportedLanguage, .languageNotDetected: return .unsupportedFormat
            case .unreadable: return .corruptInput
            case .modelInstallFailed, .modelMissing: return .modelMissing
            case .whisperMissing: return .toolMissing
            case .whisperFailed: return .generic
            }
        case let e as DownloadError:
            switch e.failure {
            case .network, .rateLimit, .botCheck: return .serverUnreachable
            case .toolMissing, .outdatedTool: return .toolMissing
            case .drm, .unsupported, .playlist, .notLive, .qualityUnavailable, .noFormats: return .unsupportedFormat
            default: return .generic
            }
        case let e as FetchError:
            switch e {
            case .offline, .server: return .serverUnreachable
            case .diskFull, .cannotSave: return .ioFailure
            case .wrongBytes: return .corruptInput
            }
        case let e as DropError:
            switch e {
            case .network, .server, .tooManyAttempts: return .serverUnreachable
            case .missingFile: return .inputMissing
            case .badURL: return .usage
            default: return .generic
            }
        case let e as DeviceMockupError:
            switch e {
            case .unreadable: return .corruptInput
            case .screenNotFound: return .unsupportedFormat
            case .screenOutside: return .usage
            }
        case is PageRangeError, is ToolJobs.PlanError: return .usage
        case is MediaToolError: return .unsupportedFormat
        case let e as ToolError:
            let m = e.message
            if m.contains("brew install") || m.contains("n'est pas installé") || m.contains("est nécessaire") || m.contains("https://brew.sh") { return .toolMissing }
            if m.contains("n'existe plus") || m.contains("introuvable") { return .inputMissing }
            if m.contains("pas pris en charge") || m.contains("ne peut pas être converti") || m.contains("ne peut être converti")
                || m.contains("Choisissez un format") || m.contains("ne prend pas") { return .unsupportedFormat }
            if m.contains("abîmé") || m.contains("illisible") || m.contains("n'a pas pu être lu") { return .corruptInput }
            return .generic
        default:
            return .generic
        }
    }

    /// Prints a usage error and returns 2.
    static func usageFailure(_ message: String, _ usage: String = "") -> Int32 {
        fputs(message + (usage.isEmpty ? "" : "\n\(usage)") + "\n", stderr)
        return CLIExitCode.usage.rawValue
    }

    /// The shared checks before a file command runs: a given path that does not exist (4), nothing to work on (2).
    /// Returns the inputs, or the exit code to return.
    static func checkedInputs(_ options: CLIFileOptions, recursive: Bool = true, usage: String) -> Result<[CLIInput], CLIExitStatus> {
        if let missing = options.missing {
            fputs("✗ Introuvable : \(missing)\n", stderr)
            return .failure(CLIExitStatus(.inputMissing))
        }
        if options.paths.isEmpty { return .failure(CLIExitStatus(usageFailure("Aucun fichier.", usage))) }
        return .success(options.inputs(recursive: recursive))
    }

    /// Two inputs of the batch that would get the same result: said once (the later ones are numbered).
    static func warnCollisions(_ planned: [String], inputs: [URL], reporter: CLIReporter) {
        for group in OutputCollisions.groups(planned) {
            let names = group.map { inputs[$0].path }
            let target = (planned[group[0]] as NSString).lastPathComponent
            func short(_ p: String) -> String { p.split(separator: "/").suffix(2).joined(separator: "/") }
            reporter.warning("\(names.count) fichiers donneraient « \(target) » : \(names.map(short).joined(separator: ", ")). "
                             + "Les suivants sont numérotés. Pour d'autres noms : --pattern '{original}-{sequence}', ou passez leur dossier pour garder l'arborescence.")
        }
    }
}

/// An exit status carried in a `Result`.
struct CLIExitStatus: Error {
    let code: Int32
    init(_ code: CLIExitCode) { self.code = code.rawValue }
    init(_ code: Int32) { self.code = code }
}

// MARK: - Running a tool

/// What a tool run gave, for the command's own lines and its `--json` document.
struct CLIToolOutcome {
    var outputs: [URL] = []
    /// The error that stopped the run (or its single input), nil when it went to the end.
    var error: Error?
    var elapsed: TimeInterval = 0
    var skipped: [ToolIssue] = []
    var failed: [ToolIssue] = []
    var entries: [UUID] = []
}

extension CLI {
    /// Runs `tool` on `inputs` through its runner, as the window does, and reports file by file. `perFile`: the tool
    /// makes one result per input, so a folder given with `-o` keeps its tree (one run per subfolder, one batch in
    /// the history) and `--pattern` names the results. Otherwise `-o` is passed as is (a folder or a file).
    static func runTool(_ tool: ToolID, inputs: [CLIInput], options: Data, io: CLIFileOptions, reporter: CLIReporter,
                        perFile: Bool, optionValues: [String: JSONValue] = [:]) -> CLIToolOutcome {
        guard let runner = ToolRunners.runner(for: tool) else { return CLIToolOutcome(error: ToolJobs.PlanError.missingTool) }
        HistoryStore.shared.enabled = PreferencesStore.loadSnapshot().historyEnabled
        // Groups of inputs that share an output folder, in the order given.
        var groups: [(folder: URL?, inputs: [URL])] = []
        if perFile, io.output != nil {
            for input in inputs {
                let folder = io.outputFolder(for: input)
                if let last = groups.last, last.folder == folder { groups[groups.count - 1].inputs.append(input.url) }
                else { groups.append((folder, [input.url])) }
            }
        } else {
            groups = [(io.output, inputs.map(\.url))]
        }
        if perFile {
            let planned = inputs.map { input -> String in
                guard let r = tool.plannedResult(for: input.url, options: optionValues) else { return "\u{0}" + input.url.path }
                let folder = io.outputFolder(for: input) ?? input.url.deletingLastPathComponent()
                let base = io.pattern.map { renderPattern($0, input: input.url, ext: r.ext, index: 1) } ?? r.base
                return folder.appendingPathComponent(r.ext.isEmpty ? base : base + "." + r.ext).path
            }
            if io.pattern == nil || !(io.pattern ?? "").contains("{sequence") && !(io.pattern ?? "").contains("{index") {
                warnCollisions(planned, inputs: inputs.map(\.url), reporter: reporter)
            }
        }
        let indices = Dictionary(inputs.enumerated().map { ($1.url.path, $0 + 1) }, uniquingKeysWith: { a, _ in a })
        let batch = UUID()
        let total = Double(max(1, inputs.count))
        var outcome = CLIToolOutcome()
        let started = Date()
        var before = 0
        for group in groups {
            let offset = Double(before), share = Double(group.inputs.count)
            let ctx = ToolContext(tool: tool, origin: io.origin, batch: batch, outputOverride: group.folder, overwrite: io.overwrite,
                                  progress: { f in reporter.progress(nil, (offset + f * share) / total) })
            ctx.observer = { event in
                switch event {
                case .recorded(let ins, let outs):
                    reporter.done(ins.first, outputs: outs,
                                  extra: ins.count > 1 ? ["inputs": .array(ins.map { .string($0.path) })] : [:])
                case .skipped(let u, let reason): reporter.skipped(u, reason)
                case .failed(let u, let message, let error):
                    reporter.failed(u, message: message, code: error.map(exitCode(for:)) ?? .generic)
                }
            }
            if perFile, let pattern = io.pattern {
                ctx.renamer = { input, _ in
                    renderPattern(pattern, input: input, ext: tool.plannedResult(for: input, options: optionValues)?.ext ?? "",
                                  index: indices[input.path] ?? 1)
                }
            }
            let box = CLIRunBox()
            let sem = DispatchSemaphore(value: 0)
            let urls = group.inputs
            Task.detached {
                do { box.set(.success(try await runner.run(urls, options: options, context: ctx))) } catch { box.set(.failure(error)) }
                sem.signal()
            }
            sem.wait()
            outcome.skipped += ctx.issues.filter(\.skipped)
            outcome.failed += ctx.issues.filter { !$0.skipped }
            outcome.entries += ctx.entries
            switch box.result {
            case .success(let outs)?: outcome.outputs += outs
            case .failure(let error)?:
                // A run stopped by an error that was not already told file by file (one input, or nothing written).
                if error is CancellationError { outcome.error = error; break }
                let told = Set(ctx.issues.map(\.input.path))
                let first = group.inputs.first { !told.contains($0.path) }
                reporter.failed(group.inputs.count == 1 ? group.inputs.first : first, error)
                if outcome.error == nil { outcome.error = error }
            case nil: break
            }
            if outcome.error is CancellationError { break }
            before += group.inputs.count
        }
        outcome.elapsed = Date().timeIntervalSince(started)
        return outcome
    }

    /// `--pattern` for one input of a tool: the tokens of the pipeline's names, `{format}` being the result's extension.
    static func renderPattern(_ pattern: String, input: URL, ext: String, index: Int) -> String {
        var values = NamePattern.context(for: input, format: FormatCatalog.format("PNG")!, index: index)
        values.format = ext
        let name = NamePattern.render(pattern, values).replacingOccurrences(of: "/", with: "-")
        return name.isEmpty ? input.deletingPathExtension().lastPathComponent : name
    }

    /// The exit code of a tool run, once its events are out.
    static func finish(_ outcome: CLIToolOutcome, _ reporter: CLIReporter) -> Int32 {
        if outcome.error is CancellationError {
            if reporter.isText { fputs("Interrompu.\n", stderr) }
            return reporter.finish(.cancelled)
        }
        return reporter.finish()
    }
}

private final class CLIRunBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<[URL], Error>?
    func set(_ r: Result<[URL], Error>) { lock.withLock { value = r } }
    var result: Result<[URL], Error>? { lock.withLock { value } }
}

// MARK: - Help

extension CLI {
    /// `forma <commande> --help`: the command's own text when it has one, then the shared options and the exit codes;
    /// otherwise the help made from the command table.
    static func helpText(_ cmd: String, _ rest: [String]) -> String {
        let sub = rest.first { !$0.hasPrefix("-") }
        let specific: String? = switch cmd {
        case let c where toolCommands[c] != nil: toolUsage(toolCommands[c]!)
        case let c where mediaCommands[c] != nil: mediaUsage(mediaCommands[c]!)
        case let c where imageToolCommands[c] != nil: imageToolUsage(imageToolCommands[c]!)
        case "transcribe", "download": speechWebUsage
        case "request": requestUsage
        case "watch" where sub == nil, "watch" where sub == "help": watchUsage
        case "drop" where sub == nil || !["login", "logout", "status", "list", "ls", "rm", "delete", "remove", "expire"].contains(sub!): dropUsage
        default: nil
        }
        if let specific {
            let files = CLICatalog.command(cmd)?.options.contains { $0.names.contains("--input") } ?? false
            return files ? specific.trimmingCharacters(in: .newlines) + "\n\n" + CLICatalog.commonHelp(for: cmd) : specific
        }
        let subName = sub.map { ["ls": "list", "delete": "rm", "remove": cmd == "drop" ? "rm" : "remove"][$0] ?? $0 }
        return CLICatalog.help(cmd, sub: subName) ?? usage
    }
}
