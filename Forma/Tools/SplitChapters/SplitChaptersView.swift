import SwiftUI
import AppKit

/// The list of « Découper par chapitres »: each audiobook, and under it the chapters it will be cut into.
struct SplitChaptersList: View {
    @Bindable var store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    var body: some View {
        List(selection: $store.selection) {
            ForEach(store.items) { item in
                ToolFileRow(store: store, item: item, position: 0)
                    .tag(item.id)
                    .contextMenu { menu(for: item) }
                if let chapters = item.media?.chapters, !chapters.isEmpty {
                    ForEach(Array(chapters.enumerated()), id: \.offset) { n, chapter in
                        SplitChapterRow(chapter: chapter, number: n + 1, count: chapters.count,
                                        fileName: fileName(item, chapters, n))
                            .selectionDisabled()
                    }
                } else if item.media != nil, item.problem == nil {
                    Text("Ce fichier n'a pas de chapitres : il sera ignoré. Un livre audio M4B en a en général.")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.leading, 64)
                        .selectionDisabled()
                }
            }
        }
        .listStyle(.inset)
        .onDeleteCommand { store.remove(store.selection) }
        .animation(.smooth(duration: 0.2), value: store.items.map(\.id))
    }

    private func fileName(_ item: ToolItem, _ chapters: [MediaChapter], _ n: Int) -> String {
        let ext = prefs.prefs.tools.splitChapters.format.ext(for: item.url.pathExtension)
        return ToolNaming.chapter(book: ToolNaming.base(item.url), number: n + 1, count: chapters.count, title: chapters[n].title,
                                  maxBytes: ToolNaming.baseNameBudget(ext: ext)) + ".\(ext)"
    }

    @ViewBuilder private func menu(for item: ToolItem) -> some View {
        let ids = store.selection.contains(item.id) ? store.selection : [item.id]
        Button("Afficher dans le Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting(store.items.filter { ids.contains($0.id) }.map(\.url))
        }
        if !item.outputs.isEmpty {
            Button("Afficher les chapitres", systemImage: "doc.viewfinder") {
                NSWorkspace.shared.activateFileViewerSelecting(item.outputs)
            }
        }
        Divider()
        Button(ids.count > 1 ? "Retirer \(ids.count) livres" : "Retirer de la liste", systemImage: "minus.circle", role: .destructive) {
            store.remove(ids)
        }
        .disabled(store.isRunning)
    }
}

/// One chapter under its book: number, title, where it starts, how long it lasts.
private struct SplitChapterRow: View {
    let chapter: MediaChapter
    let number: Int
    let count: Int
    let fileName: String

    var body: some View {
        HStack(spacing: 10) {
            Text(String(format: count > 99 ? "%03d" : "%02d", number))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
            Text(chapter.title?.isEmpty == false ? chapter.title! : "Chapitre \(number)")
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            Text("\(MediaFormatting.duration(chapter.start)) · \(MediaFormatting.duration(chapter.duration))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 30)
        .padding(.vertical, 1)
        .help(fileName)
    }
}

/// Bottom bar of « Découper par chapitres »: the output format, and the names of the files.
struct SplitChaptersBar: View {
    let store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    private var format: AudioOutputFormat { prefs.prefs.tools.splitChapters.format }

    private var status: String {
        let books = store.items.count
        let chapters = store.items.compactMap { $0.media?.chapters.count }.reduce(0, +)
        let what = "\(books) livre\(books > 1 ? "s" : "") audio"
        return chapters > 0 ? "\(what) · \(chapters) chapitre\(chapters > 1 ? "s" : "")" : what
    }

    private var example: String {
        let item = store.items.first { !($0.media?.chapters.isEmpty ?? true) } ?? store.items.first
        let book = item.map { ToolNaming.base($0.url) } ?? "Livre"
        let title = item?.media?.chapters.first?.title ?? "Titre"
        let ext = format.ext(for: item?.url.pathExtension ?? "m4b")
        return ToolNaming.chapter(book: book, number: 1, count: item?.media?.chapters.count ?? 9, title: title,
                                  maxBytes: ToolNaming.baseNameBudget(ext: ext)) + ".\(ext)"
    }

    var body: some View {
        @Bindable var prefs = prefs
        ToolStoreBar(store: store, status: status, verb: "Découper", verbSymbol: "scissors",
                     optionsSummary: format == .keep ? "Format d'origine" : format.rawValue.uppercased()) {
            ToolOptionsForm(title: "Découper par chapitres") {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Format des chapitres").font(.subheadline.weight(.medium))
                    Picker("Format des chapitres", selection: $prefs.prefs.tools.splitChapters.format) {
                        ForEach(AudioOutputFormat.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    Text(format == .keep
                         ? "Les chapitres sont copiés sans ré-encodage : rien n'est perdu, et c'est très rapide."
                         : "Les chapitres sont convertis, sauf si le livre est déjà dans un codec que ce format accepte (M4B → M4A reste une copie).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Fichiers créés à côté du livre audio, avec le titre et le numéro de piste :")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text(example).font(.caption.monospaced()).lineLimit(2).truncationMode(.middle)
                }
            }
        }
    }
}
