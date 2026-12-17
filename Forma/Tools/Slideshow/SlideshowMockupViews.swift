import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ImageIO

// Diaporama 4b in the window: the « Appareil » menu (none, drawn phone, mockup picture, choose a mockup…), what was
// found in the mockup, and the sheet that sets its screen by hand.

/// What the window knows of the chosen mockup: read in the background when the choice changes.
@MainActor @Observable
final class MockupInspector {
    static let shared = MockupInspector()

    enum State: Equatable {
        case reading
        case found(screen: MockupScreen, width: Int, height: Int, detected: Bool)
        case failed(String)
    }

    /// For which mockup and screen `state` was read.
    private(set) var key: String?
    private(set) var state: State = .reading

    /// The device is part of the key: choosing « Maquette » again in the menu (same file, same screen) starts the
    /// reading that was skipped while the device was something else.
    static func key(_ o: SlideshowOptions) -> String {
        let s = o.mockupScreen.map { "\($0.x),\($0.y),\($0.width),\($0.height),\($0.cornerRadius)" } ?? "auto"
        return "\(o.device.rawValue)|\(o.mockupPath)|\(s)"
    }

    /// The state for these options, or nil while it has not been read for them.
    func state(for o: SlideshowOptions) -> State? { key == Self.key(o) ? state : nil }

    func refresh(_ o: SlideshowOptions, force: Bool = false) {
        let k = Self.key(o)
        guard o.device == .mockup, !o.mockupPath.isEmpty, force || k != key else { return }
        key = k
        state = .reading
        let path = o.mockupPath, manual = o.mockupScreen
        Task.detached(priority: .userInitiated) {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let result: State
            if !FileManager.default.fileExists(atPath: url.path) {
                result = .failed("La maquette « \(url.lastPathComponent) » est introuvable. Choisissez-la de nouveau.")
            } else {
                do {
                    let m = try MockupLibrary.load(url, manualScreen: manual)
                    result = .found(screen: m.screen, width: m.width, height: m.height, detected: m.detected)
                } catch {
                    result = .failed(error.localizedDescription)
                }
            }
            await MainActor.run {
                if self.key == k { self.state = result }
            }
        }
    }

    /// Why the slideshow cannot run with these options, or nil.
    func blocker(_ o: SlideshowOptions) -> String? {
        guard o.device == .mockup else { return nil }
        if o.mockupPath.isEmpty { return "Choisissez l'image de la maquette (Options › Appareil)" }
        switch state(for: o) {
        case nil, .reading?: return "Lecture de la maquette…"
        case .failed?: return "Écran de la maquette introuvable : réglez-le dans les options"
        case .found?: return nil
        }
    }
}

/// The « Appareil » row of the options popover: the menu, then for a mockup what was found and the buttons.
struct SlideshowDeviceControls: View {
    /// Opens the sheet that sets the mockup's screen by hand (the popover closes first).
    let onAdjust: () -> Void
    @Environment(PreferencesStore.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    private var inspector: MockupInspector { MockupInspector.shared }

    private enum Choice: Hashable { case none, phone, mockup, choose }

    private var options: SlideshowOptions { prefs.prefs.tools.slideshow }

    private var choice: Binding<Choice> {
        Binding(get: {
            switch options.device {
            case .none: .none
            case .phone: .phone
            case .mockup: options.mockupPath.isEmpty ? .none : .mockup
            }
        }, set: { new in
            switch new {
            case .none: prefs.prefs.tools.slideshow.device = .none
            case .phone: prefs.prefs.tools.slideshow.device = .phone
            case .mockup: prefs.prefs.tools.slideshow.device = .mockup
            case .choose: DispatchQueue.main.async { chooseMockup() }
            }
        })
    }

    var body: some View {
        @Bindable var prefs = prefs
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker("Appareil", selection: choice) {
                    Text("Aucun").tag(Choice.none)
                    Text("Téléphone").tag(Choice.phone)
                    if !options.mockupPath.isEmpty {
                        Text("Maquette : \(URL(fileURLWithPath: options.mockupPath).lastPathComponent)").tag(Choice.mockup)
                    }
                    Divider()
                    Text("Choisir une maquette…").tag(Choice.choose)
                }
                .labelsHidden()
                .fixedSize()
                .help("Montre chaque image dans un téléphone dessiné, ou dans l'écran d'une maquette d'appareil (image PNG)")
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
            if options.device == .mockup, !options.mockupPath.isEmpty {
                mockupStatus
            }
        }
        .task(id: MockupInspector.key(options)) { inspector.refresh(options) }
    }

    @ViewBuilder private var mockupStatus: some View {
        let manual = options.mockupScreen != nil
        switch inspector.state(for: options) {
        case nil, .reading?:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Recherche de l'écran…").font(.caption).foregroundStyle(.secondary)
            }
        case .found(let screen, _, _, let detected)?:
            Label {
                Text(detected ? "Écran trouvé : \(screen.label)" : "Écran réglé à la main : \(screen.label)")
            } icon: {
                Image(systemName: detected ? "checkmark.circle.fill" : "hand.point.up.left.fill").foregroundStyle(.green)
            }
            .font(.caption)
            buttons(manual: manual)
        case .failed(let message)?:
            Label {
                Text(message).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.caption)
            .foregroundStyle(.red)
            buttons(manual: manual)
        }
    }

    private func buttons(manual: Bool) -> some View {
        HStack(spacing: 12) {
            Button("Régler l'écran…") {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { onAdjust() }
            }
            .help("Tracer à la main la zone de l'écran sur la maquette")
            if manual {
                Button("Détection automatique") { prefs.prefs.tools.slideshow.mockupScreen = nil }
                    .help("Oublier l'écran réglé à la main et le chercher dans l'image")
            }
        }
        .buttonStyle(.link)
        .font(.caption.weight(.medium))
    }

    private func chooseMockup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "Choisir une maquette"
        panel.message = "Choisissez l'image d'un appareil dont l'écran est transparent ou d'une seule couleur (PNG de préférence)."
        panel.prompt = "Choisir"
        if !options.mockupPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: options.mockupPath).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var o = prefs.prefs.tools.slideshow
        if o.mockupPath != url.path { o.mockupScreen = nil }
        o.mockupPath = url.path
        o.device = .mockup
        prefs.prefs.tools.slideshow = o
        MockupInspector.shared.refresh(o, force: true)
    }
}

// MARK: - Manual screen

/// Sets the screen of the mockup by hand: drag a rectangle on the picture, or type it in pixels.
struct MockupScreenSheet: View {
    @Environment(PreferencesStore.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    @State private var preview: NSImage?
    @State private var pixelSize = CGSize.zero
    @State private var x = 0
    @State private var y = 0
    @State private var width = 0
    @State private var height = 0
    @State private var radius = 0
    @State private var dragStart: CGPoint?

    private var path: String { prefs.prefs.tools.slideshow.mockupPath }
    private static let box = CGSize(width: 380, height: 420)

    private var rect: MockupScreen? {
        MockupScreen(x: x, y: y, width: width, height: height, cornerRadius: Double(radius))
            .clamped(toWidth: Int(pixelSize.width), height: Int(pixelSize.height))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Écran de « \(URL(fileURLWithPath: path).lastPathComponent) »").font(.headline).lineLimit(1).truncationMode(.middle)
            Text("Tracez la zone de l'écran sur l'image, ou saisissez-la en pixels. Les images du diaporama s'y afficheront, sous la maquette.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            canvas
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    field("X", $x)
                    field("Y", $y)
                    field("Coins", $radius)
                }
                GridRow {
                    field("Largeur", $width)
                    field("Hauteur", $height)
                    Text(pixelSize == .zero ? "" : "Maquette : \(Int(pixelSize.width)) × \(Int(pixelSize.height)) px")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Détection automatique") {
                    prefs.prefs.tools.slideshow.mockupScreen = nil
                    dismiss()
                }
                .help("Oublier ce réglage et chercher l'écran dans l'image")
                Spacer()
                Button("Annuler", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("OK") {
                    prefs.prefs.tools.slideshow.mockupScreen = rect
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(rect == nil)
            }
        }
        .padding(20)
        .frame(width: Self.box.width + 40)
        .task(id: path) { await load() }
    }

    private var canvas: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.5))
            if let preview, pixelSize.width > 0 {
                let scale = min(Self.box.width / pixelSize.width, Self.box.height / pixelSize.height)
                let shown = CGSize(width: pixelSize.width * scale, height: pixelSize.height * scale)
                ZStack(alignment: .topLeading) {
                    Image(nsImage: preview).resizable().interpolation(.high).frame(width: shown.width, height: shown.height)
                    if let r = rect {
                        RoundedRectangle(cornerRadius: r.cornerRadius * scale, style: .circular)
                            .fill(Color.accentColor.opacity(0.25))
                            .overlay(RoundedRectangle(cornerRadius: r.cornerRadius * scale, style: .circular)
                                .strokeBorder(Color.accentColor, lineWidth: 2))
                            .frame(width: Double(r.width) * scale, height: Double(r.height) * scale)
                            .offset(x: Double(r.x) * scale, y: Double(r.y) * scale)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: shown.width, height: shown.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { g in
                    let start = dragStart ?? g.startLocation
                    dragStart = start
                    let p0 = CGPoint(x: start.x / scale, y: start.y / scale), p1 = CGPoint(x: g.location.x / scale, y: g.location.y / scale)
                    let maxW = pixelSize.width, maxH = pixelSize.height
                    let x0 = min(max(0, min(p0.x, p1.x)), maxW), y0 = min(max(0, min(p0.y, p1.y)), maxH)
                    let x1 = min(max(0, max(p0.x, p1.x)), maxW), y1 = min(max(0, max(p0.y, p1.y)), maxH)
                    x = Int(x0.rounded()); y = Int(y0.rounded())
                    width = Int((x1 - x0).rounded()); height = Int((y1 - y0).rounded())
                }.onEnded { _ in dragStart = nil })
                .help("Glissez pour tracer la zone de l'écran")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: Self.box.width, height: Self.box.height)
    }

    private func field(_ label: String, _ value: Binding<Int>) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
            TextField(label, value: value, format: .number).textFieldStyle(.roundedBorder).frame(width: 64).labelsHidden()
            Text("px").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// A preview of the mockup, and the screen to start from: the one set by hand, or the one found, or the middle.
    private func load() async {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let manual = prefs.prefs.tools.slideshow.mockupScreen
        let read = await Task.detached(priority: .userInitiated) { () -> (NSImage?, CGSize, MockupScreen?) in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return (nil, .zero, nil) }
            let o = props[kCGImagePropertyOrientation] as? Int ?? 1
            let size = o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: 900]
            let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary).map { NSImage(cgImage: $0, size: .zero) }
            let found = manual ?? (try? MockupLibrary.load(url, manualScreen: nil))?.screen
            return (thumb, size, found)
        }.value
        preview = read.0
        pixelSize = read.1
        let start = read.2 ?? MockupScreen(x: Int(read.1.width * 0.2), y: Int(read.1.height * 0.2),
                                           width: Int(read.1.width * 0.6), height: Int(read.1.height * 0.6), cornerRadius: 0)
        x = start.x; y = start.y; width = start.width; height = start.height; radius = Int(start.cornerRadius.rounded())
    }
}
