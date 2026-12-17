import Foundation

/// An input that gave no result: skipped (not an error, the run goes on) or failed.
struct ToolIssue: Sendable {
    let input: URL
    let message: String
    let skipped: Bool
}

/// What a runner gets besides its inputs and options: progress, stop, where and under which name to write, the
/// history entry, and the Trash.
///
/// A tool never touches its inputs and never overwrites a file: results get a free name next to the first input
/// (`name 2.pdf` when `name.pdf` exists). Files are written to a temporary file first and moved into place once whole,
/// so a stopped run leaves nothing half-written. Only an explicit `--overwrite` from the CLI replaces a file, and the
/// replaced file goes to the Trash (and comes back on undo).
final class ToolContext: @unchecked Sendable {
    let tool: ToolID
    let origin: HistoryOrigin
    let batch: UUID

    /// Where results go instead of next to the input: a folder, or (for a tool that writes one file) a file path.
    let outputOverride: URL?
    /// Replace an existing file instead of picking a free name (CLI `--overwrite`).
    let overwrite: Bool
    /// Put before and after the base name of every result (watched folders' prefix and suffix).
    let namePrefix: String
    let nameSuffix: String
    /// Move the inputs of each recorded run to the Trash (watched folders' « supprimer les originaux »). They are
    /// listed in the history entry, so undo puts them back.
    let trashInputs: Bool

    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var observerHandler: (@Sendable (Event) -> Void)?
    private var renameHandler: (@Sendable (URL, String) -> String)?

    /// What happened to an input, for a caller that reports file by file (the CLI's NDJSON events).
    enum Event: Sendable {
        case recorded(inputs: [URL], outputs: [URL])
        case skipped(URL, String)
        case failed(URL, String, Error?)
    }

    /// Told of every recorded run, skipped input and failed input.
    var observer: (@Sendable (Event) -> Void)? {
        get { lock.withLock { observerHandler } }
        set { lock.withLock { observerHandler = newValue } }
    }

    /// Names results instead of the tool (CLI `--pattern`): gets the input and the tool's base name, gives the base
    /// name to use. The prefix, the suffix and the free-name rule still apply.
    var renamer: (@Sendable (URL, String) -> String)? {
        get { lock.withLock { renameHandler } }
        set { lock.withLock { renameHandler = newValue } }
    }
    private var stopped = false
    private var reserved = Set<String>()
    private var temporaries: [URL] = []
    private var lastProgress = -1.0
    private var lastEmit = Date.distantPast

    init(tool: ToolID, origin: HistoryOrigin, batch: UUID = UUID(), outputOverride: URL? = nil, overwrite: Bool = false,
         namePrefix: String = "", nameSuffix: String = "", trashInputs: Bool = false,
         progress: @escaping @Sendable (Double) -> Void = { _ in }) {
        self.tool = tool
        self.origin = origin
        self.batch = batch
        self.outputOverride = outputOverride
        self.overwrite = overwrite
        // No folders and no hidden files through a prefix or a suffix.
        self.namePrefix = String(namePrefix.replacingOccurrences(of: "/", with: "-").drop { $0 == "." })
        self.nameSuffix = nameSuffix.replacingOccurrences(of: "/", with: "-")
        self.trashInputs = trashInputs
        self.onProgress = progress
    }

    // MARK: Progress and stop

    /// Reports progress (0…1), at most ~15 times a second.
    func progress(_ value: Double) {
        let v = min(1, max(0, value))
        let emit: Bool = lock.withLock {
            let now = Date()
            guard v >= 1 || abs(v - lastProgress) > 0.1 || now.timeIntervalSince(lastEmit) > 0.066 else { return false }
            lastProgress = v
            lastEmit = now
            return true
        }
        if emit { onProgress(v) }
    }

    /// Asks the runner to stop (the window's Arrêter). Files already written stay.
    func stop() { lock.withLock { stopped = true } }

    /// True once stopped or once the calling task is cancelled. Safe to poll from any thread.
    var isCancelled: Bool { lock.withLock { stopped } || Task.isCancelled }

    func checkCancelled() throws {
        if isCancelled { throw CancellationError() }
    }

    /// Runs `body` so that cancelling the calling task also raises `isCancelled` (for work that runs on other threads).
    func cancellable<T>(_ body: () async throws -> T) async rethrows -> T {
        try await withTaskCancellationHandler(operation: body, onCancel: { self.stop() })
    }

    // MARK: Names

    /// The final place of a result called `base.ext`, next to `input` (or in the override folder). The name is free
    /// on disk and not handed out earlier in this run, unless `overwrite`.
    func destination(base: String, ext: String, near input: URL) throws -> URL {
        let fm = FileManager.default
        let base = namePrefix + (renamer?(input, base) ?? base) + nameSuffix
        var folder = input.deletingLastPathComponent()
        if let o = outputOverride {
            if o.hasDirectoryPath || o.isDirectory || o.pathExtension.isEmpty {
                folder = o
            } else {
                // An explicit file: only for the first result of the run.
                let taken = lock.withLock { !reserved.insert(o.lastPathComponent.lowercased()).inserted }
                if !taken, overwrite || !fm.fileExists(atPath: o.path) {
                    try fm.createDirectory(at: o.deletingLastPathComponent(), withIntermediateDirectories: true)
                    return o
                }
                if !taken { throw ToolError("« \(o.lastPathComponent) » existe déjà. Ajoutez --overwrite pour le remplacer.") }
                folder = o.deletingLastPathComponent()
            }
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return lock.withLock {
            let name: String
            let plain = ext.isEmpty ? base : "\(base).\(ext)"
            if overwrite, !reserved.contains(plain.lowercased()) {
                name = plain
            } else {
                name = ToolNaming.unique(base, ext: ext, reserved: reserved) { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
            }
            reserved.insert(name.lowercased())
            return folder.appendingPathComponent(name)
        }
    }

    /// A temporary file on the volume of `destination` (the final move is then instant).
    func temporary(for destination: URL) -> URL {
        let t = OutputResolver.tempURL(ext: destination.pathExtension, near: destination)
        lock.withLock { temporaries.append(t) }
        return t
    }

    // MARK: Writing

    /// Files moved to the Trash by this run (replaced by `--overwrite`), for undo.
    private(set) var trashed: [TrashedFile] = []

    /// Moves a finished temporary file to its destination. With `overwrite`, a file already there goes to the Trash;
    /// without it, a file that appeared there during the run (another job, the user) is kept and the result takes the
    /// next free name. Use the returned URL.
    @discardableResult
    func commit(_ temp: URL, to destination: URL) throws -> URL {
        let fm = FileManager.default
        var destination = destination
        if fm.fileExists(atPath: destination.path) {
            if overwrite {
                var inTrash: NSURL?
                try fm.trashItem(at: destination, resultingItemURL: &inTrash)
                let original = destination.path
                if let t = inTrash as URL? { lock.withLock { trashed.append(TrashedFile(original: original, trash: t.path)) } }
            } else {
                let folder = destination.deletingLastPathComponent()
                let ext = destination.pathExtension, base = destination.deletingPathExtension().lastPathComponent
                let name = lock.withLock { () -> String in
                    let n = ToolNaming.unique(base, ext: ext, reserved: reserved) { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
                    reserved.insert(n.lowercased())
                    return n
                }
                destination = folder.appendingPathComponent(name)
            }
        }
        try fm.moveItem(at: temp, to: destination)
        lock.withLock { temporaries.removeAll { $0 == temp } }
        return destination
    }

    /// Deletes what is left of temporary files (a failed or stopped run).
    func cleanUp() {
        let left = lock.withLock { let l = temporaries; temporaries.removeAll(); return l }
        for t in left { try? FileManager.default.removeItem(at: t) }
    }

    // MARK: Inputs that gave nothing

    /// Inputs a runner left without a result and went on: skipped (an image without a subject…) or failed (one bad
    /// file in a batch). The window shows them on their row, the CLI prints them.
    private(set) var issues: [ToolIssue] = []

    func skip(_ input: URL, _ reason: String) {
        lock.withLock { issues.append(ToolIssue(input: input, message: reason, skipped: true)) }
        observer?(.skipped(input, reason))
    }

    func fail(_ input: URL, _ message: String, error: Error? = nil) {
        lock.withLock { issues.append(ToolIssue(input: input, message: message, skipped: false)) }
        observer?(.failed(input, message, error))
    }

    func issue(for input: URL) -> ToolIssue? { lock.withLock { issues.last { $0.input == input } } }

    // MARK: History

    /// History entries recorded by this context, in order.
    private(set) var entries: [UUID] = []

    /// Records the run in the history (undo then moves `outputs` to the Trash). Returns the entry id, or nil when the
    /// history is off.
    @discardableResult
    func record(inputs: [URL], outputs: [URL], formatName: String = "PDF", note: String? = nil, started: Date) -> UUID? {
        guard let first = inputs.first, !outputs.isEmpty else { return nil }
        let inputSize = inputs.reduce(Int64(0)) { $0 + $1.fileSize }
        if trashInputs {
            for input in inputs where !outputs.contains(input) && FileManager.default.fileExists(atPath: input.path) {
                var inTrash: NSURL?
                if (try? FileManager.default.trashItem(at: input, resultingItemURL: &inTrash)) != nil, let t = inTrash as URL? {
                    lock.withLock { trashed.append(TrashedFile(original: input.path, trash: t.path)) }
                }
            }
        }
        let entry = HistoryEntry(
            id: UUID(), date: Date(), tool: tool, origin: origin, batch: batch, input: first,
            inputs: inputs.count > 1 ? inputs : [],
            inputSize: inputSize,
            outputs: outputs.map { HistoryOutput(path: $0.path, size: $0.totalSize) },
            formatName: formatName, trashed: takeTrashed(inputs: inputs, outputs: outputs), note: note,
            duration: Date().timeIntervalSince(started))
        HistoryStore.shared.record(entry)
        let id = HistoryStore.shared.enabled ? entry.id : nil
        lock.withLock {
            if let id { entries.append(id) }
        }
        observer?(.recorded(inputs: inputs, outputs: outputs))
        return id
    }

    /// The files moved to the Trash for this run only: those its results replaced (same path as one of its outputs)
    /// and its own inputs. Taken out in one step, so runs recorded at the same time (images traced side by side with
    /// `--overwrite`) never get each other's files.
    private func takeTrashed(inputs: [URL], outputs: [URL]) -> [TrashedFile] {
        let mine = Set((inputs + outputs).map(\.path))
        return lock.withLock {
            let taken = trashed.filter { mine.contains($0.original) }
            trashed.removeAll { mine.contains($0.original) }
            return taken
        }
    }
}
