import SwiftUI
import AppKit

/// « Icônes d'app »: the source image (one at a time), the formats to make and the macOS shape, and what will be written.
struct AppIconsSourceView: View {
    let store: ToolStore
    @Environment(PreferencesStore.self) private var prefs
    @State private var preview: NSImage?

    private var options: AppIconsOptions { prefs.prefs.tools.appIcons }
    private var item: ToolItem? { store.items.first }

    var body: some View {
        @Bindable var prefs = prefs
        ScrollView {
            VStack(spacing: 22) {
                if let item {
                    HStack(alignment: .top, spacing: 28) {
                        VStack(spacing: 8) {
                            ZStack {
                                if let preview {
                                    Image(nsImage: preview).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                                } else {
                                    QuickLookThumbnail(url: item.url, side: 200)
                                }
                            }
                            .frame(width: 200, height: 200)
                            .background { Checkerboard(square: 8).opacity(0.5).clipShape(.rect(cornerRadius: 10)) }
                            Text(item.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                            Text(imageDetail(item)).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(width: 220)

                        VStack(alignment: .leading, spacing: 14) {
                            if let warning = sizeWarning(item) {
                                Label(warning, systemImage: "exclamationmark.triangle.fill")
                                    .font(.callout)
                                    .foregroundStyle(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Text("Formats").font(.headline)
                            Toggle(isOn: $prefs.prefs.tools.appIcons.macOS) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("macOS · AppIcon.icns")
                                    Text("16 à 1024 px, Retina compris").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if options.macOS {
                                Picker("Forme", selection: $prefs.prefs.tools.appIcons.shape) {
                                    ForEach(AppIconShape.allCases) { Text($0.label).tag($0) }
                                }
                                .pickerStyle(.radioGroup)
                                .padding(.leading, 22)
                                .help("La forme macOS est appliquée à l'icône .icns seulement")
                            }
                            Toggle(isOn: $prefs.prefs.tools.appIcons.windows) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Windows · AppIcon.ico")
                                    Text("16 à 256 px dans un seul fichier").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Toggle(isOn: $prefs.prefs.tools.appIcons.iOS) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("iOS · AppIcon.appiconset")
                                    Text("Une image 1024 px universelle et son Contents.json, à glisser dans Xcode")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Divider()
                            Text("Enregistré à côté de l'image, dans le dossier « \(ToolNaming.appIconsFolder(item.url)) ».")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .toggleStyle(.checkbox)
                        .frame(maxWidth: 380, alignment: .leading)
                    }
                    .padding(.top, 30)
                    if let problem = item.problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.bottom, 100)
        }
        .disabled(store.isRunning)
        .task(id: PreviewKey(url: item?.url, shaped: options.macOS && options.shape == .continuous)) {
            await renderPreview()
        }
    }

    private struct PreviewKey: Equatable {
        var url: URL?
        var shaped: Bool
    }

    /// The macOS icon as it will look when the shape is on; the plain thumbnail otherwise.
    private func renderPreview() async {
        preview = nil
        guard let url = item?.url, options.macOS, options.shape == .continuous else { return }
        let image = await Task.detached(priority: .userInitiated) { () -> NSImage? in
            guard let loaded = try? ImageToolIO.load(url, maxSide: 1024), let shaped = try? IconMaker.shaped(loaded.image) else { return nil }
            return NSImage(cgImage: shaped, size: NSSize(width: 512, height: 512))
        }.value
        preview = image
    }

    private func sizeWarning(_ item: ToolItem) -> String? {
        guard let s = item.pixelSize else { return nil }
        var lines: [String] = []
        let side = Int(min(s.width, s.height))
        if side < IconSizes.recommendedSource {
            lines.append("L'image fait \(Int(s.width)) × \(Int(s.height)) px : les tailles au-delà de \(side) px seront agrandies, donc moins nettes. Visez 1024 × 1024 px ou plus.")
        }
        if s.width != s.height {
            lines.append("L'image n'est pas carrée : elle est centrée sans être rognée, avec des bords transparents.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// Bottom bar of « Icônes d'app »: no options popover (the formats are in the page).
struct AppIconsBar: View {
    let store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    private var status: String {
        guard let item = store.items.first else { return "Aucune image" }
        return item.pixelSize.map { "1 image · \(Int($0.width)) × \(Int($0.height)) px" } ?? "1 image"
    }

    var body: some View {
        ToolStoreBar(store: store, status: status, verb: "Créer les icônes", verbSymbol: ToolID.appIcons.symbol,
                     optionsSummary: nil) {
            EmptyView()
        } controls: {
            Text(prefs.prefs.tools.appIcons.targetsLabel)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}
