import SwiftUI
import AppKit

// Convertir, video rows: « Options de la vidéo » (its subtitles: a file, « Transcrire et incruster », or none) and
// the line under the file name that follows a transcription.

/// The icon of a video row: opens its options. Filled when the video has subtitles of its own.
struct VideoOptionsButton: View {
    let item: FileItem
    @State private var show = false

    var body: some View {
        Button { show = true } label: {
            Image(systemName: item.subtitle != nil ? "captions.bubble.fill" : "slider.horizontal.3")
        }
        .buttonStyle(.plain)
        .foregroundStyle(item.subtitle != nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .help(item.subtitle != nil ? "Options de la vidéo : sous-titres joints" : "Options de la vidéo : sous-titres")
        .popover(isPresented: $show, arrowEdge: .bottom) { VideoOptionsPopover(item: item) }
    }
}

struct VideoOptionsPopover: View {
    @Environment(PreferencesStore.self) private var store
    let item: FileItem
    private var actions: RowSubtitleActions { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Options de la vidéo").font(.headline)
                Text(item.name).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Divider()
            Text("Sous-titres").font(.subheadline.weight(.semibold))
            current
            if case .message(let message, let isError)? = item.subtitleJob {
                Label(message, systemImage: isError ? "exclamationmark.triangle.fill" : "waveform.slash")
                    .font(.caption)
                    .foregroundStyle(isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            buttons
            VStack(alignment: .leading, spacing: 4) {
                Text("Transcription : \(transcriptionSummary). À régler dans les options de Transcrire.")
                Text("Style : \(styleSummary).")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            Button("Style des sous-titres et réglages vidéo…") { WindowRouter.shared.showSettings(tab: .video) }
                .buttonStyle(.link)
                .font(.caption)
        }
        .padding(14)
        .frame(width: 360)
    }

    /// What the conversion would do with subtitles now.
    @ViewBuilder private var current: some View {
        if let job = item.subtitleJob, job.isActive {
            TranscriptionProgressLine(item: item, job: job)
        } else if let sub = item.subtitle {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(sub.isTranscript ? "Transcription de Forma" : sub.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        if let note = sub.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    }
                } icon: {
                    Image(systemName: "captions.bubble.fill").foregroundStyle(.tint)
                }
                Toggle("Incruster dans l'image", isOn: Binding(
                    get: { item.subtitle?.burn ?? false },
                    set: { actions.setBurn($0, for: item) }))
                    .disabled(!item.status.isEditable)
                    .help("Sinon, une piste de sous-titres que le lecteur peut afficher ou masquer (MP4, MOV, MKV, WebM)")
            }
        } else if let sidecar = actions.sidecarOrAttached(item) {
            Label("« \(sidecar.lastPathComponent) », trouvé à côté de la vidéo, sera \(store.prefs.processing.video.burnSubtitles ? "incrusté" : "joint en piste") (Réglages › Vidéo).",
                  systemImage: "doc.text")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Aucun").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var buttons: some View {
        let refusal = actions.refusal(item)
        return HStack(spacing: 8) {
            Button {
                actions.transcribeAndBurn([item])
            } label: {
                Label("Transcrire et incruster", systemImage: ToolID.transcribe.symbol)
            }
            .disabled(refusal != nil)
            .help(refusal?.reason ?? "Transcrit la parole de la vidéo, puis incruste le texte dans l'image à la conversion")
            Button("Choisir un fichier…") { actions.chooseFile(for: item) }
                .disabled(!item.status.isEditable || item.subtitleJob?.isActive == true)
                .help("Sous-titres .srt, .vtt, .ass ou .ssa pour cette vidéo")
            if item.subtitle != nil || item.subtitleJob != nil {
                Button("Retirer") { actions.clear([item]) }
                    .disabled(!item.status.isEditable)
                    .help("Ne plus joindre de sous-titres propres à cette vidéo")
            }
        }
        .controlSize(.small)
    }

    private var transcriptionSummary: String {
        let o = store.prefs.tools.transcribe
        return "\(o.model.label), \(TranscriptionLanguages.name(o.language).lowercased())" + (o.termList.isEmpty ? "" : ", noms et termes")
    }

    private var styleSummary: String {
        let s = store.prefs.processing.video.subtitleStyle
        return "taille \(s.fontSize), \(s.colorHex.uppercased()), \(s.position.label.lowercased())"
    }
}

/// « Transcription… 42 % » with a bar and a stop button, while « Transcrire et incruster » works on a row.
struct TranscriptionProgressLine: View {
    let item: FileItem
    let job: SubtitleJob

    var body: some View {
        HStack(spacing: 6) {
            switch job {
            case .running(let fraction, let phase):
                ProgressView(value: min(1, max(0, fraction))).frame(width: 70).controlSize(.mini)
                Text("\(phase) \(Int(fraction * 100)) %").monospacedDigit()
            default:
                Image(systemName: "clock")
                Text("Transcription en attente…")
            }
            Button { RowSubtitleActions.shared.stop(item) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Arrêter la transcription : rien ne sera joint")
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// Under the file name, in Convertir: the transcription under way, the message it left, or the subtitles attached.
struct RowSubtitleLine: View {
    let item: FileItem

    var body: some View {
        if let job = item.subtitleJob {
            switch job {
            case .queued, .running:
                TranscriptionProgressLine(item: item, job: job)
            case .message(let message, let isError):
                Label(message, systemImage: isError ? "exclamationmark.triangle.fill" : "waveform.slash")
                    .font(.system(size: 10.5))
                    .foregroundStyle(isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .help(message)
            }
        } else if let sub = item.subtitle {
            Label(summary(sub), systemImage: "captions.bubble")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(sub.isTranscript ? "SRT gardé dans le cache de Forma, supprimé avec la ligne" : sub.url.path)
        }
    }

    private func summary(_ sub: SubtitleAttachment) -> String {
        let how = sub.burn ? "Sous-titres incrustés" : "Piste de sous-titres"
        if sub.isTranscript { return "\(how) · transcription" + (sub.note.map { " (\($0))" } ?? "") }
        return "\(how) · \(sub.url.lastPathComponent)"
    }
}

extension ItemStatus {
    /// Still to be converted: its options can change (as for its format menu).
    var isEditable: Bool { self == .pending || self == .cancelled }
}
