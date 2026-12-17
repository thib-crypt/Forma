import Foundation

// « Haute qualité »: whisper.cpp's `whisper-cli` (Homebrew: `brew install whisper-cpp`) with the large-v3-turbo model,
// downloaded once into Forma's Application Support (with its SHA-256, resumable), plus the small Silero voice
// detector. The audio is decoded by AVFoundation into a 16 kHz WAV first (by ffmpeg before that for the files AVFoundation
// does not open, see `ReadableSound`), so any audio or video file works.

enum WhisperEngine {
    /// Where Forma keeps the models: ~/Library/Application Support/Forma/Models/whisper.
    static var modelsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Forma/Models/whisper", isDirectory: true)
    }
    static var modelPath: URL { modelsFolder.appendingPathComponent(WhisperCLI.modelFile) }
    static var vadPath: URL { modelsFolder.appendingPathComponent(WhisperCLI.vadFile) }

    /// The model is installed once it is whole (its checksum was verified before it was moved into place).
    static var modelInstalled: Bool { fileSize(modelPath) == WhisperCLI.modelBytes }
    static var vadInstalled: Bool { fileSize(vadPath) == WhisperCLI.vadBytes }

    private static func fileSize(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    /// `whisper-cli` (`Tool.whisper`), looked up again when it was missing at launch (an install made while Forma
    /// runs is seen).
    static var cliPath: String? {
        if let p = Tool.whisper.path { return p }
        let fm = FileManager.default
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for dir in dirs {
            let p = (dir as NSString).appendingPathComponent("whisper-cli")
            if fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// Ready to transcribe: the tool and the model are here.
    static var isReady: Bool { cliPath != nil && modelInstalled }

    static func transcribe(_ url: URL, language: String, terms: [String],
                           onPhase: @escaping @Sendable (AppleTranscriber.Phase) -> Void = { _ in },
                           shouldStop: @escaping @Sendable () -> Bool = { false }) async throws -> TranscriptionResult {
        guard let cli = cliPath else { throw TranscriptionError.whisperMissing }
        guard modelInstalled else { throw TranscriptionError.modelMissing }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("forma-whisper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        onPhase(.init(label: "Lecture du son…", fraction: 0))
        let wav = work.appendingPathComponent("audio.wav")
        let duration = try await AudioPCMReader.writeWhisperWAV(from: url, to: wav, progress: { p in
            onPhase(.init(label: "Lecture du son…", fraction: p * 0.05))
        }, shouldStop: shouldStop)

        let base = work.appendingPathComponent("transcript").path
        let args = WhisperCLI.arguments(model: modelPath.path, audio: wav.path, outputBase: base, language: language,
                                        terms: terms, vadModel: vadInstalled ? vadPath.path : nil,
                                        threads: SystemInfo.performanceCores)
        onPhase(.init(label: "Transcription…", fraction: 0.05))
        let result = try await ProcessRunner.run(cli, args, timeout: max(3600, duration * 4)) { line in
            if let p = WhisperCLI.progress(line) { onPhase(.init(label: "Transcription…", fraction: 0.05 + p * 0.94)) }
        }
        if shouldStop() { throw CancellationError() }
        guard result.status == 0 else {
            let last = result.stderr.split(whereSeparator: \.isNewline).last { !$0.contains("progress =") }.map(String.init) ?? ""
            throw TranscriptionError.whisperFailed(last.isEmpty ? "code \(result.status)" : String(last.prefix(200)))
        }
        guard let data = FileManager.default.contents(atPath: base + ".json") else {
            throw TranscriptionError.whisperFailed("whisper-cli n'a rien écrit")
        }
        let transcript: WhisperCLI.Transcript
        do { transcript = try WhisperCLI.parse(data, language: language == TranscriptionLanguages.auto ? nil : language) } catch {
            throw TranscriptionError.whisperFailed("résultat illisible (\(error.localizedDescription))")
        }
        return TranscriptionResult(words: transcript.words, language: transcript.language ?? language, duration: duration)
    }
}

/// The « Haute qualité » model, for the windows: its state and its download (resumable, checked by SHA-256).
@MainActor
@Observable
final class TranscriptionModels {
    static let shared = TranscriptionModels()

    enum State: Equatable {
        case notInstalled
        case downloading(Double)
        case paused(Double)
        case verifying
        case installed
        case failed(String)
    }

    private(set) var state: State
    /// whisper-cli present (checked again with `refresh()`).
    private(set) var hasCLI: Bool

    @ObservationIgnored private var task: Task<Void, Never>?

    private init() {
        state = WhisperEngine.modelInstalled ? .installed : .notInstalled
        hasCLI = WhisperEngine.cliPath != nil
        if state == .notInstalled, let partial = Self.partialFraction() { state = .paused(partial) }
    }

    var isInstalled: Bool { state == .installed }
    var isReady: Bool { isInstalled && hasCLI }
    var isBusy: Bool { if case .downloading = state { true } else { state == .verifying } }

    /// Checks again for whisper-cli and the model (after a `brew install`, or a change on disk).
    func refresh() {
        hasCLI = WhisperEngine.cliPath != nil
        guard !isBusy else { return }
        state = WhisperEngine.modelInstalled ? .installed : Self.partialFraction().map(State.paused) ?? .notInstalled
    }

    nonisolated static let totalBytes = WhisperCLI.modelBytes + WhisperCLI.vadBytes

    /// Downloads (or resumes) the voice detector, then the model.
    func download() {
        guard task == nil, !isInstalled else { return }
        state = .downloading(Self.partialFraction() ?? 0)
        task = Task { [weak self] in
            do {
                let vadDone = WhisperEngine.vadInstalled
                if !vadDone {
                    try await FileDownloader.fetch(URL(string: WhisperCLI.vadURL)!, to: WhisperEngine.vadPath,
                                                   expectedBytes: WhisperCLI.vadBytes, sha256: WhisperCLI.vadSHA256)
                }
                try await FileDownloader.fetch(URL(string: WhisperCLI.modelURL)!, to: WhisperEngine.modelPath,
                                               expectedBytes: WhisperCLI.modelBytes, sha256: WhisperCLI.modelSHA256) { written, _ in
                    let f = Double(written + WhisperCLI.vadBytes) / Double(Self.totalBytes)
                    Task { @MainActor in
                        guard let self, case .downloading = self.state else { return }
                        self.state = f >= 0.999 ? .verifying : .downloading(f)
                    }
                }
                self?.state = .installed
            } catch is CancellationError {
                self?.state = Self.partialFraction().map(State.paused) ?? .notInstalled
            } catch {
                self?.state = .failed(error.localizedDescription)
            }
            self?.task = nil
        }
    }

    /// Stops the download; the part already received is kept for the next attempt.
    func pause() { task?.cancel() }

    /// Removes the model (and any partial download).
    func delete() {
        task?.cancel()
        let fm = FileManager.default
        for url in [WhisperEngine.modelPath, WhisperEngine.vadPath] {
            try? fm.removeItem(at: url)
            try? fm.removeItem(at: url.appendingPathExtension("part"))
        }
        state = .notInstalled
    }

    nonisolated private static func partialFraction() -> Double? {
        let part = WhisperEngine.modelPath.appendingPathExtension("part")
        guard let size = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value, size > 0 else { return nil }
        return Double(size + WhisperCLI.vadBytes) / Double(totalBytes)
    }
}
