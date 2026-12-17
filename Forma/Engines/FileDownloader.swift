import Foundation

/// Why a file could not be fetched (models, yt-dlp), in French.
enum FetchError: LocalizedError, Equatable {
    case offline
    case server(Int)
    case diskFull
    case cannotSave(String)
    case wrongBytes

    var errorDescription: String? {
        switch self {
        case .offline: "Pas de connexion à Internet. Le téléchargement reprendra où il s'est arrêté."
        case .server(let status): "Le serveur a refusé le téléchargement (erreur \(status)). Réessayez plus tard."
        case .diskFull: "Plus assez d'espace disque pour ce téléchargement."
        case .cannotSave(let detail): "Impossible d'enregistrer le fichier : \(detail)"
        case .wrongBytes: "Le fichier reçu ne correspond pas à l'original (somme SHA-256 différente). Il a été supprimé : réessayez."
        }
    }
}

/// Downloads one file to disk, resuming a previous partial download (`<file>.part`), then checks its size and
/// SHA-256 before putting it in place. A stop keeps the partial file for the next attempt. Works with `file://` URLs
/// too (local sources for tests).
final class FileDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    typealias Progress = @Sendable (_ written: Int64, _ total: Int64?) -> Void

    private let destination: URL
    private let part: URL
    private let expectedBytes: Int64?
    private let progress: Progress
    private let lock = NSLock()
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var total: Int64?
    private var failure: Error?
    private var continuation: CheckedContinuation<Void, Error>?
    /// At most ten progress calls a second (callers hop to the main thread for each), and always the last one.
    private var gate = ProgressGate()
    private var unsent = false

    private init(destination: URL, expectedBytes: Int64?, progress: @escaping Progress) {
        self.destination = destination
        self.part = destination.appendingPathExtension("part")
        self.expectedBytes = expectedBytes
        self.progress = progress
    }

    /// Fetches `url` into `destination`. `sha256` (lower-case hex) and `expectedBytes` are checked when given; a
    /// mismatch deletes the download.
    static func fetch(_ url: URL, to destination: URL, expectedBytes: Int64? = nil, sha256: String? = nil,
                      progress: @escaping Progress = { _, _ in }) async throws {
        let fm = FileManager.default
        do { try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true) } catch {
            throw FetchError.cannotSave(error.localizedDescription)
        }
        let loader = FileDownloader(destination: destination, expectedBytes: expectedBytes, progress: progress)
        do { try await loader.run(url) } catch {
            // Nothing received: no partial file left behind.
            if (try? fm.attributesOfItem(atPath: loader.part.path)[.size] as? NSNumber)?.int64Value == 0 { try? fm.removeItem(at: loader.part) }
            throw error
        }
        // Size, then checksum (a few seconds for the 574 MB model).
        let size = (try? fm.attributesOfItem(atPath: loader.part.path)[.size] as? NSNumber)?.int64Value ?? 0
        if let expectedBytes, size != expectedBytes {
            try? fm.removeItem(at: loader.part)
            throw FetchError.wrongBytes
        }
        if let sha256 {
            let actual = try await Task.detached(priority: .utility) { try Checksums.sha256(of: loader.part) }.value
            guard actual == sha256.lowercased() else {
                try? fm.removeItem(at: loader.part)
                throw FetchError.wrongBytes
            }
        }
        do {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: loader.part, to: destination)
        } catch {
            throw FetchError.cannotSave(error.localizedDescription)
        }
    }

    private func run(_ url: URL) async throws {
        let fm = FileManager.default
        var offset: Int64 = 0
        if let size = (try? fm.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value {
            offset = size
            if let expectedBytes, size == expectedBytes { return }   // already whole (stopped during the check)
            if let expectedBytes, size > expectedBytes { try? fm.removeItem(at: part); offset = 0 }
        }
        if !fm.fileExists(atPath: part.path) { fm.createFile(atPath: part.path, contents: nil) }
        var request = URLRequest(url: url)
        if offset > 0, !url.isFileURL { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        written = url.isFileURL ? 0 : offset
        if url.isFileURL { try? Data().write(to: part) }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 24 * 3600
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.withLock { continuation = c }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        do {
            let h = try FileHandle(forWritingTo: part)
            switch status {
            case 206:
                try h.seekToEnd()
            case 200..<300:
                // The server sent the whole file: start over.
                try h.truncate(atOffset: 0)
                lock.withLock { written = 0 }
            case 416:
                // Nothing left to send: the partial file is already whole.
                try h.close()
                completionHandler(.cancel)
                return
            default:
                try h.close()
                lock.withLock { failure = FetchError.server(status) }
                completionHandler(.cancel)
                return
            }
            let expected = response.expectedContentLength
            lock.withLock {
                handle = h
                total = expected > 0 ? written + expected : expectedBytes
            }
            completionHandler(.allow)
        } catch {
            lock.withLock { failure = FetchError.cannotSave(error.localizedDescription) }
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let update: (Int64, Int64?)? = lock.withLock {
            guard let handle, failure == nil else { return nil }
            do {
                try handle.write(contentsOf: data)
                written += Int64(data.count)
            } catch {
                let full = (error as NSError).code == NSFileWriteOutOfSpaceError || (error as NSError).code == Int(ENOSPC)
                failure = full ? FetchError.diskFull : FetchError.cannotSave(error.localizedDescription)
                dataTask.cancel()
                return nil
            }
            let send = gate.allows(final: total.map { written >= $0 } ?? false)
            unsent = !send
            return send ? (written, total) : nil
        }
        if let (w, t) = update { progress(w, t) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (c, result): (CheckedContinuation<Void, Error>?, Error?) = lock.withLock {
            try? handle?.close()
            handle = nil
            let c = continuation
            continuation = nil
            if let failure { return (c, failure) }
            guard let error else { return (c, nil) }
            let code = (error as? URLError)?.code
            if code == .cancelled {
                // Our own cancel after a 416 is a success; a user stop is a cancellation.
                return (c, (task.response as? HTTPURLResponse)?.statusCode == 416 ? nil : CancellationError())
            }
            if [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
                .dnsLookupFailed].contains(code) { return (c, FetchError.offline) }
            return (c, FetchError.cannotSave(error.localizedDescription))
        }
        // The last bytes, if the gate held their update back (size unknown, or a chunk just after the previous one).
        let last: (Int64, Int64?)? = lock.withLock {
            guard result == nil, unsent else { return nil }
            unsent = false
            return (written, total)
        }
        if let (w, t) = last { progress(w, t) }
        if let result { c?.resume(throwing: result) } else { c?.resume() }
    }
}
