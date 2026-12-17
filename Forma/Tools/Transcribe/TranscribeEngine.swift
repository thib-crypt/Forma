import Foundation
import Observation

/// One transcription, whichever the model: the backend, then « Noms et termes ». Used by « Transcrire », by
/// « Télécharger une vidéo » (videos without subtitles on their site) and by « Transcrire puis incruster ».
enum Transcription {
    static func run(_ input: URL, _ options: TranscribeOptions,
                    onPhase: @escaping @Sendable (AppleTranscriber.Phase) -> Void = { _ in },
                    shouldStop: @escaping @Sendable () -> Bool = { false }) async throws -> TranscriptionResult {
        let terms = options.termList
        // MKV, WebM…: AVFoundation does not open them, so ffmpeg decodes their sound first (removed at the end).
        let sound = try await ReadableSound.prepare(input, progress: { p in
            onPhase(.init(label: "Lecture du son…", fraction: p * 0.05))
        }, shouldStop: shouldStop)
        defer { sound.discard() }
        do {
            switch options.model {
            case .fast:
                var r = try await AppleTranscriber.transcribe(sound.url, language: options.language, onPhase: onPhase, shouldStop: shouldStop)
                if !terms.isEmpty {
                    let fixed = AppleTranscriber.correctTerms(r.words, terms: terms, language: r.language)
                    r.words = fixed.words
                    r.corrections = fixed.replacements
                }
                return r
            case .highQuality:
                return try await WhisperEngine.transcribe(sound.url, language: options.language, terms: terms,
                                                          onPhase: onPhase, shouldStop: shouldStop)
            }
        } catch let error as TranscriptionError {
            throw error.about(input.lastPathComponent, insteadOf: sound.url.lastPathComponent)
        }
    }

    /// "Rapide · français · 12 min 30 s · 3 noms corrigés"
    static func note(_ result: TranscriptionResult, _ options: TranscribeOptions) -> String {
        var parts = [options.model.label, TranscriptionLanguages.name(result.language).lowercased(), duration(result.duration)]
        if result.corrections > 0 { parts.append("\(result.corrections) terme\(result.corrections > 1 ? "s" : "") corrigé\(result.corrections > 1 ? "s" : "")") }
        return parts.joined(separator: " · ")
    }

    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d h %02d min", t / 3600, t / 60 % 60)
            : t >= 60 ? String(format: "%d min %02d s", t / 60, t % 60) : "\(t) s"
    }
}

/// What the window shows on the row being transcribed ("Installation du modèle de langue…", "Détection de la
/// langue…"). One transcription runs at a time in the window.
@MainActor
@Observable
final class TranscriptionActivity {
    static let shared = TranscriptionActivity()
    var phase: String?
    nonisolated static func report(_ label: String?) {
        Task { @MainActor in shared.phase = label }
    }
}

/// « Transcrire »: each audio or video file → `<name>.txt|srt|vtt` next to it. A file without speech writes nothing
/// (the row says so; it is not a failure).
struct TranscribeRunner: ToolRunner {
    static let tool = ToolID.transcribe
    static var defaults: TranscribeOptions { TranscribeOptions() }

    func run(_ inputs: [URL], _ options: TranscribeOptions, _ ctx: ToolContext) async throws -> [URL] {
        guard !inputs.isEmpty else { throw ToolError("Ajoutez un fichier audio ou vidéo à transcrire.") }
        var written: [URL] = []
        for (n, input) in inputs.enumerated() {
            try ctx.checkCancelled()
            let started = Date()
            let share = 1 / Double(inputs.count)
            let result = try await Transcription.run(input, options, onPhase: { phase in
                TranscriptionActivity.report(phase.label)
                ctx.progress((Double(n) + phase.fraction) * share)
            }, shouldStop: { ctx.isCancelled })
            TranscriptionActivity.report(nil)
            try ctx.checkCancelled()
            guard result.hasSpeech else {
                if inputs.count == 1 { throw ToolSkipped("Pas de parole, rien n'a été écrit") }
                continue
            }
            let out = try write(result, of: input, format: options.format, ctx: ctx)
            ctx.record(inputs: [input], outputs: [out], formatName: options.format.label,
                       note: Transcription.note(result, options), started: started)
            written.append(out)
        }
        ctx.progress(1)
        return written
    }

    /// Writes `<name>.<format>` next to `input` (a free name: never over an existing file).
    func write(_ result: TranscriptionResult, of input: URL, format: TranscriptFormat, ctx: ToolContext) throws -> URL {
        let destination = try ctx.destination(base: ToolNaming.base(input), ext: format.ext, near: input)
        let temp = ctx.temporary(for: destination)
        defer { ctx.cleanUp() }
        do {
            try CaptionWriter.render(format, words: result.words).write(to: temp, atomically: false, encoding: .utf8)
        } catch {
            throw ToolError("Impossible d'enregistrer la transcription : vérifiez que le dossier est modifiable.")
        }
        return try ctx.commit(temp, to: destination)
    }
}
