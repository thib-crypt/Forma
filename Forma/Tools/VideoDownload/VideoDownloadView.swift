import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The page of « Télécharger une vidéo »: links (empty state or table), and a bottom bar that is always there.
struct VideoDownloadPage: View {
    private var store: DownloadStore { DownloadStore.shared }
    @State private var targeted = false

    var body: some View {
        @Bindable var store = store
        ZStack {
            if store.items.isEmpty {
                VideoDownloadEmptyState(targeted: targeted)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                VideoDownloadTable()
                    .transition(.opacity)
                if targeted { DropOverlay() }
            }
        }
        .animation(.smooth(duration: 0.25), value: store.items.isEmpty)
        .safeAreaInset(edge: .top, spacing: 0) { YtDlpBanner() }
        .safeAreaInset(edge: .bottom, spacing: 0) { VideoDownloadBar() }
        .dropDestination(for: URL.self) { urls, _ in
            store.add(text: urls.filter { !$0.isFileURL }.map(\.absoluteString).joined(separator: "\n")) > 0
        } isTargeted: { targeted = $0 }
        .onPasteCommand(of: [.url, .plainText]) { _ in
            store.add(text: NSPasteboard.general.string(forType: .string) ?? "")
        }
        .sheet(isPresented: $store.showAddLinks) { AddLinksSheet() }
        .onAppear { store.checkTool() }
    }
}

// MARK: - Empty state

struct VideoDownloadEmptyState: View {
    var targeted: Bool
    private let sites: [(String, String)] = [("youtube", "YouTube"), ("vimeo", "Vimeo"), ("x", "X"), ("instagram", "Instagram"),
                                             ("tiktok", "TikTok"), ("dailymotion", "Dailymotion"), ("soundcloud", "SoundCloud")]

    var body: some View {
        VStack(spacing: 22) {
            ZStack {
                Circle().fill(.tint.opacity(targeted ? 0.22 : 0.12)).frame(width: 128, height: 128)
                Image(systemName: ToolID.videoDownload.symbol)
                    .font(.system(size: 50, weight: .medium))
                    .foregroundStyle(.tint)
                    .symbolEffect(.bounce, value: targeted)
            }
            VStack(spacing: 6) {
                Text(targeted ? "Relâchez pour ajouter" : "Téléchargez des vidéos depuis le web")
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                Text("Collez des liens : la vidéo arrive en MP4, lisible partout, avec sa transcription si vous le souhaitez.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            VStack(spacing: 8) {
                Button { DownloadStore.shared.showAddLinks = true } label: {
                    Label("Ajouter des liens…", systemImage: "link.badge.plus")
                        .padding(.horizontal, 10).padding(.vertical, 4)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                Text("ou ⌘V pour coller").font(.caption).foregroundStyle(.tertiary)
            }
            HStack(spacing: 14) {
                ForEach(sites, id: \.0) { site in
                    Image(systemName: DownloadLinks.symbol(site: site.0))
                        .font(.system(size: 17))
                        .frame(width: 38, height: 38)
                        .glassEffect(.regular, in: .circle)
                        .help(site.1)
                        .accessibilityLabel(site.1)
                }
                Text("et des centaines d'autres").font(.callout)
            }
            .foregroundStyle(.secondary)
            Label("Pour un usage personnel. Respectez les droits des auteurs et les conditions des sites. Les vidéos protégées (DRM) ne sont jamais téléchargées.",
                  systemImage: "hand.raised")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 7]))
                .foregroundStyle(targeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                .padding(24)
        }
    }
}

// MARK: - yt-dlp banner

/// Shown above the list when yt-dlp is missing, being installed, or failed to install; and once after an install or
/// an update (or why the update failed).
struct YtDlpBanner: View {
    private var store: DownloadStore { DownloadStore.shared }

    var body: some View {
        Group {
            switch store.tool {
            case .missing:
                banner(symbol: "shippingbox", text: "Forma a besoin de yt-dlp pour lire les liens. Installation en un clic, vérifiée (SHA-256).") {
                    Button("Installer yt-dlp") { store.installTool() }.buttonStyle(.glassProminent)
                }
            case .installing(let p):
                banner(symbol: "arrow.down.circle", text: store.isUpdatingTool ? "Mise à jour de yt-dlp…" : "Installation de yt-dlp…") {
                    ProgressView(value: p).frame(width: 120)
                }
            case .failed(let message):
                banner(symbol: "exclamationmark.triangle", text: message, tint: .orange) {
                    Button("Réessayer") { store.installTool() }
                }
            case .ready where store.toolMessage != nil:
                messageBanner
            case .ready(let binary) where store.suggestsToolUpdate:
                banner(symbol: "exclamationmark.triangle",
                       text: "yt-dlp \(binary.version?.description ?? "") (\(binary.source.label)) est trop ancien pour lire ce lien. Forma peut installer sa propre copie à jour, vérifiée (SHA-256), puis réessayer.",
                       tint: .orange) {
                    Button(store.managed == nil ? "Installer la copie de Forma" : "Mettre à jour") { store.installTool() }
                        .buttonStyle(.glassProminent)
                        .fixedSize()
                        .disabled(!store.canUpdateTool)
                }
            case .ready where store.jsRuntime == nil && !store.items.isEmpty:
                banner(symbol: "exclamationmark.triangle",
                       text: "Aucun moteur JavaScript (deno, node ou bun) : certaines vidéos YouTube peuvent manquer de qualités. « brew install deno » règle cela.",
                       tint: .orange) { EmptyView() }
            default:
                messageBanner
            }
        }
        .animation(.smooth(duration: 0.2), value: store.tool)
    }

    @ViewBuilder private var messageBanner: some View {
        if let message = store.toolMessage {
            banner(symbol: store.toolMessageIsError ? "exclamationmark.triangle" : "checkmark.circle", text: message,
                   tint: store.toolMessageIsError ? .orange : .green) {
                Button("OK") { store.toolMessage = nil }
            }
        }
    }

    private func banner<Trailing: View>(symbol: String, text: String, tint: Color = .accentColor,
                                        @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 14).padding(.top, 10)
    }
}

// MARK: - yt-dlp in use

/// The yt-dlp in use, discreetly at the end of the bar's first line: version, origin, and a menu to install or update
/// Forma's copy. The newest yt-dlp of the Mac is used (Forma's copy wins a tie), so an update of Forma's copy takes
/// over from an older Homebrew or PATH one.
struct YtDlpMenu: View {
    private var store: DownloadStore { DownloadStore.shared }

    var body: some View {
        if case .ready(let binary) = store.tool {
            let version = binary.version?.description ?? "?"
            let outdated = binary.version?.isOutdated() ?? false
            Menu {
                Section("yt-dlp \(version) · \(binary.source.label)") {
                    Text(binary.path)
                    if let managed = store.managed, managed != binary {
                        Text("Copie de Forma : \(managed.version?.description ?? "version inconnue"), moins récente")
                    }
                    if outdated {
                        Text("Plus de deux mois : si des vidéos échouent, mettez à jour.")
                    }
                }
                Divider()
                Button(store.managed == nil ? "Installer la copie de Forma" : "Mettre à jour la copie de Forma",
                       systemImage: "arrow.down.circle") { store.installTool() }
                    .disabled(!store.canUpdateTool)
                Button("Rechercher yt-dlp à nouveau", systemImage: "arrow.clockwise") { store.checkTool(force: true) }
                    .disabled(store.isRunning)
            } label: {
                Label("yt-dlp \(version)", systemImage: outdated ? "exclamationmark.circle" : "shippingbox")
                    .labelStyle(.titleAndIcon)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
            .font(.caption)
            .foregroundStyle(outdated ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .help(outdated
                  ? "yt-dlp \(version) (\(binary.source.label)) a plus de deux mois. Mettre à jour la copie de Forma la fait passer en premier."
                  : "yt-dlp \(version) (\(binary.source.label)). Forma prend le yt-dlp le plus récent de ce Mac ; à version égale, sa propre copie.")
        }
    }
}

// MARK: - Add links

struct AddLinksSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    private var found: Int { DownloadLinks.extract(text).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ajouter des liens").font(.title3.weight(.semibold))
            Text("Un lien par ligne. Les playlists ne sont pas prises en charge : ajoutez les vidéos une par une.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .focused($focused)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.background.secondary, in: .rect(cornerRadius: 8))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("https://…").foregroundStyle(.tertiary).padding(.horizontal, 13).padding(.vertical, 8).allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 160)
            HStack {
                Button("Coller", systemImage: "doc.on.clipboard") {
                    let pasted = NSPasteboard.general.string(forType: .string) ?? ""
                    text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + pasted
                }
                Text(found == 0 ? "Aucun lien" : found == 1 ? "1 lien" : "\(found) liens")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Annuler", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Ajouter") {
                    DownloadStore.shared.add(text: text)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(found == 0)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            focused = true
            // A link already in the clipboard is offered right away.
            if let s = NSPasteboard.general.string(forType: .string), !DownloadLinks.extract(s).isEmpty { text = s }
        }
    }
}

// MARK: - Table

struct VideoDownloadTable: View {
    private var store: DownloadStore { DownloadStore.shared }

    var body: some View {
        @Bindable var store = store
        Table(store.items, selection: $store.selection) {
            TableColumn("Titre") { item in
                HStack(spacing: 8) {
                    Image(systemName: DownloadLinks.symbol(site: item.site))
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).lineLimit(1).truncationMode(.tail)
                        if let warning = item.warning {
                            Text(warning).font(.caption).foregroundStyle(.orange).lineLimit(1)
                        } else if item.probe != nil {
                            Text(item.link).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
                .help(item.link)
            }
            .width(min: 150, ideal: 190)   // the ideals add up to the narrowest window
            TableColumn("Qualité") { item in
                QualityCell(item: item)
            }
            .width(min: 130, ideal: 130, max: 140)
            TableColumn("Taille") { item in
                Text(sizeText(item)).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 70, max: 90)
            TableColumn("État") { item in
                DownloadStatusCell(item: item)
            }
            .width(min: 180, ideal: 190)
        }
        .alternatingRowBackgrounds()
        .contextMenu(forSelectionType: DownloadItem.ID.self) { ids in
            let items = store.items.filter { ids.contains($0.id) }
            let files = items.compactMap(\.file)
            if !files.isEmpty {
                Button("Afficher dans le Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting(files + items.compactMap(\.transcript))
                }
                Button("Ouvrir", systemImage: "play") { files.forEach { NSWorkspace.shared.open($0) } }
                Divider()
            }
            Button("Copier le lien", systemImage: "link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(items.map(\.link).joined(separator: "\n"), forType: .string)
            }
            if items.count == 1, let url = URL(string: items[0].link) {
                Button("Ouvrir le lien", systemImage: "safari") { NSWorkspace.shared.open(url) }
            }
            let retryable = items.filter { if case .failed = $0.status { true } else { false } }
            if !retryable.isEmpty {
                Button("Réessayer", systemImage: "arrow.clockwise") { retryable.forEach(store.retry) }
            }
            Divider()
            Button(ids.count > 1 ? "Retirer \(ids.count) liens" : "Retirer de la liste", systemImage: "minus.circle", role: .destructive) {
                store.remove(ids)
            }
            .disabled(items.contains(where: \.isWorking))
        } primaryAction: { ids in
            store.items.filter { ids.contains($0.id) }.compactMap(\.file).forEach { NSWorkspace.shared.open($0) }
        }
        .onDeleteCommand { store.remove(store.selection) }
    }

    private func sizeText(_ item: DownloadItem) -> String {
        if let file = item.file { return file.fileSize.formattedBytes }
        guard let size = item.probe?.estimatedSize(item.quality, av1: YtDlp.av1Playable), size > 0 else { return "—" }
        return "≈ \(size.formattedBytes)"
    }
}

struct QualityCell: View {
    @Bindable var item: DownloadItem

    var body: some View {
        if item.status == .done || item.isWorking {
            Text(label).foregroundStyle(.secondary)
        } else {
            Picker("Qualité", selection: $item.quality) {
                ForEach(item.qualities) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)   // never wider than its column
        }
    }

    private var label: String {
        if item.quality == .best, let h = item.probe?.resultHeight(.best, av1: YtDlp.av1Playable) { return "Meilleure (\(h)p)" }
        return item.quality.label
    }
}

struct DownloadStatusCell: View {
    let item: DownloadItem
    /// Increased on the accent colour of a selected row, where red and green cannot be read.
    @Environment(\.backgroundProminence) private var prominence

    private func tint(_ color: Color) -> AnyShapeStyle {
        prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(color)
    }

    var body: some View {
        switch item.status {
        case .reading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(DownloadStore.shared.binary == nil ? "En attente de yt-dlp" : "Lecture du lien…").foregroundStyle(.secondary)
            }
            .font(.callout)
        case .ready:
            Text("Prêt").foregroundStyle(.secondary).font(.callout)
        case .working(let p):
            HStack(spacing: 8) {
                if let f = p.fraction {
                    ProgressView(value: f).progressViewStyle(.linear).frame(width: 70)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(stageLabel(p)).font(.callout).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
        case .done:
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.file, item.transcript].compactMap { $0 })
            } label: {
                Label(item.transcript != nil ? "Vidéo et transcription" : "Téléchargé", systemImage: "checkmark.circle.fill")
            }
            .buttonStyle(.plain)
            .foregroundStyle(tint(.green))
            .font(.callout)
            .help(item.file.map { "Afficher « \($0.lastPathComponent) » dans le Finder" } ?? "")
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(tint(.red)).font(.callout).lineLimit(2)
                .help(message)
        case .cancelled:
            Label("Arrêté", systemImage: "pause.circle").foregroundStyle(.secondary).font(.callout)
        }
    }

    private func stageLabel(_ p: VideoDownloader.Progress) -> String {
        switch p.stage {
        case .downloading:
            if let f = p.fraction { return "\(Int((f * 100).rounded())) % · \(p.label)" }
            return p.label
        case .converting, .transcribing: return p.label
        }
    }
}

// MARK: - Bottom bar

/// Always visible, on two lines: where, which quality, transcript; then the status and the actions.
struct VideoDownloadBar: View {
    @Environment(PreferencesStore.self) private var prefs
    private var store: DownloadStore { DownloadStore.shared }

    var body: some View {
        @Bindable var prefs = prefs
        VStack(spacing: 0) {
            if store.isRunning {
                ProgressView(value: store.progress)
                    .progressViewStyle(.linear)
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
            }
            HStack(spacing: 14) {
                Button { chooseFolder() } label: {
                    Label(folderName, systemImage: "folder").lineLimit(1)
                }
                .buttonStyle(.glass)
                .help("Dossier d'enregistrement : \(prefs.prefs.tools.videoDownload.destination.path)")
                .disabled(store.isRunning)

                Picker("Qualité", selection: Binding(
                    get: { prefs.prefs.tools.videoDownload.quality },
                    set: { prefs.prefs.tools.videoDownload.quality = $0; store.applyQuality($0) }
                )) {
                    ForEach(DownloadQuality.allCases) { Text($0.label).tag($0) }
                }
                .fixedSize()
                .disabled(store.isRunning)

                Toggle("Transcription", isOn: $prefs.prefs.tools.videoDownload.includeTranscript)
                    .toggleStyle(.checkbox)
                    .help("Enregistre aussi le texte : les sous-titres du site, sinon une transcription faite sur ce Mac (« \(prefs.prefs.tools.transcribe.model.label) »)")
                    .disabled(store.isRunning)
                Picker("Format", selection: $prefs.prefs.tools.transcribe.format) {
                    ForEach(TranscriptFormat.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .disabled(!prefs.prefs.tools.videoDownload.includeTranscript || store.isRunning)
                Spacer(minLength: 0)
                YtDlpMenu()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusLine).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    secondLine
                }
                .frame(minWidth: 150, alignment: .leading)
                Spacer(minLength: 8)
                Button { store.showAddLinks = true } label: { Label("Ajouter des liens", systemImage: "link.badge.plus") }
                    .buttonStyle(.glass)
                Button("Effacer", role: .destructive) { store.clear() }
                    .buttonStyle(.glass)
                    .disabled(store.isRunning || store.items.isEmpty)
                    .help("Vide la liste (les fichiers téléchargés restent)")
                if store.isRunning {
                    Button(role: .destructive) { store.stop() } label: { Label("Arrêter", systemImage: "stop.fill") }
                        .buttonStyle(.glassProminent)
                        .tint(.red)
                        .help("Arrête le téléchargement en cours. « Tout télécharger » le reprendra où il s'est arrêté.")
                } else {
                    Button { store.downloadAll() } label: {
                        Label("Tout télécharger", systemImage: "arrow.down.circle").frame(minWidth: 130)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!store.canRun)
                    .help(store.blocker ?? "Tout télécharger (⌘↩)")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
    }

    private var folderName: String {
        let o = prefs.prefs.tools.videoDownload
        return o.destinationPath.isEmpty ? "Téléchargements" : o.destination.lastPathComponent
    }

    private var statusLine: String {
        let n = store.items.count
        guard n > 0 else { return "Aucun lien" }
        let total = store.estimatedTotal
        return "\(n) lien\(n > 1 ? "s" : "")" + (total > 0 && !store.isRunning ? " · ≈ \(total.formattedBytes)" : "")
    }

    @ViewBuilder private var secondLine: some View {
        if store.isRunning {
            Text("\(Int((store.progress * 100).rounded())) %").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
        } else if let summary = store.summary {
            HStack(spacing: 8) {
                Text(summary).font(.system(size: 11)).foregroundStyle(store.failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(1).truncationMode(.middle).help(summary)
                if !store.lastOutputs.isEmpty {
                    Button("Afficher") { NSWorkspace.shared.activateFileViewerSelecting(store.lastOutputs) }
                        .buttonStyle(.link).font(.system(size: 11, weight: .medium))
                }
            }
        } else if let blocker = store.blocker {
            Text(blocker).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        } else {
            Text("Pour un usage personnel uniquement.").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choisir"
        panel.message = "Où enregistrer les vidéos téléchargées"
        panel.directoryURL = prefs.prefs.tools.videoDownload.destination
        if panel.runModal() == .OK, let url = panel.url {
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            prefs.prefs.tools.videoDownload.destinationPath = url.standardizedFileURL == downloads.standardizedFileURL ? "" : url.path
        }
    }
}
