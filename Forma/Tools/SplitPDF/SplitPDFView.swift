import SwiftUI

/// Bottom bar of « Diviser un PDF »: page ranges, or one PDF per page.
struct SplitPDFBar: View {
    let store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    private var range: String { prefs.prefs.tools.splitPDF.pageRange }
    private var isBlank: Bool { range.allSatisfy { $0.isWhitespace || $0 == "," || $0 == ";" } }

    private var status: String {
        let n = store.items.count
        let pages = store.items.compactMap(\.pageCount).reduce(0, +)
        return "\(n) PDF" + (pages > 0 ? " · \(pages) pages" : "")
    }

    private var error: String? {
        guard !isBlank else { return nil }
        do { _ = try PageRanges.parse(range, pageCount: Int(Int32.max)); return nil } catch { return error.localizedDescription }
    }

    var body: some View {
        @Bindable var prefs = prefs
        ToolStoreBar(store: store, status: status, verb: "Diviser", verbSymbol: ToolID.splitPDF.symbol,
                     optionsSummary: isBlank ? "Une page par fichier" : "Pages \(range.trimmingCharacters(in: .whitespaces))") {
            ToolOptionsForm(title: "Diviser un PDF") {
                ToolOptionField(label: "Pages à extraire", placeholder: "1-3, 5, 8-",
                                text: $prefs.prefs.tools.splitPDF.pageRange,
                                help: "Une plage par fichier, par exemple 1-3, 5, 8- (8- va jusqu'à la fin). Vide : un PDF par page.",
                                error: error)
                Text(example).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var example: String {
        let base = store.items.first.map { ToolNaming.base($0.url) } ?? "document"
        guard !isBlank, error == nil, let r = try? PageRanges.parse(range, pageCount: 9999), let first = r.first else {
            return "Fichiers créés à côté de l'original : \(base)-1.pdf, \(base)-2.pdf…"
        }
        return "Fichiers créés à côté de l'original : \(base)-\(first.label).pdf" + (r.count > 1 ? "…" : "")
    }

    // Shown in the list rows' context, not here: the parse needs each PDF's length.
}
