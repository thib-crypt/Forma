import SwiftUI
import AppKit

/// The table of « Vectoriser »: a preview (the SVG once traced), the image, its size, its style, its status.
struct VectorizeTable: View {
    @Bindable var store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    var body: some View {
        Table(store.items, selection: $store.selection) {
            TableColumn("Aperçu") { item in
                VectorizePreviewCell(item: item)
            }
            .width(56)
            TableColumn("Nom") { item in
                Text(item.name).lineLimit(1).truncationMode(.middle).help(item.url.path)
            }
            .width(min: 140, ideal: 260)
            TableColumn("Dimensions") { item in
                Text(item.pixelSize.map { "\(Int($0.width)) × \(Int($0.height))" } ?? "–")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 100)
            TableColumn("Style") { item in
                Picker("Style", selection: styleBinding(item)) {
                    ForEach(VectorizeStyle.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .disabled(store.isRunning)
                .help(style(of: item).help)
            }
            .width(min: 110, ideal: 130)
            TableColumn("État") { item in
                ToolItemStatusView(item: item)
            }
            .width(min: 90, ideal: 120)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: ToolItem.ID.self) { ids in
            if let first = ids.first, let item = store.items.first(where: { $0.id == first }) {
                ImageRowMenu(store: store, item: item)
            }
        } primaryAction: { ids in
            let outs = store.items.filter { ids.contains($0.id) }.flatMap(\.outputs)
            outs.forEach { NSWorkspace.shared.open($0) }
        }
        .onDeleteCommand { store.remove(store.selection) }
    }

    private var defaultStyle: VectorizeStyle { prefs.prefs.tools.vectorize.style }

    private func style(of item: ToolItem) -> VectorizeStyle {
        item.choice.flatMap(VectorizeStyle.init(rawValue:)) ?? defaultStyle
    }

    /// A row's style. Choosing the default style of the list clears the row's own choice; a done row whose style
    /// changes is to do again.
    private func styleBinding(_ item: ToolItem) -> Binding<VectorizeStyle> {
        Binding(get: { style(of: item) }, set: { new in
            guard new != style(of: item) else { return }
            item.choice = new == defaultStyle ? nil : new.rawValue
            if item.status.isFinished { item.status = .pending }
        })
    }
}

/// The source thumbnail, then the traced SVG; a click shows it larger.
struct VectorizePreviewCell: View {
    let item: ToolItem
    @State private var shown = false

    var body: some View {
        let svg = item.outputs.first
        QuickLookThumbnail(url: svg ?? item.url, side: 40, checkerboard: svg != nil)
            .contentShape(.rect)
            .onTapGesture { if svg != nil { shown = true } }
            .help(svg == nil ? item.name : "Cliquez pour agrandir le SVG")
            .popover(isPresented: $shown, arrowEdge: .trailing) {
                VStack(spacing: 8) {
                    QuickLookThumbnail(url: svg, side: 420, checkerboard: true)
                    HStack {
                        Text(svg?.lastPathComponent ?? "").font(.callout).lineLimit(1)
                        Text(svg.map { $0.fileSize.formattedBytes } ?? "").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Ouvrir") { svg.map { _ = NSWorkspace.shared.open($0) } }
                        Button("Afficher") { svg.map { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }
                    }
                }
                .padding(14)
                .frame(width: 448)
            }
    }
}

/// Bottom bar of « Vectoriser »: the style for every row in the middle, no options popover (the style is in the list).
struct VectorizeBar: View {
    let store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    private var status: String {
        let n = store.items.count
        return "\(n) image\(n > 1 ? "s" : "")"
    }

    var body: some View {
        ToolStoreBar(store: store, status: status, verb: "Vectoriser tout", verbSymbol: ToolID.vectorize.symbol,
                     optionsSummary: nil) {
            EmptyView()
        } controls: {
            Menu {
                ForEach(VectorizeStyle.allCases) { style in
                    Button {
                        let old = prefs.prefs.tools.vectorize.style
                        prefs.prefs.tools.vectorize.style = style
                        for item in store.items {
                            let before = item.choice.flatMap(VectorizeStyle.init(rawValue:)) ?? old
                            item.choice = nil
                            if before != style, item.status.isFinished { item.status = .pending }
                        }
                    } label: {
                        Text("\(style.label) — \(style.help)")
                    }
                }
            } label: {
                Label("Style de toutes les lignes : \(prefs.prefs.tools.vectorize.style.label)", systemImage: "paintbrush.pointed")
            }
            .menuStyle(.button)
            .buttonStyle(.glass)
            .fixedSize()
            .disabled(store.isRunning)
            .help("Applique un même style à toutes les lignes")
        }
    }
}
