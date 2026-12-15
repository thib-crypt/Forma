import SwiftUI
import AppKit

/// « Organiser les pages »: the pages of one PDF, in the order they will be saved. Drag to reorder, turn, delete;
/// a click on a thumbnail shows the page large. The source file is never changed.
struct OrganizePagesList: View {
    @Bindable var store: ToolStore

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let problem = store.source?.problem {
                ContentUnavailableView {
                    Label("Impossible d'ouvrir ce PDF", systemImage: "lock.trianglebadge.exclamationmark")
                } description: {
                    Text(problem)
                } actions: {
                    Button("Choisir un autre PDF…") { AddPanel.present(tool: .organizePages) }
                }
            } else if store.pages.isEmpty {
                ProgressView("Lecture des pages…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $store.pageSelection) {
                    ForEach(Array(store.pages.enumerated()), id: \.element.id) { position, page in
                        PageRow(store: store, page: page, position: position + 1)
                            .tag(page.id)
                            .contextMenu { menu(for: page) }
                    }
                    .onMove { store.movePages(fromOffsets: $0, toOffset: $1) }
                }
                .listStyle(.inset)
                .alternatingRowBackgrounds()
                .onDeleteCommand { store.deletePages(store.pageSelection) }
                .animation(.smooth(duration: 0.2), value: store.pages)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let t = store.source?.thumbnail {
                Image(nsImage: t).resizable().aspectRatio(contentMode: .fit).frame(width: 22, height: 26)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(store.source?.name ?? "").font(.headline).lineLimit(1).truncationMode(.middle)
                if let n = store.source?.pageCount {
                    Text(store.pagesEdited ? "\(store.pages.count) page\(store.pages.count > 1 ? "s" : "") sur \(n) · modifié" : "\(n) page\(n > 1 ? "s" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !store.pageSelection.isEmpty {
                Button { store.rotate(store.pageSelection, by: -90) } label: { Image(systemName: "rotate.left") }
                    .help("Pivoter la sélection vers la gauche")
                Button { store.rotate(store.pageSelection, by: 90) } label: { Image(systemName: "rotate.right") }
                    .help("Pivoter la sélection vers la droite")
                Button(role: .destructive) { store.deletePages(store.pageSelection) } label: { Image(systemName: "trash") }
                    .help("Supprimer la sélection (⌫)")
                    .disabled(store.pageSelection.count >= store.pages.count)
            }
            Button("Rétablir") { store.resetPages() }
                .disabled(!store.pagesEdited || store.isRunning)
                .help("Revenir aux pages du fichier d'origine")
        }
        .buttonStyle(.glass)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder private func menu(for page: PageItem) -> some View {
        let ids = store.pageSelection.contains(page.id) ? store.pageSelection : [page.id]
        Button("Pivoter à gauche", systemImage: "rotate.left") { store.rotate(ids, by: -90) }
        Button("Pivoter à droite", systemImage: "rotate.right") { store.rotate(ids, by: 90) }
        Divider()
        Button(ids.count > 1 ? "Supprimer \(ids.count) pages" : "Supprimer la page", systemImage: "trash", role: .destructive) {
            store.deletePages(ids)
        }
        .disabled(ids.count >= store.pages.count)
    }
}

private struct PageRow: View {
    let store: ToolStore
    let page: PageItem
    let position: Int
    @State private var thumbnail: NSImage?
    @State private var showPreview = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            Text("\(position)")
                .font(.title3.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
            Button { showPreview = true } label: { pageImage(thumbnail, height: 76) }
                .buttonStyle(.plain)
                .help("Voir la page en grand")
                .popover(isPresented: $showPreview, arrowEdge: .trailing) {
                    LargePagePreview(store: store, page: page)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text("Page \(position)").font(.body.weight(.medium))
                HStack(spacing: 6) {
                    if page.index + 1 != position { Text("page \(page.index + 1) de l'original") }
                    if page.rotation != 0 {
                        Label("\(page.rotation)°", systemImage: "rotate.right").labelStyle(.titleAndIcon)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 4) {
                Button { store.rotate([page.id], by: -90) } label: { Image(systemName: "rotate.left") }
                    .help("Pivoter vers la gauche")
                Button { store.rotate([page.id], by: 90) } label: { Image(systemName: "rotate.right") }
                    .help("Pivoter vers la droite")
                Button(role: .destructive) { store.deletePages([page.id]) } label: { Image(systemName: "trash") }
                    .help("Supprimer cette page")
                    .disabled(store.pages.count <= 1)
            }
            .buttonStyle(.borderless)
            .opacity(hovering ? 1 : 0.35)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .task(id: page.index) { thumbnail = await store.renderer.image(index: page.index, maxSide: 160) }
    }

    private func pageImage(_ image: NSImage?, height: CGFloat) -> some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .frame(width: height * 0.78, height: height)
        .rotationEffect(.degrees(Double(page.rotation)))
        // Turned a quarter, the page must still fit its slot.
        .scaleEffect(page.rotation % 180 == 0 ? 1 : 0.78)
        .animation(.smooth(duration: 0.25), value: page.rotation)
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
    }
}

/// The page shown large (popover from its thumbnail).
private struct LargePagePreview: View {
    let store: ToolStore
    let page: PageItem
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .rotationEffect(.degrees(Double(page.rotation)))
                    .scaleEffect(page.rotation % 180 == 0 ? 1 : 520 / 600)
            } else {
                ProgressView()
            }
        }
        .frame(width: 520, height: 600)
        .padding(12)
        .task { image = await store.renderer.image(index: page.index, maxSide: 1100) }
    }
}

/// Bottom bar of « Organiser les pages ».
struct OrganizePagesBar: View {
    let store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    private var status: String {
        guard store.source?.pageCount != nil else { return store.source?.name ?? "" }
        let n = store.pages.count
        return "\(n) page\(n > 1 ? "s" : "") à enregistrer"
    }

    var body: some View {
        @Bindable var prefs = prefs
        let name = prefs.prefs.tools.organizePages.outputName
        ToolStoreBar(store: store, status: status, verb: "Enregistrer", verbSymbol: "square.and.arrow.down",
                     optionsSummary: ToolNaming.custom(name, ext: "pdf").map { "\($0).pdf" } ?? "Nom automatique") {
            ToolOptionsForm(title: "Organiser les pages") {
                ToolOptionField(label: "Nom du nouveau PDF",
                                placeholder: store.source.map { "\(ToolNaming.organizedPDF($0.url)).pdf" } ?? "(modifié).pdf",
                                text: $prefs.prefs.tools.organizePages.outputName,
                                help: "Enregistré à côté de l'original, qui ne change pas. Vide : nom automatique.")
                Text("Glissez les pages pour les réordonner, ⌫ supprime la sélection. Texte, liens et signets des pages gardées sont conservés.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
