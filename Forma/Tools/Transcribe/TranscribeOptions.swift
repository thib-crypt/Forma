import Foundation

/// Options of « Transcrire », kept in `Preferences.tools.transcribe`. Defaults: the reference app's, except the model:
/// « Rapide » (Apple's transcription, nothing to download) by decision of the plan (§6.2).
struct TranscribeOptions: Codable, Equatable, Sendable {
    var model: TranscriptionModelKind = .fast
    /// `auto` or a language code.
    var language = TranscriptionLanguages.auto
    /// Also the format of the transcripts saved by « Télécharger une vidéo ».
    var format: TranscriptFormat = .txt
    /// « Noms et termes »: names and rare words, separated by commas.
    var terms = ""

    var termList: [String] { TermCorrector.terms(from: terms) }

    /// "Automatique · TXT · Rapide"
    var summary: String {
        [TranscriptionLanguages.name(language), format.label, model.label].joined(separator: " · ")
    }
}
