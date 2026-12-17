import SwiftUI
import AppKit
import PDFKit
import ImageIO

// MARK: - Preview of the kept area

/// What a row needs to show its crop: a small upright picture (first page for a PDF), the full size, and the
/// area kept by the current options, in the picture's own proportions (0…1, top-left origin).
struct CropPreview: Equatable {
    var picture: CGImage
    var size: CGSize          // pixels, or points for a PDF page
    var kept: CGRect?         // normalized; nil = the options leave nothing
    var isPDF: Bool

    static func == (a: CropPreview, b: CropPreview) -> Bool {
        a.picture === b.picture && a.size == b.size && a.kept == b.kept && a.isPDF == b.isPDF
    }
}

/// Analyses kept between option changes: the picture, the salient area and the trim boxes of each file.
/// Computed off the main thread, on a picture of at most 512 px.
///
/// Entries are keyed on the file as it is on disk (`FileVersion`: path, date, size), so a file changed since is read
/// again. The cache is bounded (`NSCache`), keeps one version per file, and forgets the files that leave the list.
final class CropAnalysis: @unchecked Sendable {
    static let shared = CropAnalysis()
    static let side = 512

    /// What is known of one version of a file.
    private final class Entry {
        let picture: CGImage
        let size: CGSize
        let isPDF: Bool
        /// The file, when it is an animation: auto-trim and the smart anchor then look at every frame, as the crop does.
        let animation: URL?
        var salient: CGRect??              // nil until computed
        var trims: [Int: CGRect?] = [:]    // by tolerance

        init(picture: CGImage, size: CGSize, isPDF: Bool, animation: URL? = nil) {
            self.picture = picture
            self.size = size
            self.isPDF = isPDF
            self.animation = animation
        }

        /// Picture pixels per pixel of the file.
        var scale: CGFloat { CGFloat(picture.width) / max(1, size.width) }
    }

    private let lock = NSLock()
    private let cache: NSCache<NSString, Entry> = {
        let c = NSCache<NSString, Entry>()
        c.countLimit = 64
        c.totalCostLimit = 64 << 20         // pictures of at most 512 × 512 px: about 1 MB each
        return c
    }()
    /// The key of the version cached for each path, so a newer version replaces it and `forget` finds it.
    private var current: [String: NSString] = [:]

    /// The preview of `url` for options `o`. Slow parts (decode, saliency, trim) are cached per file version.
    func preview(_ url: URL, options o: CropOptions) -> CropPreview? {
        guard let entry = entry(url) else { return nil }
        let picture = entry.picture, size = entry.size, isPDF = entry.isPDF
        let full = CGRect(origin: .zero, size: size)
        let scale = CGFloat(picture.width) / max(1, size.width)
        var kept: CGRect?
        switch o.mode {
        case .aspectRatio:
            if let ratio = o.aspectRatio {
                let s = o.anchor == .smart ? salientRect(entry).map { scaled($0, 1 / scale) } : nil
                kept = CropGeometry.aspect(size, ratio: ratio, anchor: o.anchor, salient: s, integral: !isPDF)
            }
        case .margins:
            let edges = isPDF ? CropEdges(top: CropGeometry.points(mm: o.edges.top), bottom: CropGeometry.points(mm: o.edges.bottom),
                                          left: CropGeometry.points(mm: o.edges.left), right: CropGeometry.points(mm: o.edges.right))
                              : o.edges
            let trimmed = o.autoTrim ? trimRect(entry, fuzz: o.clampedFuzz, pixelsPerUnit: scale)
                .map { scaled($0, 1 / scale) } : nil
            kept = CropGeometry.marginsCrop(size, edges: edges, trimmed: trimmed)
        }
        let normalized = kept.map { k in
            CGRect(x: k.minX / full.width, y: k.minY / full.height, width: k.width / full.width, height: k.height / full.height)
        }
        return CropPreview(picture: picture, size: size, kept: normalized, isPDF: isPDF)
    }

    /// Drops what is known of `url`.
    func forget(_ url: URL) {
        let path = url.standardizedFileURL.path
        lock.withLock {
            if let key = current.removeValue(forKey: path) { cache.removeObject(forKey: key) }
        }
    }

    /// Drops every file but `urls` (the files still in the list).
    func keep(only urls: [URL]) {
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        let gone = lock.withLock { current.keys.filter { !paths.contains($0) } }
        for path in gone { forget(URL(fileURLWithPath: path)) }
    }

    private func entry(_ url: URL) -> Entry? {
        guard let version = FileVersion(url) else { forget(url); return nil }
        let key = version.key as NSString
        if let hit = lock.withLock({ cache.object(forKey: key) }) { return hit }
        var made: Entry?
        if FileDetection.classify(url) == .pdf {
            if let doc = PDFDocument(url: url), !doc.isLocked, let page = doc.page(at: 0) {
                let size = CropGeometry.visualSize(page.bounds(for: .cropBox), rotation: page.rotation)
                let dpi = 72 * CGFloat(Self.side) / max(1, max(size.width, size.height))
                if let img = Cropper.render(page, dpi: dpi) { made = Entry(picture: img, size: size, isPDF: true) }
            }
        } else if let full = ImageToolIO.pixelSize(url), let loaded = try? ImageToolIO.load(url, maxSide: Self.side) {
            let animated = CGImageSourceCreateWithURL(url as CFURL, nil).map { ImageToolIO.frames($0) == .animation } ?? false
            made = Entry(picture: loaded.image, size: full, isPDF: false, animation: animated ? url : nil)
        }
        guard let made else { return nil }
        lock.withLock {
            // One version per file: an older one goes.
            if let old = current[version.path], old != key { cache.removeObject(forKey: old) }
            current[version.path] = key
            cache.setObject(made, forKey: key, cost: made.picture.bytesPerRow * made.picture.height)
        }
        return made
    }

    private func salientRect(_ entry: Entry) -> CGRect? {
        if let s = lock.withLock({ entry.salient }) { return s }
        let s: CGRect?
        if let url = entry.animation, let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            s = Cropper.animationSalientRect(src, url: url).map { scaled($0, entry.scale) }
        } else {
            s = VisionTools.salientRect(entry.picture)
        }
        lock.withLock { entry.salient = .some(s) }
        return s
    }

    /// Trim box in picture pixels. For a PDF, the ink of the picture itself (white paper): close enough for a preview.
    private func trimRect(_ entry: Entry, fuzz: Int, pixelsPerUnit: CGFloat) -> CGRect? {
        if let t = lock.withLock({ entry.trims[fuzz] }) { return t }
        var box: CGRect?
        if let url = entry.animation, let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            box = Cropper.animationTrimBox(src, url: url, fuzz: fuzz).map { scaled($0, entry.scale) }
        } else if let bmp = ImageToolIO.rgba(entry.picture) {
            if entry.isPDF {
                var gray = [UInt8](repeating: 255, count: bmp.width * bmp.height)
                for i in 0..<gray.count {
                    let r = Int(bmp.pixels[i * 4]), g = Int(bmp.pixels[i * 4 + 1]), b = Int(bmp.pixels[i * 4 + 2])
                    gray[i] = UInt8((r * 299 + g * 587 + b * 114) / 1000)
                }
                box = EdgeDetection.inkBox(gray: gray, width: bmp.width, height: bmp.height, fuzz: fuzz)
                    .map { $0.insetBy(dx: -Cropper.inkPadding * pixelsPerUnit, dy: -Cropper.inkPadding * pixelsPerUnit) }
                    .map { $0.intersection(CGRect(x: 0, y: 0, width: bmp.width, height: bmp.height)) }
            } else {
                box = EdgeDetection.contentBox(rgba: bmp.pixels, width: bmp.width, height: bmp.height, fuzz: fuzz)
            }
        }
        lock.withLock { entry.trims[fuzz] = .some(box) }
        return box
    }

    private func scaled(_ r: CGRect, _ s: CGFloat) -> CGRect {
        CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s)
    }
}

/// The picture with the cut-away parts dimmed and the kept area outlined.
struct CropThumbnail: View {
    let preview: CropPreview?
    var side: CGFloat = 64

    var body: some View {
        ZStack {
            if let preview {
                let aspect = preview.size.width / max(1, preview.size.height)
                Image(decorative: preview.picture, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(aspect, contentMode: .fit)
                    .overlay {
                        GeometryReader { geo in
                            let k = preview.kept ?? .zero
                            let r = CGRect(x: k.minX * geo.size.width, y: k.minY * geo.size.height,
                                           width: k.width * geo.size.width, height: k.height * geo.size.height)
                            Path { p in
                                p.addRect(CGRect(origin: .zero, size: geo.size))
                                p.addRect(r)
                            }
                            .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
                            Rectangle()
                                .strokeBorder(.white, lineWidth: 1)
                                .frame(width: r.width, height: r.height)
                                .offset(x: r.minX, y: r.minY)
                                .shadow(color: .black.opacity(0.5), radius: 1)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 2))
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: side, height: side)
    }
}

// MARK: - List

/// The list of « Rogner »: each file with the area that will be kept, and its size before → after.
struct CropList: View {
    @Bindable var store: ToolStore

    var body: some View {
        List(selection: $store.selection) {
            ForEach(store.items) { item in
                CropRow(item: item)
                    .tag(item.id)
                    .contextMenu { ImageRowMenu(store: store, item: item) }
            }
            .onMove { store.move(fromOffsets: $0, toOffset: $1) }
        }
        .listStyle(.inset)
        .alternatingRowBackgrounds()
        .onDeleteCommand { store.remove(store.selection) }
        .animation(.smooth(duration: 0.2), value: store.items.map(\.id))
        // A file that leaves the list leaves the preview cache too (also those removed while another tool was shown).
        .onChange(of: store.items.map(\.url), initial: true) { _, urls in CropAnalysis.shared.keep(only: urls) }
    }
}

struct CropRow: View {
    let item: ToolItem
    @Environment(PreferencesStore.self) private var prefs
    @State private var preview: CropPreview?

    private var options: CropOptions { prefs.prefs.tools.crop }

    var body: some View {
        HStack(spacing: 12) {
            CropThumbnail(preview: preview)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Text(sizeLine).font(.caption).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
            Spacer(minLength: 8)
            ToolItemStatusView(item: item)
        }
        .padding(.vertical, 2)
        .help(item.url.path)
        .task(id: PreviewKey(url: item.url, options: options)) {
            let url = item.url, o = options
            // A short pause so typing a margin does not start one analysis per key.
            try? await Task.sleep(for: .milliseconds(preview == nil ? 0 : 120))
            guard !Task.isCancelled else { return }
            let made = await Task.detached(priority: .utility) { CropAnalysis.shared.preview(url, options: o) }.value
            guard !Task.isCancelled else { return }
            preview = made
        }
    }

    private struct PreviewKey: Equatable {
        var url: URL
        var options: CropOptions
    }

    private var sizeLine: String {
        guard let preview else { return item.size.formattedBytes }
        func dims(_ w: CGFloat, _ h: CGFloat) -> String {
            preview.isPDF
                ? "\(Int(CropGeometry.millimetres(points: w).rounded())) × \(Int(CropGeometry.millimetres(points: h).rounded())) mm"
                : "\(Int(w.rounded())) × \(Int(h.rounded())) px"
        }
        let before = dims(preview.size.width, preview.size.height)
        var line = before
        if let k = preview.kept {
            let after = dims(k.width * preview.size.width, k.height * preview.size.height)
            line += after == before ? " · rien à rogner" : " → \(after)"
        } else {
            line += " · marges trop grandes"
        }
        if let n = item.pageCount, n > 1 { line += " · \(n) pages" }
        return line
    }
}

// MARK: - Bar and options

/// Bottom bar of « Rogner », with its options popover: margins or ratio.
struct CropBar: View {
    let store: ToolStore
    @Environment(PreferencesStore.self) private var prefs

    private var options: CropOptions { prefs.prefs.tools.crop }

    private var status: String {
        let pdfs = store.items.filter { FileDetection.classify($0.url) == .pdf }.count
        let images = store.items.count - pdfs
        var parts: [String] = []
        if images > 0 { parts.append("\(images) image\(images > 1 ? "s" : "")") }
        if pdfs > 0 { parts.append("\(pdfs) PDF") }
        return parts.joined(separator: " · ")
    }

    private var summary: String {
        switch options.mode {
        case .aspectRatio: return "\(options.ratio) · \(options.anchor.label.lowercased())"
        case .margins:
            let e = options.edges
            if e.isZero { return options.autoTrim ? "Bords vides · \(options.clampedFuzz) %" : "Marges" }
            let m = [e.top, e.right, e.bottom, e.left].map { $0.formatted(.number.precision(.fractionLength(0...1))) }
            return "Marges \(m.joined(separator: " "))" + (options.autoTrim ? " + bords vides" : "")
        }
    }

    var body: some View {
        ToolStoreBar(store: store, status: status, verb: "Rogner tout", verbSymbol: ToolID.crop.symbol,
                     optionsSummary: summary) {
            CropOptionsForm()
        }
    }
}

struct CropOptionsForm: View {
    @Environment(PreferencesStore.self) private var prefs
    @State private var ratioText = ""

    private var options: CropOptions { prefs.prefs.tools.crop }

    var body: some View {
        @Bindable var prefs = prefs
        ToolOptionsForm(title: "Rogner") {
            Picker("Mode", selection: $prefs.prefs.tools.crop.mode) {
                ForEach(CropMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch options.mode {
            case .margins: margins
            case .aspectRatio: ratio
            }
            if let problem = options.problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear { ratioText = options.ratio }
    }

    @ViewBuilder private var margins: some View {
        @Bindable var prefs = prefs
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    edgeField("Haut", $prefs.prefs.tools.crop.edges.top)
                    edgeField("Bas", $prefs.prefs.tools.crop.edges.bottom)
                }
                GridRow {
                    edgeField("Gauche", $prefs.prefs.tools.crop.edges.left)
                    edgeField("Droite", $prefs.prefs.tools.crop.edges.right)
                }
            }
            Text("En pixels pour les images, en millimètres pour les pages PDF.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Divider()
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Rogner les bords vides", isOn: $prefs.prefs.tools.crop.autoTrim)
            Text("Retire la bordure unie autour du contenu : la couleur des coins pour une image, le papier blanc pour un PDF. Appliqué après les marges.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if options.autoTrim {
                HStack {
                    Text("Tolérance")
                    Slider(value: Binding(get: { Double(options.fuzz) },
                                          set: { prefs.prefs.tools.crop.fuzz = Int($0.rounded()) }),
                           in: Double(CropOptions.fuzzRange.lowerBound)...Double(CropOptions.fuzzRange.upperBound), step: 1)
                    Text("\(options.clampedFuzz) %").monospacedDigit().frame(width: 40, alignment: .trailing)
                }
                Text("Plus elle est haute, plus les teintes proches du bord sont retirées avec lui.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var ratio: some View {
        @Bindable var prefs = prefs
        VStack(alignment: .leading, spacing: 6) {
            Text("Proportions").font(.subheadline.weight(.medium))
            HStack(spacing: 6) {
                TextField("Proportions", text: $ratioText, prompt: Text("16:9"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(width: 90)
                    .onSubmit(commitRatio)
                    .onChange(of: ratioText) { commitRatio() }
                Button {
                    if let r = options.aspectRatio { setRatio(r.swapped.label) }
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .help("Inverser largeur et hauteur")
                .disabled(options.aspectRatio == nil)
                Menu("Courantes") {
                    ForEach(AspectRatio.common, id: \.label) { r in
                        Button(r.label) { setRatio(r.label) }
                    }
                }
                .fixedSize()
            }
            Text("Chaque fichier est recadré à la plus grande zone de ces proportions.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("Ancrage").font(.subheadline.weight(.medium))
            Picker("Ancrage", selection: $prefs.prefs.tools.crop.anchor) {
                ForEach(CropAnchor.allCases) { a in
                    Label(a.label, systemImage: a.symbol).tag(a)
                }
            }
            .labelsHidden()
            .fixedSize()
            Text(options.anchor == .smart
                 ? "Garde la partie qui attire le regard, repérée sur ce Mac par Vision."
                 : "Haut et Bas servent quand la hauteur est coupée, Gauche et Droite quand c'est la largeur.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func edgeField(_ label: String, _ value: Binding<Double>) -> some View {
        HStack(spacing: 6) {
            Text(label).frame(width: 50, alignment: .leading)
            TextField(label, value: value, format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 70)
        }
    }

    private func setRatio(_ text: String) {
        ratioText = text
        prefs.prefs.tools.crop.ratio = text
    }

    private func commitRatio() {
        let t = ratioText.trimmingCharacters(in: .whitespaces)
        prefs.prefs.tools.crop.ratio = AspectRatio(t)?.label ?? t
    }
}

extension CropAnchor {
    var symbol: String {
        switch self {
        case .center: "plus.viewfinder"
        case .top: "arrow.up.to.line"
        case .bottom: "arrow.down.to.line"
        case .left: "arrow.left.to.line"
        case .right: "arrow.right.to.line"
        case .smart: "eye"
        }
    }
}
