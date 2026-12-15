import SwiftUI
import AppKit
import AVFoundation

// MARK: - List

/// The list of « Diaporama »: images and videos in showing order (drag to reorder). A video can be trimmed.
struct SlideshowList: View {
    @Bindable var store: ToolStore
    @State private var trimming: ToolItem?

    var body: some View {
        List(selection: $store.selection) {
            ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
                SlideshowRow(store: store, item: item, position: index + 1) { trimming = item }
                    .tag(item.id)
                    .contextMenu { menu(for: item) }
            }
            .onMove { store.move(fromOffsets: $0, toOffset: $1) }
        }
        .listStyle(.inset)
        .alternatingRowBackgrounds()
        .onDeleteCommand { store.remove(store.selection) }
        .animation(.smooth(duration: 0.2), value: store.items.map(\.id))
        .sheet(item: $trimming) { SlideshowTrimSheet(item: $0) }
    }

    @ViewBuilder private func menu(for item: ToolItem) -> some View {
        let ids = store.selection.contains(item.id) ? store.selection : [item.id]
        if item.media != nil {
            Button("Découper la vidéo…", systemImage: "timeline.selection") { trimming = item }
                .disabled(store.isRunning)
            if item.trim != nil {
                Button("Toute la vidéo", systemImage: "arrow.left.and.right") { item.trim = nil }
                    .disabled(store.isRunning)
            }
            Divider()
        }
        Button("Afficher dans le Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting(store.items.filter { ids.contains($0.id) }.map(\.url))
        }
        Divider()
        Button(ids.count > 1 ? "Retirer \(ids.count) fichiers" : "Retirer de la liste", systemImage: "minus.circle", role: .destructive) {
            store.remove(ids)
        }
        .disabled(store.isRunning)
    }
}

private struct SlideshowRow: View {
    let store: ToolStore
    let item: ToolItem
    let position: Int
    let onTrim: () -> Void
    @Environment(PreferencesStore.self) private var prefs

    var body: some View {
        HStack(spacing: 12) {
            Text("\(position)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 26, alignment: .trailing)
            Group {
                if let t = item.thumbnail {
                    Image(nsImage: t).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: item.media != nil ? "film" : "photo").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 52, height: 40)
            .overlay(alignment: .bottomTrailing) {
                if item.media != nil {
                    Image(systemName: "video.fill").font(.system(size: 8)).padding(3)
                        .background(.black.opacity(0.55), in: .rect(cornerRadius: 3)).foregroundStyle(.white)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if item.media != nil, item.problem == nil, !store.isRunning, item.status == .pending || item.status == .done {
                Button(action: onTrim) {
                    Label(item.trim == nil ? "Découper" : "Découpé", systemImage: "timeline.selection")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(item.trim == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .help("Choisir la partie de la vidéo à montrer")
            }
            ToolItemStatusView(item: item)
        }
        .padding(.vertical, 3)
        .help(item.url.path)
    }

    private var detail: String {
        var parts: [String] = []
        if let m = item.media {
            parts.append("\(m.width) × \(m.height)")
            if let t = item.trim {
                parts.append("\(MediaFormatting.shortSeconds(t.start)) → \(MediaFormatting.shortSeconds(t.end)) (\(MediaFormatting.shortSeconds(t.duration)))")
            } else {
                parts.append(MediaFormatting.duration(m.pictureDuration))
            }
            if !m.hasAudio { parts.append("sans son") } else if !prefs.prefs.tools.slideshow.keepSound { parts.append("son coupé") }
        } else if let s = item.pixelSize {
            parts.append("\(Int(s.width)) × \(Int(s.height))")
            let secs = prefs.prefs.tools.slideshow.clampedSeconds
            parts.append(secs == secs.rounded() ? "\(Int(secs)) s" : MediaFormatting.shortSeconds(secs))
        }
        parts.append(item.size.formattedBytes)
        return parts.joined(separator: " · ")
    }
}

// MARK: - Trim sheet

/// Chooses the part of a video the slideshow shows: start and end, with the frame at the handle being moved.
struct SlideshowTrimSheet: View {
    let item: ToolItem
    @Environment(\.dismiss) private var dismiss
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var previewAt = 0.0
    @State private var preview: NSImage?

    private var length: Double { max(MediaTrim.minimumLength, item.media?.pictureDuration ?? 0) }
    private var isValid: Bool { end - start >= MediaTrim.minimumLength - 1e-9 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Découper « \(item.name) »").font(.headline).lineLimit(1).truncationMode(.middle)
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black)
                if let preview {
                    Image(nsImage: preview).resizable().aspectRatio(contentMode: .fit)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 440, height: 248)
            .clipShape(.rect(cornerRadius: 10, style: .continuous))

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Début")
                    Slider(value: $start, in: 0...length) { editing in if editing { previewAt = start } }
                        .onChange(of: start) { _, v in
                            if v > end - MediaTrim.minimumLength { end = min(length, v + MediaTrim.minimumLength) }
                            previewAt = v
                        }
                    Text(MediaFormatting.shortSeconds(start)).monospacedDigit().frame(width: 64, alignment: .trailing)
                }
                GridRow {
                    Text("Fin")
                    Slider(value: $end, in: 0...length)
                        .onChange(of: end) { _, v in
                            if v < start + MediaTrim.minimumLength { start = max(0, v - MediaTrim.minimumLength) }
                            previewAt = v
                        }
                    Text(MediaFormatting.shortSeconds(end)).monospacedDigit().frame(width: 64, alignment: .trailing)
                }
            }
            Text(isValid ? "Garde \(MediaFormatting.shortSeconds(end - start)) sur \(MediaFormatting.shortSeconds(length))."
                 : "Gardez au moins 0,1 s.")
                .font(.caption).foregroundStyle(isValid ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))

            HStack {
                Button("Toute la vidéo") { start = 0; end = length }
                Spacer()
                Button("Annuler", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("OK") {
                    let whole = start <= 0.01 && end >= length - 0.01
                    item.trim = whole ? nil : MediaTrim(start: start, end: end)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            start = item.trim?.start ?? 0
            end = item.trim?.end ?? length
            previewAt = start
        }
        .task(id: previewAt) {
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            if let image = await Self.frame(item.url, at: previewAt) { preview = image }
        }
    }

    /// One frame of the video (AVFoundation reads MP4, MOV, M4V; nil for the others).
    static func frame(_ url: URL, at seconds: Double) async -> NSImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 880, height: 496)
        let tolerance = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        guard let (cg, _) = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)) else { return nil }
        return NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
    }
}

// MARK: - Bottom bar

/// Bottom bar of « Diaporama »: frame, timing, look and sound in the options popover.
struct SlideshowBar: View {
    let store: ToolStore
    @Environment(PreferencesStore.self) private var prefs
    @State private var hexDraft = ""

    private var options: SlideshowOptions { prefs.prefs.tools.slideshow }

    private var counts: (images: Int, videos: Int) {
        let videos = store.items.filter { $0.media != nil }.count
        return (store.items.count - videos, videos)
    }

    private var totalLength: Double {
        let images = Double(counts.images) * options.clampedSeconds
        return images + store.items.reduce(0) { $0 + ($1.trim?.duration ?? $1.media?.pictureDuration ?? 0) }
    }

    private var status: String {
        var parts: [String] = []
        if counts.images > 0 { parts.append("\(counts.images) image\(counts.images > 1 ? "s" : "")") }
        if counts.videos > 0 { parts.append("\(counts.videos) vidéo\(counts.videos > 1 ? "s" : "")") }
        parts.append(MediaFormatting.duration(totalLength))
        return parts.joined(separator: " · ")
    }

    /// The frame the current options give with the files listed now.
    private var canvas: CGSize {
        let sizes = store.items.compactMap { i in i.media.map { CGSize(width: $0.width, height: $0.height) } ?? i.pixelSize }
        let ratio = SlideshowGeometry.ratio(options.aspect, customW: options.customAspectWidth, customH: options.customAspectHeight, sizes: sizes)
        let largest = sizes.max { $0.width * $0.height < $1.width * $1.height } ?? CGSize(width: 1920, height: 1080)
        return SlideshowGeometry.canvas(ratio: ratio, resolution: options.resolution, largest: largest, marginPercent: options.marginPercent)
    }

    var body: some View {
        @Bindable var prefs = prefs
        ToolStoreBar(store: store, status: status, verb: "Créer le diaporama", verbSymbol: ToolID.slideshow.symbol,
                     optionsSummary: options.summary) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Diaporama").font(.headline)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        label("Chaque image")
                        HStack(spacing: 6) {
                            TextField("Secondes", value: $prefs.prefs.tools.slideshow.secondsPerImage,
                                      format: .number.precision(.fractionLength(0...1)))
                                .textFieldStyle(.roundedBorder).frame(width: 56)
                            Stepper("Secondes", value: $prefs.prefs.tools.slideshow.secondsPerImage, in: SlideshowOptions.secondsRange, step: 0.5)
                                .labelsHidden()
                            Text("s").foregroundStyle(.secondary)
                        }
                    }
                    GridRow {
                        label("Format")
                        HStack(spacing: 6) {
                            Picker("Format", selection: $prefs.prefs.tools.slideshow.aspect) {
                                ForEach(SlideshowAspect.allCases.filter { $0 != .auto }) { Text($0.label).tag($0) }
                                Divider()
                                Text(SlideshowAspect.auto.label).tag(SlideshowAspect.auto)
                            }
                            .labelsHidden()
                            .fixedSize()
                            if options.aspect == .custom {
                                TextField("L", value: $prefs.prefs.tools.slideshow.customAspectWidth, format: .number)
                                    .textFieldStyle(.roundedBorder).frame(width: 40)
                                Text(":")
                                TextField("H", value: $prefs.prefs.tools.slideshow.customAspectHeight, format: .number)
                                    .textFieldStyle(.roundedBorder).frame(width: 40)
                            }
                        }
                    }
                    GridRow {
                        label("Définition")
                        Picker("Définition", selection: $prefs.prefs.tools.slideshow.resolution) {
                            ForEach(SlideshowResolution.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    GridRow {
                        label("Cadrage")
                        Picker("Cadrage", selection: $prefs.prefs.tools.slideshow.fit) {
                            ForEach(SlideshowFit.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    GridRow {
                        label("Marge")
                        percentSlider($prefs.prefs.tools.slideshow.marginPercent, range: SlideshowGeometry.marginRange)
                    }
                    GridRow {
                        label("Coins")
                        percentSlider($prefs.prefs.tools.slideshow.cornerRadiusPercent, range: SlideshowGeometry.cornerRange)
                            .disabled(options.device != .none)
                            .help(options.device != .none ? "L'écran du téléphone a ses propres coins." : "")
                    }
                    GridRow {
                        label("Appareil")
                        HStack(spacing: 8) {
                            Picker("Appareil", selection: $prefs.prefs.tools.slideshow.device) {
                                ForEach(SlideshowDevice.allCases) { Text($0.label).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            if options.device == .phone {
                                Picker("Finition", selection: $prefs.prefs.tools.slideshow.deviceFinish) {
                                    ForEach(SlideshowDeviceFinish.allCases) { Text($0.label).tag($0) }
                                }
                                .labelsHidden()
                                .fixedSize()
                                Picker("Caméra", selection: $prefs.prefs.tools.slideshow.phoneStyle) {
                                    ForEach(SlideshowPhoneStyle.allCases) { Text($0.label).tag($0) }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .fixedSize()
                                .help("Forme de la caméra en haut de l'écran")
                            }
                        }
                    }
                    GridRow {
                        label("Fond")
                        HStack(spacing: 8) {
                            ColorPicker("Fond", selection: colorBinding, supportsOpacity: false).labelsHidden()
                            TextField("#000000", text: $hexDraft)
                                .textFieldStyle(.roundedBorder).frame(width: 84)
                                .font(.callout.monospaced())
                                .onSubmit(commitHex)
                            if HexColor.parse(hexDraft) == nil {
                                Text("#RRGGBB").font(.caption).foregroundStyle(.red)
                            }
                        }
                    }
                    GridRow {
                        label("Codec")
                        Picker("Codec", selection: $prefs.prefs.tools.slideshow.codec) {
                            ForEach(SlideshowCodec.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                Toggle("Garder le son des vidéos", isOn: $prefs.prefs.tools.slideshow.keepSound)
                Text(options.device == .phone
                     ? "Chaque image s'affiche sur l'écran d'un téléphone, couché pour une image en largeur. Ajuster montre toute l'image (bandes noires sur l'écran) ; Remplir la recadre pour couvrir l'écran."
                     : "Ajuster montre toute l'image sur le fond ; Remplir la recadre pour couvrir le cadre. Une marge de 10 % laisse l'image à 80 % du cadre. Les coins se mesurent sur le petit côté de chaque image (50 % : une pilule).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ToolOptionField(label: "Nom du film",
                                placeholder: store.items.first.map { "\(ToolNaming.slideshow(first: $0.url)).mp4" } ?? "(diaporama).mp4",
                                text: $prefs.prefs.tools.slideshow.outputName,
                                help: "Enregistré à côté du premier fichier. Vide : nom automatique.")
                Text("MP4 \(Int(canvas.width)) × \(Int(canvas.height)) · \(SlideshowGeometry.frameRate) im/s · \(MediaFormatting.duration(totalLength))")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            .padding(18)
            .frame(width: 380)
            .onAppear { hexDraft = HexColor.normalized(options.backgroundHex) ?? "#000000" }
            .onChange(of: options.backgroundHex) { _, v in
                if HexColor.normalized(hexDraft) != HexColor.normalized(v) { hexDraft = HexColor.normalized(v) ?? v }
            }
            .onDisappear(perform: commitHex)
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.medium)).gridColumnAlignment(.trailing)
    }

    private func percentSlider(_ value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 8) {
            Slider(value: value, in: range, step: 1).frame(width: 170)
            Text("\(Int(value.wrappedValue.rounded())) %").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
        }
    }

    private func commitHex() {
        if let hex = HexColor.normalized(hexDraft), hex != options.backgroundHex { prefs.prefs.tools.slideshow.backgroundHex = hex }
    }

    private var colorBinding: Binding<Color> {
        Binding(get: {
            let c = HexColor.parse(options.backgroundHex) ?? (0, 0, 0)
            return Color(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
        }, set: { color in
            guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return }
            let hex = String(format: "#%02X%02X%02X", Int((ns.redComponent * 255).rounded()), Int((ns.greenComponent * 255).rounded()),
                             Int((ns.blueComponent * 255).rounded()))
            if hex != options.backgroundHex { prefs.prefs.tools.slideshow.backgroundHex = hex }
            hexDraft = hex
        })
    }
}
