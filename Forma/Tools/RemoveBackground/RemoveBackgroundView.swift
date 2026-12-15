import SwiftUI
import AppKit

/// The list of « Supprimer l'arrière-plan »: each image, then its cut-out on a checkerboard once done.
struct RemoveBackgroundList: View {
    @Bindable var store: ToolStore

    var body: some View {
        List(selection: $store.selection) {
            ForEach(store.items) { item in
                RemoveBackgroundRow(item: item)
                    .tag(item.id)
                    .contextMenu { ImageRowMenu(store: store, item: item) }
            }
            .onMove { store.move(fromOffsets: $0, toOffset: $1) }
        }
        .listStyle(.inset)
        .alternatingRowBackgrounds()
        .onDeleteCommand { store.remove(store.selection) }
        .animation(.smooth(duration: 0.2), value: store.items.map(\.id))
    }
}

struct RemoveBackgroundRow: View {
    let item: ToolItem

    var body: some View {
        HStack(spacing: 10) {
            QuickLookThumbnail(url: item.url, side: 44)
            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
            QuickLookThumbnail(url: item.outputs.first, side: 44, placeholder: "person.and.background.dotted",
                          checkerboard: true)
                .opacity(item.outputs.isEmpty ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Text(imageDetail(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            ToolItemStatusView(item: item)
        }
        .padding(.vertical, 3)
        .help(item.url.path)
    }
}

/// Bottom bar of « Supprimer l'arrière-plan ». The reference app has no options here; Forma's popover holds what it
/// adds: crop to the subject, a background colour, HEIC.
struct RemoveBackgroundBar: View {
    let store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    private var options: RemoveBackgroundOptions { prefs.prefs.tools.removeBackground }

    private var status: String {
        let n = store.items.count
        return "\(n) image\(n > 1 ? "s" : "")"
    }

    private var summary: String {
        var parts = [options.format.label + (options.backgroundRGB == nil ? " transparent" : "")]
        if options.backgroundRGB != nil { parts.append("fond \(options.background.uppercased())") }
        if options.cropToSubject { parts.append("recadré") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        @Bindable var prefs = prefs
        ToolStoreBar(store: store, status: status, verb: "Détourer", verbSymbol: ToolID.removeBackground.symbol,
                     optionsSummary: summary) {
            ToolOptionsForm(title: "Supprimer l'arrière-plan") {
                Toggle("Recadrer au sujet", isOn: $prefs.prefs.tools.removeBackground.cropToSubject)
                Text("L'image s'arrête aux bords du sujet au lieu de garder toute sa taille.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Fond").font(.subheadline.weight(.medium))
                    HStack {
                        Picker("Fond", selection: Binding(
                            get: { options.backgroundRGB != nil },
                            set: { prefs.prefs.tools.removeBackground.background = $0 ? "#FFFFFF" : "" })) {
                            Text("Transparent").tag(false)
                            Text("Couleur").tag(true)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 180)
                        if options.backgroundRGB != nil {
                            ColorPicker("Couleur du fond", selection: colorBinding, supportsOpacity: false).labelsHidden()
                            Text(options.background.uppercased()).font(.callout.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Format").font(.subheadline.weight(.medium))
                    Picker("Format", selection: $prefs.prefs.tools.removeBackground.format) {
                        ForEach(CutoutFormat.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                    Text(options.format == .png ? "PNG : lu partout, sans perte." : "HEIC : bien plus léger, lu par les appareils Apple.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Text("Enregistré à côté de l'image : \(example). Une image sans sujet est ignorée.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var example: String {
        let base = store.items.first.map { ToolNaming.cutout($0.url) } ?? "photo_détouré"
        return "\(base).\(options.format.ext)"
    }

    private var colorBinding: Binding<Color> {
        Binding(get: {
            let c = options.backgroundRGB ?? (1, 1, 1)
            return Color(.sRGB, red: c.r, green: c.g, blue: c.b)
        }, set: { color in
            guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
            prefs.prefs.tools.removeBackground.background = HexColor.string(r: c.redComponent, g: c.greenComponent, b: c.blueComponent)
        })
    }
}
