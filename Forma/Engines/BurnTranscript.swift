import Foundation

/// « Transcrire et incruster » (Convertir): the speech of a video → an SRT in Forma's cache, with the model, language
/// and « Noms et termes » of « Transcrire ». The row then burns it into the picture when it is converted.
enum BurnTranscript {
    enum Outcome: Sendable, Equatable {
        /// The SRT written in the cache, and a note for the row ("Rapide · anglais · 1 min 00 s").
        case subtitles(URL, note: String)
        /// No speech (or no sound track at all): nothing written, nothing to attach.
        case noSpeech(String)
    }

    /// Before anything starts: why « Haute qualité » cannot run now (model or whisper-cli missing). Nil when it can,
    /// and always nil for « Rapide » (its language models install themselves on first use).
    static func readinessProblem(_ options: TranscribeOptions) -> TranscriptionError? {
        guard options.model == .highQuality else { return nil }
        if !WhisperEngine.modelInstalled { return .modelMissing }
        if WhisperEngine.cliPath == nil { return .whisperMissing }
        return nil
    }

    /// Transcribes `video` and writes the SRT into `folder`. Stopping (`shouldStop`, or the task cancelled) throws
    /// `CancellationError` and leaves nothing behind.
    static func make(for video: URL, options: TranscribeOptions, folder: URL = SubtitleCache.folder,
                     onPhase: @escaping @Sendable (AppleTranscriber.Phase) -> Void = { _ in },
                     shouldStop: @escaping @Sendable () -> Bool = { false }) async throws -> Outcome {
        var options = options
        options.format = .srt
        let result: TranscriptionResult
        do {
            result = try await Transcription.run(video, options, onPhase: onPhase, shouldStop: { shouldStop() || Task.isCancelled })
        } catch TranscriptionError.noAudio {
            return .noSpeech("Pas de piste son : aucun sous-titre à incruster")
        }
        if shouldStop() || Task.isCancelled { throw CancellationError() }
        guard result.hasSpeech else { return .noSpeech("Pas de parole : aucun sous-titre à incruster") }

        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = SubtitleCache.newFile(for: video, in: folder)
        do {
            try CaptionWriter.render(.srt, words: result.words).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            try? fm.removeItem(at: url)
            throw ToolError("Impossible d'écrire les sous-titres dans le cache de Forma : \(error.localizedDescription)")
        }
        return .subtitles(url, note: Transcription.note(result, options))
    }
}
