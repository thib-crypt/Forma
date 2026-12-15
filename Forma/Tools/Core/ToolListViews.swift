import SwiftUI
import AppKit

// The window pieces shared by the tools that run through a `ToolStore`: the page (empty state, list, bottom bar),
// the ordered file list, and the bottom bar with its options popover and verb button.

/// The page of a tool that has a `ToolStore`.
struct ToolStorePage: View {
    @Environment(AppModel.self) private var model
    let store: ToolStore

    var body: some View {
        ToolScaffold(tool: store.tool, isEmpty: store.isEmpty,
                     onDrop: { model.drop($0, on: store.tool) > 0 || model.suggestion != nil }) {
            switch store.tool {
            case .organizePages: OrganizePagesList(store: store)
            case .splitChapters: SplitChaptersList(store: store)
            case .slideshow: SlideshowList(store: store)
            case .crop: CropList(store: store)
            case .removeBackground: RemoveBackgroundList(store: store)
            case .vectorize: VectorizeTable(store: store)
            case .appIcons: AppIconsSourceView(store: store)
            default: ToolFileList(store: store)
            }
        } bar: {
            switch store.tool {
            case .combinePDFs: CombinePDFsBar(store: store)
            case .splitPDF: SplitPDFBar(store: store)
            case .organizePages: OrganizePagesBar(store: store)
            case .imagesToPDF: ImagesToPDFBar(store: store)
            case .combineVideos, .mergeAudio: MediaConcatBar(store: store)
            case .splitChapters: SplitChaptersBar(store: store)
            case .slideshow: SlideshowBar(store: store)
            case .crop: CropBar(store: store)
            case .removeBackground: RemoveBackgroundBar(store: store)
            case .vectorize: VectorizeBar(store: store)
            case .appIcons: AppIconsBar(store: store)
            default: EmptyView()
            }
        }
    }
}

// MARK: - File list

/// The ordered list of a tool: drag to reorder (the order is the result's order for the tools that assemble),
/// ⌫ to remove.
struct ToolFileList: View {
    @Bindable var store: ToolStore

    var body: some View {
        List(selection: $store.selection) {
            ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
                ToolFileRow(store: store, item: item, position: index + 1)
                    .tag(item.id)
                    .contextMenu { menu(for: item) }
            }
            .onMove { store.move(fromOffsets: $0, toOffset: $1) }
        }
        .listStyle(.inset)
        .alternatingRowBackgrounds()
        .onDeleteCommand { store.remove(store.selection) }
        .animation(.smooth(duration: 0.2), value: store.items.map(\.id))
    }

    @ViewBuilder private func menu(for item: ToolItem) -> some View {
        let ids = store.selection.contains(item.id) ? store.selection : [item.id]
        Button("Afficher dans le Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting(store.items.filter { ids.contains($0.id) }.map(\.url))
        }
        if !item.outputs.isEmpty {
            Button("Afficher le résultat", systemImage: "doc.viewfinder") {
                NSWorkspace.shared.activateFileViewerSelecting(item.outputs)
            }
        }
        Divider()
        Button(ids.count > 1 ? "Retirer \(ids.count) fichiers" : "Retirer de la liste", systemImage: "minus.circle", role: .destructive) {
            store.remove(ids)
        }
        .disabled(store.isRunning)
    }
}

struct ToolFileRow: View {
    let store: ToolStore
    let item: ToolItem
    let position: Int
    @Environment(PreferencesStore.self) private var prefs

    var body: some View {
        HStack(spacing: 12) {
            if store.tool.shape == .assemble {
                Text("\(position)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 26, alignment: .trailing)
            }
            thumbnail
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            ToolItemStatusView(item: item)
        }
        .padding(.vertical, 3)
        .help(item.url.path)
    }

    private var thumbnail: some View {
        Group {
            if let t = item.thumbnail {
                Image(nsImage: t).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: store.tool.takesPDFOnly ? "doc.richtext" : "photo").foregroundStyle(.tertiary)
            }
        }
        .frame(width: 40, height: 44)
        .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
    }

    private var detail: String {
        var parts: [String] = []
        if let m = item.media { parts += MediaTools.detail(m, tool: store.tool) }
        if let n = item.pageCount { parts.append("\(n) page\(n > 1 ? "s" : "")") }
        if let s = item.pixelSize {
            parts.append("\(Int(s.width)) × \(Int(s.height)) px")
            let o = prefs.prefs.tools.imagesToPDF
            if o.pageSize != .fitToImage {
                let page = PDFPageGeometry.pageSize(o.pageSize, customMM: CGSize(width: o.customWidthMM, height: o.customHeightMM), image: s)
                parts.append("\(o.pageSize.label) \(page.width > page.height ? "paysage" : "portrait")")
            }
        }
        parts.append(item.size.formattedBytes)
        return parts.joined(separator: " · ")
    }
}

/// Right side of a row: what happened to the file.
struct ToolItemStatusView: View {
    let item: ToolItem

    var body: some View {
        Group {
            if let problem = item.problem {
                Label(problem, systemImage: "lock.trianglebadge.exclamationmark")
                    .foregroundStyle(.orange)
            } else {
                switch item.status {
                case .pending: Text("Prêt").foregroundStyle(.secondary)
                case .processing(let p):
                    ProgressView(value: p).progressViewStyle(.linear).frame(width: 80)
                case .done:
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting(item.outputs)
                    } label: {
                        Label(item.outputs.count > 1 ? "\(item.outputs.count) fichiers" : "Fait", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.green)
                    .help("Afficher le résultat dans le Finder")
                case .failed(let message):
                    Label("Échec", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).help(message)
                case .skipped(let message):
                    Text(message).foregroundStyle(.secondary)
                case .cancelled:
                    Text("Arrêté").foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
        .lineLimit(1)
    }
}

// MARK: - Bottom bar

/// Bottom bar of a store tool: status on the left, the options popover and the verb on the right; Arrêter while it
/// runs (what is done stays). Tools without an options popover pass a nil summary; `controls` sit in the middle.
struct ToolStoreBar<Options: View, Controls: View>: View {
    let store: ToolStore
    /// Left line when idle ("3 PDF · 45 pages").
    let status: String
    let verb: String
    let verbSymbol: String
    /// Nil: no options button.
    let optionsSummary: String?
    @ViewBuilder var options: Options
    @ViewBuilder var controls: Controls

    var body: some View {
        ToolBottomBarLayout(progress: store.isRunning ? store.progress : nil) {
            VStack(alignment: .leading, spacing: 2) {
                Text(status).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                secondLine
            }
        } controls: {
            controls
        } actions: {
            if let optionsSummary { ToolOptionsButton(summary: optionsSummary) { options } }
            if !store.isRunning, store.tool.shape == .perFile, store.pendingCount == 0, !store.items.isEmpty {
                Button { store.resetAll() } label: { Label("Refaire", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(.glass)
                    .help("Remet tous les fichiers à faire, par exemple après avoir changé les options")
            }
            if !store.isRunning {
                Button("Vider", role: .destructive) { store.clear() }
                    .buttonStyle(.glass)
                    .help("Retire tous les fichiers de la liste (les fichiers eux-mêmes ne bougent pas)")
            }
            if store.isRunning {
                Button(role: .destructive) { store.stop() } label: { Label("Arrêter", systemImage: "stop.fill") }
                    .buttonStyle(.glassProminent)
                    .tint(.red)
                    .help(store.tool.shape == .perFile
                          ? "Arrête après le fichier en cours. Les fichiers déjà faits sont gardés."
                          : "Arrête sans rien écrire.")
            } else {
                Button { store.run() } label: {
                    Label(verb, systemImage: verbSymbol).frame(minWidth: 110)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!store.canRun)
                .help(store.blocker ?? "\(verb) (⌘↩)")
            }
        }
    }

    @ViewBuilder private var secondLine: some View {
        if store.isRunning {
            Text("\(Int((store.progress * 100).rounded())) %").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
        } else if let summary = store.summary {
            HStack(spacing: 8) {
                Text(summary).font(.system(size: 11)).foregroundStyle(store.failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(1).truncationMode(.middle)
                    .help(summary)
                if !store.lastOutputs.isEmpty {
                    Button("Afficher") { NSWorkspace.shared.activateFileViewerSelecting(store.lastOutputs) }
                        .buttonStyle(.link).font(.system(size: 11, weight: .medium))
                    let undoable = HistoryModel.shared.entries.filter { store.lastHistoryIDs.contains($0.id) && !$0.isUndone }
                    if !undoable.isEmpty {
                        Button("Annuler") { Toast.show(HistoryModel.shared.undo(undoable), symbol: "arrow.uturn.backward") }
                            .buttonStyle(.link).font(.system(size: 11, weight: .medium))
                            .help("Met le résultat à la Corbeille")
                    }
                }
            }
        } else if let blocker = store.blocker {
            Text(blocker).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        } else {
            Text("Prêt. Glissez d'autres fichiers pour les ajouter.").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

extension ToolStoreBar where Controls == EmptyView {
    /// A bar with an options popover and nothing in the middle (the PDF tools).
    init(store: ToolStore, status: String, verb: String, verbSymbol: String, optionsSummary: String?,
         @ViewBuilder options: () -> Options) {
        self.init(store: store, status: status, verb: verb, verbSymbol: verbSymbol, optionsSummary: optionsSummary,
                  options: options, controls: { EmptyView() })
    }
}

// MARK: - Options popover pieces

/// An options popover: a titled form, narrow, like the pipeline tools' quick settings.
struct ToolOptionsForm<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            content
        }
        .padding(18)
        .frame(width: 340)
    }
}

/// A labelled text field with a help line under it.
struct ToolOptionField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    var help: String?
    var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.subheadline.weight(.medium))
            TextField(label, text: $text, prompt: Text(placeholder))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if let help {
                Text(help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
