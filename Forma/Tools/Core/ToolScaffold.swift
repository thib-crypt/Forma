import SwiftUI
import AppKit

// The common frame of a tool page: a drop zone while the list is empty, the list, and a bottom bar
// laid out as status · controls · options · actions. The pipeline tools (Convertir, Compresser, Agrandir) fill it with
// `FileListView` and `BottomBar`; the tools of the next lots reuse the same pieces.

struct ToolScaffold<List: View, Bar: View>: View {
    let tool: ToolID
    let isEmpty: Bool
    /// Called with the dropped files; returns whether anything was taken.
    let onDrop: ([URL]) -> Bool
    @ViewBuilder var list: List
    @ViewBuilder var bar: Bar

    @State private var targeted = false

    var body: some View {
        ZStack {
            if isEmpty {
                ToolDropZone(tool: tool, targeted: targeted)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                list.transition(.opacity)
                if targeted { DropOverlay() }
            }
        }
        .animation(.smooth(duration: 0.25), value: isEmpty)
        .animation(.smooth(duration: 0.15), value: targeted)
        .safeAreaInset(edge: .top, spacing: 0) { ToolSuggestionBanner(tool: tool) }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isEmpty { bar.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let taken = onDrop(urls)
            if taken { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
            return taken
        } isTargeted: { targeted = $0 }
    }
}

// MARK: - Empty state

struct ToolDropZone: View {
    let tool: ToolID
    var targeted: Bool

    private var subtitle: String {
        switch tool {
        case .convert: "Images, vidéos, audio, documents, PDF et RAW : plus de 130 formats, traités sur ce Mac."
        case .compress: "Réduisez le poids sans perte visible. Les originaux ne sont jamais modifiés par défaut."
        case .upscale: "Agrandissez vos images ×2 ou ×4 avec la super-résolution d'Apple,\nexécutée sur le Neural Engine : détails nets, sans halo, sans envoi en ligne."
        case .combinePDFs: "Un seul PDF, dans l'ordre de la liste. Texte, liens et signets restent intacts."
        case .splitPDF: "Extrayez des plages de pages, ou un PDF par page. L'original ne change pas."
        case .organizePages: "Réordonnez, pivotez ou supprimez des pages, puis enregistrez un nouveau PDF."
        case .imagesToPDF: "Une page par image, dans l'ordre de la liste, avec un mot de passe si besoin."
        case .combineVideos: "Une seule vidéo, dans l'ordre de la liste. Sans perte quand les clips se ressemblent."
        case .slideshow: "Un film MP4 : chaque image reste quelques secondes, chaque vidéo joue sa durée."
        case .mergeAudio: "Un seul fichier, dans l'ordre de la liste, avec un chapitre par fichier si vous voulez."
        case .splitChapters: "Un fichier par chapitre, nommé et numéroté, à côté du livre audio."
        case .crop: "Retirez des marges, rognez les bords vides ou recadrez aux proportions voulues.\nLes PDF gardent leur texte et leurs liens."
        case .removeBackground: "Le sujet est détouré sur ce Mac par Vision, sur fond transparent."
        case .vectorize: "Chaque image devient un SVG net à toutes les tailles : logo, photo ou noir et blanc."
        case .appIcons: "Une icône macOS (.icns), Windows (.ico) et iOS (AppIcon.appiconset) à partir d'une seule image."
        case .transcribe: "Le texte ou les sous-titres de vos enregistrements, transcrits sur ce Mac.\nRien n'est envoyé en ligne."
        default: ""
        }
    }

    private var kinds: [MediaKind] { MediaKind.visible.filter(tool.accepts.contains) }

    var body: some View {
        VStack(spacing: 22) {
            ZStack {
                Circle().fill(.tint.opacity(targeted ? 0.22 : 0.12)).frame(width: 128, height: 128)
                Image(systemName: tool == .upscale ? "sparkles" : tool.symbol)
                    .font(.system(size: 50, weight: .medium))
                    .foregroundStyle(.tint)
                    .symbolEffect(.bounce, value: targeted)
            }
            VStack(spacing: 6) {
                Text(targeted ? "Relâchez pour ajouter" : tool.emptyTitle)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .multilineTextAlignment(.center)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if tool == .upscale { UpscaleModelRow().padding(.top, 4) }
            }
            VStack(spacing: 8) {
                Button { AddPanel.present(tool: tool) } label: {
                    Label("Choisir des fichiers…", systemImage: "plus")
                        .padding(.horizontal, 10).padding(.vertical, 4)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                Text("ou ⌘O").font(.caption).foregroundStyle(.tertiary)
            }

            if kinds.count > 1 {
                HStack(spacing: 10) {
                    ForEach(kinds) { k in
                        Label(k.label, systemImage: k.symbol)
                            .font(.callout)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .glassEffect(.regular, in: .capsule)
                    }
                }
                .foregroundStyle(.secondary)
            }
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

struct DropOverlay: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(.tint.opacity(0.08))
            .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .overlay {
                Label("Ajouter à la liste", systemImage: "plus.circle.fill")
                    .font(.title2.weight(.semibold))
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .glassEffect(.regular, in: .capsule)
            }
            .padding(14)
            .allowsHitTesting(false)
    }
}

// MARK: - Wrong files dropped

/// Banner shown when files dropped on a tool were not for it, with the tool that takes them.
struct ToolSuggestionBanner: View {
    @Environment(AppModel.self) private var model
    let tool: ToolID

    var body: some View {
        if let s = model.suggestion, s.refusedBy == tool {
            HStack(spacing: 10) {
                Image(systemName: "info.circle.fill").foregroundStyle(.tint)
                Text(s.message).lineLimit(2)
                Spacer(minLength: 8)
                if let alt = s.alternative {
                    Button("Ouvrir dans \(alt.label)") { model.acceptSuggestion() }
                        .buttonStyle(.glass)
                }
                Button { model.suggestion = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Fermer")
            }
            .font(.callout)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 14).padding(.top, 10)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - Bottom bar

/// Layout of every tool's bottom bar: status on the left, the tool's controls in the middle, options and actions on
/// the right. A thin progress bar runs along the top while the tool works.
struct ToolBottomBarLayout<Status: View, Controls: View, Actions: View>: View {
    var progress: Double?
    @ViewBuilder var status: Status
    @ViewBuilder var controls: Controls
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            if let progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
            }
            HStack(spacing: 12) {
                status.frame(minWidth: 150, alignment: .leading)
                Spacer(minLength: 8)
                controls
                Spacer(minLength: 8)
                HStack(spacing: 8) { actions }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
    }
}

/// The bottom bar's options button: a short summary of the current options, opening a popover to change them.
struct ToolOptionsButton<Content: View>: View {
    let summary: String
    @ViewBuilder var content: Content
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            // The summary only shows when the bar has room for it; the icon alone otherwise.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                    Text(summary).lineLimit(1).fixedSize()
                }
                Image(systemName: "slider.horizontal.3")
            }
        }
        .buttonStyle(.glass)
        .help(summary.isEmpty ? "Options de l'outil" : "Options de l'outil : \(summary)")
        .popover(isPresented: $shown, arrowEdge: .top) { content }
    }
}

// MARK: - Sidebar activity

/// Small ring that fills with the tool's progress, shown on its sidebar row while it works.
struct ToolProgressRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.04, min(1, fraction)))
                .stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth(duration: 0.3), value: fraction)
        }
        .frame(width: 14, height: 14)
        .accessibilityLabel("Progression")
        .accessibilityValue("\(Int(fraction * 100)) %")
    }
}
