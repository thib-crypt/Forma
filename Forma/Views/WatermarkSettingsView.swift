import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Settings › Filigrane: a library of named watermarks, and the one the images get.
struct WatermarkSettingsView: View {
    @Environment(PreferencesStore.self) private var store
    @State private var selectedID: UUID?
    @State private var confirmRemove: WatermarkPreset?

    private var library: [WatermarkPreset] { store.prefs.processing.watermarks }

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle(isOn: $store.prefs.processing.image.watermark.enabled) {
                    Text("Ajouter un filigrane aux images")
                    Text("Appliqué en convertissant et en compressant, après le redimensionnement.")
                }
                .disabled(library.isEmpty)
                if !library.isEmpty {
                    Picker("Filigrane appliqué", selection: Binding(
                        get: { store.prefs.processing.activeWatermark?.id ?? store.prefs.processing.image.watermark.activeID ?? library[0].id },
                        set: { store.prefs.processing.image.watermark.activeID = $0 })) {
                        ForEach(library) { Text($0.name).tag($0.id) }
                    }
                }
            }

            Section {
                if library.isEmpty {
                    ContentUnavailableView {
                        Label("Aucun filigrane", systemImage: "signature")
                    } description: {
                        Text("Ajoutez une image, de préférence un PNG transparent.")
                    }
                }
                ForEach(library) { p in
                    WatermarkRow(preset: p, selected: selectedID == p.id,
                                 active: store.prefs.processing.activeWatermark?.id == p.id)
                        .contentShape(Rectangle())
                        .onTapGesture { selectedID = selectedID == p.id ? nil : p.id }
                }
                Button("Ajouter un filigrane…", systemImage: "plus") { add() }
            } header: {
                Text("Bibliothèque")
            }

            if let id = selectedID, let i = library.firstIndex(where: { $0.id == id }) {
                WatermarkEditor(preset: $store.prefs.processing.watermarks[i],
                                otherNames: library.filter { $0.id != id }.map(\.name)) {
                    confirmRemove = library[i]
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Supprimer « \(confirmRemove?.name ?? "") » ?", isPresented: Binding(
            get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }), titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) { if let p = confirmRemove { remove(p) } }
        } message: {
            Text("Le filigrane et l'image que Forma a importée pour lui sont supprimés.")
        }
    }

    private func add() {
        guard let url = WatermarkLibrary.chooseImage() else { return }
        guard let path = WatermarkLibrary.importImage(url) else {
            Toast.show("Impossible d'importer cette image", symbol: "exclamationmark.triangle"); return
        }
        var name = url.deletingPathExtension().lastPathComponent
        let names = Set(library.map(\.name))
        if names.contains(name) {
            var n = 2
            while names.contains("\(name) \(n)") { n += 1 }
            name = "\(name) \(n)"
        }
        let preset = WatermarkPreset(name: name, imagePath: path)
        var prefs = store.prefs
        prefs.processing.watermarks.append(preset)
        if prefs.processing.watermarks.count == 1 {
            prefs.processing.image.watermark.activeID = preset.id
            prefs.processing.image.watermark.enabled = true
        }
        store.prefs = prefs
        selectedID = preset.id
    }

    private func remove(_ p: WatermarkPreset) {
        var prefs = store.prefs
        prefs.processing.watermarks.removeAll { $0.id == p.id }
        if prefs.processing.image.watermark.activeID == p.id { prefs.processing.image.watermark.activeID = prefs.processing.watermarks.first?.id }
        if prefs.processing.watermarks.isEmpty { prefs.processing.image.watermark.enabled = false }
        store.prefs = prefs
        WatermarkLibrary.deleteImportedImage(p.imagePath)
        selectedID = nil
        confirmRemove = nil
    }
}

private struct WatermarkRow: View {
    let preset: WatermarkPreset
    let selected: Bool
    let active: Bool

    var body: some View {
        HStack(spacing: 10) {
            WatermarkThumbnail(path: preset.imagePath)
                .frame(width: 40, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(preset.name).fontWeight(.medium)
                    if active {
                        Text("Appliqué").font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.15), in: .capsule)
                            .foregroundStyle(.tint)
                    }
                }
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: selected ? "chevron.up" : "chevron.down").foregroundStyle(.tertiary)
        }
    }

    private var summary: String {
        var parts = [preset.tiled ? "Mosaïque" : preset.anchor.label, "opacité \(Int((preset.opacity * 100).rounded())) %"]
        if let s = preset.scale { parts.append("\(Int((s * 100).rounded())) % \(preset.scaleBase.label)") }
        else { parts.append("taille d'origine") }
        if !FileManager.default.fileExists(atPath: preset.imagePath) { parts.append("image introuvable") }
        return parts.joined(separator: " · ")
    }
}

private struct WatermarkThumbnail: View {
    let path: String
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5).fill(.quaternary.opacity(0.6))
            if let img = NSImage(contentsOfFile: path) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).padding(3)
            } else {
                Image(systemName: "questionmark").foregroundStyle(.secondary)
            }
        }
    }
}

/// Editor of one watermark: name, image, anchor grid, margins, opacity, size, preview.
private struct WatermarkEditor: View {
    @Binding var preset: WatermarkPreset
    let otherNames: [String]
    let onRemove: () -> Void

    var body: some View {
        Section {
            TextField("Nom", text: $preset.name)
            if otherNames.contains(preset.name) {
                Text("Un autre filigrane porte déjà ce nom.").font(.caption).foregroundStyle(.orange)
            }
            LabeledContent("Image") {
                HStack {
                    Text(URL(fileURLWithPath: preset.imagePath).lastPathComponent)
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("Changer…") {
                        guard let url = WatermarkLibrary.chooseImage(), let path = WatermarkLibrary.importImage(url) else { return }
                        let old = preset.imagePath
                        preset.imagePath = path
                        WatermarkLibrary.deleteImportedImage(old)
                    }
                }
            }
            LabeledContent("Position") {
                HStack(alignment: .top, spacing: 16) {
                    WatermarkAnchorGrid(selection: $preset.anchor).disabled(preset.tiled).opacity(preset.tiled ? 0.4 : 1)
                    Toggle("Mosaïque", isOn: $preset.tiled).toggleStyle(.checkbox)
                }
            }
            LabeledContent("Marges") {
                HStack(spacing: 6) {
                    Text("X")
                    TextField("X", value: $preset.marginX, format: .number.precision(.fractionLength(0...1))).frame(width: 56)
                    Text("Y")
                    TextField("Y", value: $preset.marginY, format: .number.precision(.fractionLength(0...1))).frame(width: 56)
                    Picker("", selection: $preset.marginUnit) {
                        ForEach(WatermarkMarginUnit.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            LabeledContent("Opacité : \(Int((preset.opacity * 100).rounded())) %") {
                Slider(value: $preset.opacity, in: 0.05...1)
            }
            Toggle(isOn: Binding(get: { preset.scale != nil }, set: { preset.scale = $0 ? 0.12 : nil })) {
                Text("Taille proportionnelle à l'image")
                Text("Le filigrane garde la même part de chaque image. Sinon, il garde sa taille en pixels.")
            }
            if let scale = preset.scale {
                LabeledContent("Taille : \(Int((scale * 100).rounded())) %") {
                    HStack {
                        Slider(value: Binding(get: { scale }, set: { preset.scale = $0 }), in: 0.02...0.8)
                        Picker("", selection: $preset.scaleBase) {
                            ForEach(WatermarkScaleBase.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
            }
            Toggle("Appliquer aussi aux vidéos", isOn: $preset.applyToVideos)
            WatermarkPreview(preset: preset)
                .frame(height: 170)
            Button("Supprimer ce filigrane…", role: .destructive, action: onRemove)
        } header: {
            Text(preset.name.isEmpty ? "Filigrane" : preset.name)
        }
    }
}

/// 3 × 3 buttons, one per anchor.
private struct WatermarkAnchorGrid: View {
    @Binding var selection: WatermarkAnchor
    var body: some View {
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { column in
                        let anchor = WatermarkAnchor.allCases[row * 3 + column]
                        Button { selection = anchor } label: {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(selection == anchor ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary))
                                .frame(width: 18, height: 14)
                        }
                        .buttonStyle(.plain)
                        .help(anchor.label)
                        .accessibilityLabel(anchor.label)
                        .accessibilityAddTraits(selection == anchor ? .isSelected : [])
                    }
                }
            }
        }
    }
}

/// Where the watermark lands on a 1600 × 1000 picture, drawn to scale.
private struct WatermarkPreview: View {
    let preset: WatermarkPreset
    private let imageW = 1600.0, imageH = 1000.0

    var body: some View {
        GeometryReader { geo in
            let k = min(geo.size.width / imageW, geo.size.height / imageH)
            let w = imageW * k, h = imageH * k
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [.blue.opacity(0.35), .teal.opacity(0.3)], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let img = NSImage(contentsOfFile: preset.imagePath), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let mw = Double(cg.width), mh = Double(cg.height)
                    if preset.tiled {
                        let (dw, dh) = preset.drawSize(imageW: imageW, imageH: imageH, markW: mw, markH: mh)
                        let (mx, my) = preset.margins(imageW: imageW, imageH: imageH)
                        Canvas { ctx, _ in
                            var y = my
                            while y < imageH {
                                var x = mx
                                while x < imageW {
                                    ctx.opacity = preset.opacity
                                    ctx.draw(Image(nsImage: img), in: CGRect(x: x * k, y: y * k, width: dw * k, height: dh * k))
                                    x += dw * 2
                                }
                                y += dh * 2.5
                            }
                        }
                    } else if let f = preset.frame(imageW: imageW, imageH: imageH, markW: mw, markH: mh) {
                        Image(nsImage: img).resizable()
                            .frame(width: f.w * k, height: f.h * k)
                            .opacity(preset.opacity)
                            .offset(x: f.x * k, y: f.y * k)
                    }
                }
            }
            .frame(width: w, height: h)
            .clipShape(.rect(cornerRadius: 6))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityLabel("Aperçu de la position du filigrane")
    }
}

/// The images of the watermark library: Forma keeps its own copy, so moving the original breaks nothing.
enum WatermarkLibrary {
    static var folder: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Forma/Watermarks", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @MainActor static func chooseImage() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .svg, .webP]
        panel.message = "Choisissez l'image du filigrane (PNG, JPEG, TIFF, HEIC, SVG ou WebP ; un PNG transparent de préférence)"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Copies the picture into the library folder; returns the copy's path.
    static func importImage(_ url: URL) -> String? {
        let dest = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension.lowercased())
        do { try FileManager.default.copyItem(at: url, to: dest) } catch { return nil }
        return dest.path
    }

    /// Removes a copy made by `importImage` (pictures elsewhere, such as migrated ones, are left alone).
    static func deleteImportedImage(_ path: String) {
        guard URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(atPath: path)
    }
}
