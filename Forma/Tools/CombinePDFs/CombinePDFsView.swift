import SwiftUI

/// Bottom bar of « Combiner des PDF »: the list order is the page order of the result.
struct CombinePDFsBar: View {
    let store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    private var status: String {
        let n = store.items.count
        let pages = store.items.compactMap(\.pageCount).reduce(0, +)
        return "\(n) PDF" + (pages > 0 ? " · \(pages) pages" : "")
    }

    private var automaticName: String {
        store.items.first.map { "\(ToolNaming.combinedPDF(first: $0.url)).pdf" } ?? "(combiné).pdf"
    }

    var body: some View {
        @Bindable var prefs = prefs
        let name = prefs.prefs.tools.combinePDFs.outputName
        ToolStoreBar(store: store, status: status, verb: "Combiner", verbSymbol: ToolID.combinePDFs.symbol,
                     optionsSummary: ToolNaming.custom(name, ext: "pdf").map { "\($0).pdf" } ?? "Nom automatique") {
            ToolOptionsForm(title: "Combiner des PDF") {
                ToolOptionField(label: "Nom du fichier combiné", placeholder: automaticName,
                                text: $prefs.prefs.tools.combinePDFs.outputName,
                                help: "Enregistré à côté du premier PDF de la liste. Vide : nom automatique.")
                Text("Les pages suivent l'ordre de la liste : glissez les lignes pour le changer. Texte, liens et signets sont gardés ; chaque PDF devient un signet.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
