import SwiftUI
import AppKit

/// The page of « Transcrire »: the model screen when « Haute qualité » is chosen but not on this Mac yet, the table
/// of files otherwise.
struct TranscribePage: View {
    @Environment(AppModel.self) private var model
    @Environment(PreferencesStore.self) private var prefs
    let store: ToolStore
    private var models: TranscriptionModels { TranscriptionModels.shared }

    var body: some View {
        if prefs.prefs.tools.transcribe.model == .highQuality && !models.isReady {
            TranscriptionModelSetupView()
        } else {
            ToolScaffold(tool: .transcribe, isEmpty: store.isEmpty,
                         onDrop: { model.drop($0, on: .transcribe) > 0 || model.suggestion != nil }) {
                TranscribeTable(store: store)
            } bar: {
                TranscribeBar(store: store)
            }
        }
    }
}

// MARK: - Table

struct TranscribeTable: View {
    @Bindable var store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    var body: some View {
        Table(store.items, selection: $store.selection) {
            TableColumn("Nom") { item in
                HStack(spacing: 8) {
                    Image(systemName: FileDetection.classify(item.url).mediaKind == .video ? "film" : "waveform")
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                }
                .help(item.url.path)
            }
            TableColumn("Durée") { item in
                Text(item.duration.map(Transcription.duration) ?? "—")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 80, max: 110)
            TableColumn("Taille") { item in
                Text(item.size.formattedBytes).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 80, max: 110)
            TableColumn("État") { item in
                TranscribeStatusCell(item: item)
            }
            .width(min: 130, ideal: 200)
        }
        .alternatingRowBackgrounds()
        .contextMenu(forSelectionType: ToolItem.ID.self) { ids in
            let items = store.items.filter { ids.contains($0.id) }
            Button("Afficher dans le Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url))
            }
            let outputs = items.flatMap(\.outputs)
            if !outputs.isEmpty {
                Button("Afficher la transcription", systemImage: "doc.text.magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting(outputs)
                }
                Button("Ouvrir la transcription", systemImage: "doc.text") {
                    outputs.forEach { NSWorkspace.shared.open($0) }
                }
            }
            Divider()
            Button(ids.count > 1 ? "Retirer \(ids.count) fichiers" : "Retirer de la liste", systemImage: "minus.circle", role: .destructive) {
                store.remove(ids)
            }
            .disabled(store.isRunning || ids.isEmpty)
        } primaryAction: { ids in
            let outputs = store.items.filter { ids.contains($0.id) }.flatMap(\.outputs)
            outputs.forEach { NSWorkspace.shared.open($0) }
        }
        .onDeleteCommand { store.remove(store.selection) }
    }
}

/// The state of a row, with the current step while it runs ("Détection de la langue…").
struct TranscribeStatusCell: View {
    let item: ToolItem
    private var activity: TranscriptionActivity { TranscriptionActivity.shared }

    var body: some View {
        if case .processing(let p) = item.status, item.problem == nil {
            HStack(spacing: 8) {
                ProgressView(value: p).progressViewStyle(.linear).frame(width: 70)
                Text(activity.phase ?? "Transcription…").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
        } else if case .done = item.status, let out = item.outputs.first {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting(item.outputs)
            } label: {
                Label("\(out.pathExtension.uppercased()) enregistré", systemImage: "checkmark.circle.fill")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.green)
            .font(.callout)
            .help("Afficher « \(out.lastPathComponent) » dans le Finder")
        } else if case .skipped(let reason) = item.status {
            Label(reason, systemImage: "speaker.slash").font(.callout).foregroundStyle(.secondary).lineLimit(1).help(reason)
        } else {
            ToolItemStatusView(item: item)
        }
    }
}

// MARK: - Bottom bar

struct TranscribeBar: View {
    let store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    private var status: String {
        let n = store.items.count
        let total = store.items.compactMap(\.duration).reduce(0, +)
        return "\(n) fichier\(n > 1 ? "s" : "")" + (total > 0 ? " · \(Transcription.duration(total))" : "")
    }

    var body: some View {
        ToolStoreBar(store: store, status: status, verb: "Transcrire", verbSymbol: ToolID.transcribe.symbol,
                     optionsSummary: prefs.prefs.tools.transcribe.summary) {
            TranscriptionOptionsForm()
        }
    }
}

/// The options popover: model, language, names and terms, format.
struct TranscriptionOptionsForm: View {
    @Environment(PreferencesStore.self) private var prefs
    @State private var appleLanguages: Set<String> = []
    private var options: TranscribeOptions { prefs.prefs.tools.transcribe }

    var body: some View {
        @Bindable var prefs = prefs
        ToolOptionsForm(title: "Transcription") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Modèle").font(.subheadline.weight(.medium))
                Picker("Modèle", selection: $prefs.prefs.tools.transcribe.model) {
                    ForEach(TranscriptionModelKind.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                Text(modelHelp).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Langue").font(.subheadline.weight(.medium))
                Picker("Langue", selection: $prefs.prefs.tools.transcribe.language) {
                    Text("Automatique").tag(TranscriptionLanguages.auto)
                    Divider()
                    ForEach(TranscriptionLanguages.sortedByName, id: \.self) { code in
                        Text(languageLabel(code)).tag(code)
                    }
                }
                .labelsHidden()
                Text(languageHelp).font(.caption).foregroundStyle(languageWarning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Noms et termes").font(.subheadline.weight(.medium))
                TextField("Noms et termes", text: $prefs.prefs.tools.transcribe.terms, prompt: Text("Forma, Julian Treasure, PDFKit"), axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                Text(options.model == .fast
                     ? "Les noms et mots rares prononcés, séparés par des virgules : les mots entendus de travers sont corrigés après coup."
                     : "Les noms et mots rares prononcés, séparés par des virgules : ils guident le modèle pendant la transcription.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Format").font(.subheadline.weight(.medium))
                Picker("Format", selection: $prefs.prefs.tools.transcribe.format) {
                    ForEach(TranscriptFormat.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                Text("\(options.format.detail). Enregistré à côté de chaque fichier, sous le même nom.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { appleLanguages = await AppleTranscriber.supportedLanguages() }
    }

    private var modelHelp: String {
        switch options.model {
        case .fast: TranscriptionModelKind.fast.detail
        case .highQuality:
            TranscriptionModels.shared.isReady ? TranscriptionModelKind.highQuality.detail
                : "\(TranscriptionModelKind.highQuality.detail) Le modèle (574 Mo) se télécharge une fois depuis cet outil."
        }
    }

    private func languageLabel(_ code: String) -> String {
        let name = TranscriptionLanguages.name(code)
        guard options.model == .fast, !appleLanguages.isEmpty, !appleLanguages.contains(code) else { return name }
        return "\(name) (Haute qualité)"
    }

    private var languageWarning: Bool {
        options.model == .fast && options.language != TranscriptionLanguages.auto && !appleLanguages.isEmpty
            && !appleLanguages.contains(options.language)
    }

    private var languageHelp: String {
        if languageWarning { return "« Rapide » ne couvre pas cette langue : passez en « Haute qualité »." }
        if options.language == TranscriptionLanguages.auto {
            return options.model == .fast
                ? "Détectée parmi les langues de « Rapide ». Choisissez-la si la détection se trompe."
                : "Détectée par le modèle. Choisissez-la si la détection se trompe."
        }
        return "Toute la transcription se fait dans cette langue."
    }
}

// MARK: - Model screen (« Haute qualité »)

/// Shown instead of the list while « Haute qualité » is chosen but its model (or whisper-cli) is missing.
struct TranscriptionModelSetupView: View {
    @Environment(PreferencesStore.self) private var prefs
    private var models: TranscriptionModels { TranscriptionModels.shared }

    var body: some View {
        @Bindable var prefs = prefs
        VStack(spacing: 22) {
            ZStack {
                Circle().fill(.tint.opacity(0.12)).frame(width: 110, height: 110)
                Image(systemName: "captions.bubble").font(.system(size: 44, weight: .medium)).foregroundStyle(.tint)
            }
            VStack(spacing: 6) {
                Text("Télécharger le modèle de parole").font(.system(size: 24, weight: .semibold, design: .rounded))
                Text("Nécessaire une seule fois. Vos fichiers ne quittent jamais ce Mac.").foregroundStyle(.secondary)
            }
            VStack(spacing: 10) {
                choice(.fast, title: "Rapide", badge: "Intégré à macOS",
                       detail: "Plus rapide, très bien pour une parole claire. Une quinzaine de langues. Rien à télécharger.")
                choice(.highQuality, title: "Haute qualité", badge: "574 Mo",
                       detail: "Plus juste, dans 99 langues. Plus lent sur ce Mac.")
            }
            .frame(maxWidth: 460)

            if prefs.prefs.tools.transcribe.model == .highQuality {
                VStack(spacing: 12) {
                    downloadControls
                    if !models.hasCLI { cliMissing }
                }
                .frame(maxWidth: 460)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { models.refresh() }
    }

    private func choice(_ kind: TranscriptionModelKind, title: String, badge: String, detail: String) -> some View {
        let selected = prefs.prefs.tools.transcribe.model == kind
        return Button {
            prefs.prefs.tools.transcribe.model = kind
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.title3).foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title).font(.headline)
                        Text(badge).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.quaternary, in: .capsule)
                    }
                    Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .contentShape(.rect)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var downloadControls: some View {
        switch models.state {
        case .notInstalled:
            Button { models.download() } label: { Label("Télécharger", systemImage: "arrow.down.circle").padding(.horizontal, 8) }
                .buttonStyle(.glassProminent).controlSize(.large)
        case .downloading(let f), .paused(let f):
            VStack(spacing: 8) {
                ProgressView(value: f).progressViewStyle(.linear)
                HStack {
                    Text("\(Int64(f * Double(TranscriptionModels.totalBytes)).formattedBytes) sur \(TranscriptionModels.totalBytes.formattedBytes)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    if case .downloading = models.state {
                        Button("Pause") { models.pause() }
                    } else {
                        Button("Reprendre") { models.download() }.buttonStyle(.glassProminent)
                    }
                }
            }
        case .verifying:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Vérification du fichier…").foregroundStyle(.secondary) }
        case .installed:
            Label("Modèle installé", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let message):
            VStack(spacing: 8) {
                Text(message).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center)
                Button("Réessayer") { models.download() }.buttonStyle(.glassProminent)
            }
        }
    }

    private var cliMissing: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("whisper.cpp est aussi nécessaire", systemImage: "terminal").font(.headline)
            Text(InstallAdvice.hasHomebrew ? "Installez-le avec Homebrew, dans le Terminal :" : "Installez d'abord Homebrew (brew.sh), puis dans le Terminal :").font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("brew install whisper-cpp").font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                Spacer()
                Button("Copier") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("brew install whisper-cpp", forType: .string)
                }
                Button("Vérifier") { models.refresh() }
            }
            .padding(10)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.quaternary))
    }
}

// MARK: - Settings › Audio

/// « Modèles de transcription », in the Audio settings: Apple's (built in) and « Haute qualité » (download, delete).
struct TranscriptionModelsSection: View {
    @State private var installedApple: [String] = []
    @State private var confirmDelete = false
    private var models: TranscriptionModels { TranscriptionModels.shared }

    var body: some View {
        Section("Modèles de transcription") {
            LabeledContent {
                Text("Intégré").foregroundStyle(.secondary)
            } label: {
                Text("Rapide")
                Text(installedApple.isEmpty ? "Transcription d'Apple. Les langues s'installent à la première utilisation."
                     : "Transcription d'Apple. Installé : \(installedApple.joined(separator: ", ")).")
            }
            LabeledContent {
                switch models.state {
                case .installed:
                    Button("Supprimer", role: .destructive) { confirmDelete = true }
                case .downloading(let f):
                    HStack { ProgressView(value: f).frame(width: 90); Button("Pause") { models.pause() } }
                case .paused(let f):
                    HStack { Text("\(Int(f * 100)) %").monospacedDigit().foregroundStyle(.secondary); Button("Reprendre") { models.download() } }
                case .verifying:
                    ProgressView().controlSize(.small)
                case .notInstalled, .failed:
                    Button("Télécharger") { models.download() }
                }
            } label: {
                Text("Haute qualité · 574 Mo")
                Text(hqDetail)
            }
        }
        .task {
            installedApple = await AppleTranscriber.installedLanguages().map { TranscriptionLanguages.name($0).lowercased() }
            models.refresh()
        }
        .confirmationDialog("Supprimer le modèle « Haute qualité » ?", isPresented: $confirmDelete) {
            Button("Supprimer", role: .destructive) { models.delete() }
        } message: {
            Text("Transcrire en « Haute qualité » demandera de le télécharger de nouveau (574 Mo).")
        }
    }

    private var hqDetail: String {
        var s = "Whisper large-v3-turbo, 99 langues."
        if case .failed(let m) = models.state { s += " \(m)" }
        if !models.hasCLI { s += " Demande aussi whisper-cli : \(Tool.whisper.installAdvice.text)." }
        return s
    }
}
