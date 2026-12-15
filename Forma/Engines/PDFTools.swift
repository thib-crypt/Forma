import Foundation
import PDFKit
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

// The four PDF tools: combine, split, organize, images → PDF.
//
// Pages are copied with PDFKit, never rasterized: text, fonts and vector content stay as they are. Links between pages
// and bookmarks (the outline) are rebuilt so they point into the new document; a link or a bookmark whose page is not
// in the result is dropped. Images go through a CGPDFContext with their JPEG data passed through as is.
//
// Only Foundation, PDFKit, CoreGraphics and ImageIO here (plus Forma/Shared for the option types), so the engine can be
// compiled on its own with swiftc to measure it.

enum PDFToolError: LocalizedError, Equatable {
    case unreadable(String)
    case locked(String)
    case noPages(String)
    case nothingToMerge
    case keepOnePage
    case pageCopyFailed(String)
    case unreadableImage(String)
    case nothingToCreate
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): "« \(name) » n'est pas un PDF lisible."
        case .locked(let name): "« \(name) » est protégé par un mot de passe. Déverrouillez-le d'abord (Aperçu › Exporter sans mot de passe)."
        case .noPages(let name): "« \(name) » n'a aucune page."
        case .nothingToMerge: "Il faut au moins deux PDF pour les combiner."
        case .keepOnePage: "Gardez au moins une page."
        case .pageCopyFailed(let name): "Impossible de copier les pages de « \(name) »."
        case .unreadableImage(let name): "« \(name) » n'est pas une image lisible."
        case .nothingToCreate: "Aucune image à mettre dans le PDF."
        case .writeFailed(let path): "Impossible d'écrire « \((path as NSString).lastPathComponent) »."
        }
    }
}

enum PDFTools {
    typealias Progress = (Double) -> Void

    // MARK: Reading

    enum Probe: Equatable {
        case pages(Int)
        case locked
        case unreadable
    }

    /// What a file holds, for the list rows (page count, or why the tool will refuse it).
    static func probe(_ url: URL) -> Probe {
        guard let doc = PDFDocument(url: url) else { return .unreadable }
        if doc.isLocked { return .locked }
        return .pages(doc.pageCount)
    }

    /// Opens a PDF for a tool. Locked and empty documents are refused with a message that names the file.
    static func open(_ url: URL) throws -> PDFDocument {
        let name = url.lastPathComponent
        guard let doc = PDFDocument(url: url) else { throw PDFToolError.unreadable(name) }
        if doc.isLocked { throw PDFToolError.locked(name) }
        guard doc.pageCount > 0 else { throw PDFToolError.noPages(name) }
        return doc
    }

    // MARK: The four tools

    /// Combines PDFs in the order given. Each file gets a bookmark (its name) holding its own bookmarks.
    @discardableResult
    static func combine(_ inputs: [URL], to output: URL, progress: Progress = { _ in }) throws -> Int {
        guard inputs.count >= 2 else { throw PDFToolError.nothingToMerge }
        let docs = try inputs.map(open)
        var picks: [Pick] = []
        for (s, doc) in docs.enumerated() {
            picks += (0..<doc.pageCount).map { Pick(source: s, index: $0, rotation: 0) }
        }
        let titles = inputs.map { $0.deletingPathExtension().lastPathComponent }
        let doc = try assemble(docs, picks: picks, names: inputs.map(\.lastPathComponent), outline: .perSource(titles)) {
            progress($0 * 0.6)
        }
        try write(doc, to: output)
        progress(1)
        return doc.pageCount
    }

    /// Writes one PDF per range (`outputs[i]` gets `ranges[i]`). Ranges are spread over a few workers, each with its
    /// own copy of the document (a PDFDocument is not shared between threads).
    /// `shouldStop` is polled between files: the workers run outside the calling task and cannot see its cancellation.
    static func split(_ input: URL, ranges: [PageRange], to outputs: [URL], progress: Progress = { _ in },
                      shouldStop: @escaping () -> Bool = { false }) throws {
        precondition(ranges.count == outputs.count)
        let name = input.lastPathComponent
        let first = try open(input)
        guard !ranges.isEmpty else { throw PDFToolError.noPages(name) }
        let data = try? Data(contentsOf: input, options: .mappedIfSafe)
        let workers = min(ranges.count, max(1, min(6, ProcessInfo.processInfo.activeProcessorCount / 2)))
        let failures = ParallelBox<Error>(count: workers)
        let counter = ParallelCounter()
        DispatchQueue.concurrentPerform(iterations: workers) { w in
            do {
                let source = w == 0 ? first : try (data.flatMap(PDFDocument.init(data:)) ?? open(input))
                for i in stride(from: w, to: ranges.count, by: workers) {
                    if counter.cancelled || shouldStop() { counter.cancel(); return }
                    let picks = ranges[i].indices.filter { $0 < source.pageCount }.map { Pick(source: 0, index: $0, rotation: 0) }
                    let doc = try assemble([source], picks: picks, names: [name], outline: .keep)
                    try write(doc, to: outputs[i])
                    progress(Double(counter.increment()) / Double(ranges.count))
                }
            } catch {
                failures.set(w, error)
                counter.cancel()
            }
        }
        if let error = failures.values.compactMap({ $0 }).first { throw error }
        if counter.cancelled { throw CancellationError() }
    }

    /// Writes the pages of `input` in the order given, turned as asked. An empty list keeps the document as it is.
    @discardableResult
    static func organize(_ input: URL, pages: [PDFPageSpec], to output: URL, progress: Progress = { _ in }) throws -> Int {
        let source = try open(input)
        let specs = pages.isEmpty ? (0..<source.pageCount).map { PDFPageSpec(index: $0) } : pages
        let picks = specs.filter { $0.index >= 0 && $0.index < source.pageCount }
            .map { Pick(source: 0, index: $0.index, rotation: $0.rotation) }
        guard !picks.isEmpty else { throw PDFToolError.keepOnePage }
        if picks.map(\.index) == Array(0..<source.pageCount) {
            // Same pages in the same order (at most turned): edit in place, PDFKit then writes much faster.
            for pick in picks where pick.rotation % 360 != 0 {
                if let page = source.page(at: pick.index) { page.rotation = ((page.rotation + pick.rotation) % 360 + 360) % 360 }
            }
            copyAttributes(from: source, to: source)
            try write(source, to: output)
            progress(1)
            return source.pageCount
        }
        let doc = try assemble([source], picks: picks, names: [input.lastPathComponent], outline: .keep) { progress($0 * 0.6) }
        try write(doc, to: output)
        progress(1)
        return doc.pageCount
    }

    /// One page per image, in the order given. JPEG data at the chosen quality is embedded as is (no second encode).
    static func imagesToPDF(_ images: [URL], options: ImagesToPDFOptions, to output: URL, progress: Progress = { _ in }) throws {
        guard !images.isEmpty else { throw PDFToolError.nothingToCreate }
        var info: [CFString: Any] = [kCGPDFContextCreator: "Forma"]
        if !options.password.isEmpty {
            info[kCGPDFContextUserPassword] = options.password
            info[kCGPDFContextOwnerPassword] = options.password
        }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(output as CFURL, mediaBox: &box, info as CFDictionary) else {
            throw PDFToolError.writeFailed(output.path)
        }
        var closed = false
        defer { if !closed { ctx.closePDF() } }
        let quality = Double(options.clampedQuality) / 100
        let customMM = CGSize(width: options.customWidthMM, height: options.customHeightMM)
        // Decoding and encoding run in parallel, a few images at a time (memory stays bounded); drawing is in order.
        let width = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount))
        var done = 0
        for start in stride(from: 0, to: images.count, by: width) {
            try Task.checkCancellation()
            let chunk = Array(images[start..<min(start + width, images.count)])
            let prepared = ParallelBox<Result<PreparedImage, PDFToolError>>(count: chunk.count)
            DispatchQueue.concurrentPerform(iterations: chunk.count) { i in
                prepared.set(i, prepareImage(chunk[i], quality: quality))
            }
            for result in prepared.values {
                let image = try result!.get()
                let page = PDFPageGeometry.pageSize(options.pageSize, customMM: customMM, image: image.size)
                var media = CGRect(origin: .zero, size: page)
                let pageInfo = [kCGPDFContextMediaBox: Data(bytes: &media, count: MemoryLayout<CGRect>.size)] as CFDictionary
                ctx.beginPDFPage(pageInfo)
                let rect = options.pageSize == .fitToImage ? media : PDFPageGeometry.imageRect(image: image.size, page: page)
                ctx.interpolationQuality = .high
                ctx.draw(image.image, in: rect)
                ctx.endPDFPage()
                done += 1
                progress(Double(done) / Double(images.count))
            }
        }
        ctx.closePDF()
        closed = true
        guard FileManager.default.fileExists(atPath: output.path) else { throw PDFToolError.writeFailed(output.path) }
    }

    // MARK: Images

    struct PreparedImage {
        /// JPEG-backed, already turned upright.
        let image: CGImage
        /// Size on paper, in points.
        let size: CGSize
    }

    /// Size in pixels (upright) of an image, or nil when ImageIO cannot read it.
    static func imagePixelSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let o = (p[kCGImagePropertyOrientation] as? Int) ?? 1
        return o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    static func prepareImage(_ url: URL, quality: Double) -> Result<PreparedImage, PDFToolError> {
        let name = url.lastPathComponent
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0,
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else {
            return .failure(.unreadableImage(name))
        }
        let orientation = (p[kCGImagePropertyOrientation] as? Int) ?? 1
        let upright: CGImage?
        if orientation == 1 {
            upright = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        } else {
            upright = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(w, h),
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        }
        guard let upright else { return .failure(.unreadableImage(name)) }
        // JPEG has no alpha: transparent areas become white, as on paper.
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return .failure(.unreadableImage(name))
        }
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        CGImageDestinationAddImage(dest, upright, [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImageDestinationBackgroundColor: white,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(dest), let provider = CGDataProvider(data: data),
              let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            return .failure(.unreadableImage(name))
        }
        let dpi = (p[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue
        let size = PDFPageGeometry.imageSize(pixels: CGSize(width: upright.width, height: upright.height), dpi: dpi)
        return .success(PreparedImage(image: jpeg, size: size))
    }

    // MARK: Assembling pages

    struct Pick {
        var source: Int
        var index: Int
        var rotation: Int
    }

    enum OutlineMode {
        /// Keep the bookmarks of the (single) source that still point into the result.
        case keep
        /// One bookmark per source, titled, holding that source's bookmarks.
        case perSource([String])
    }

    /// Builds a new document from pages of `sources`. Links and bookmarks are rewired to the copied pages.
    ///
    /// PDFKit pitfall: a copied page shares its link actions with the source, and inserting the copy into another
    /// document clears their destination page. So every destination (links and bookmarks) is read first, as
    /// (source, page index, point), and set again once all pages are in place.
    static func assemble(_ sources: [PDFDocument], picks: [Pick], names: [String], outline: OutlineMode,
                         progress: Progress = { _ in }) throws -> PDFDocument {
        let outlines: [[OutlineNode]] = sources.enumerated().map { s, doc in
            doc.outlineRoot.map { nodes(of: $0, source: s, sources: sources) } ?? []
        }
        var copies: [PDFPage] = []
        var links: [(annotation: PDFAnnotation, page: PDFPage, target: PageRef?, point: CGPoint, viaAction: Bool)] = []
        copies.reserveCapacity(picks.count)
        for (n, pick) in picks.enumerated() {
            if n % 32 == 0 { try Task.checkCancellation() }
            let doc = sources[pick.source]
            guard let page = doc.page(at: pick.index), let copy = page.copy() as? PDFPage else {
                throw PDFToolError.pageCopyFailed(names[min(pick.source, names.count - 1)])
            }
            if pick.rotation % 360 != 0 {
                copy.rotation = ((copy.rotation + pick.rotation) % 360 + 360) % 360
            }
            for annotation in copy.annotations {
                if let action = annotation.action as? PDFActionGoTo {
                    links.append((annotation, copy, ref(action.destination.page, sources), action.destination.point, true))
                } else if annotation.action == nil, let dest = annotation.destination, dest.page != nil {
                    links.append((annotation, copy, ref(dest.page, sources), dest.point, false))
                }
            }
            copies.append(copy)
        }
        let out = PDFDocument()
        // Where each source page landed (its first copy, when a page is used twice).
        var landed: [PageRef: PDFPage] = [:]
        for (n, copy) in copies.enumerated() {
            out.insert(copy, at: out.pageCount)
            let key = PageRef(source: picks[n].source, index: picks[n].index)
            if landed[key] == nil { landed[key] = copy }
            if n % 32 == 0 { progress(Double(n) / Double(max(1, picks.count))) }
        }

        for link in links {
            if let target = link.target.flatMap({ landed[$0] }) {
                let dest = PDFDestination(page: target, at: link.point)
                if link.viaAction { link.annotation.action = PDFActionGoTo(destination: dest) } else { link.annotation.destination = dest }
            } else {
                link.page.removeAnnotation(link.annotation)
            }
        }

        let root = PDFOutline()
        switch outline {
        case .keep:
            for node in outlines.first ?? [] { add(node, to: root, landed: landed) }
        case .perSource(let titles):
            for s in sources.indices {
                guard let first = landed.filter({ $0.key.source == s }).min(by: { $0.key.index < $1.key.index })?.value else { continue }
                let item = PDFOutline()
                item.label = s < titles.count ? titles[s] : "PDF \(s + 1)"
                item.destination = PDFDestination(page: first, at: CGPoint(x: 0, y: first.bounds(for: .mediaBox).maxY))
                for node in outlines[s] { add(node, to: item, landed: landed) }
                root.insertChild(item, at: root.numberOfChildren)
            }
        }
        if root.numberOfChildren > 0 { out.outlineRoot = root }
        if let first = sources.first { copyAttributes(from: first, to: out) }
        return out
    }

    /// A page of one of the sources.
    struct PageRef: Hashable {
        let source: Int
        let index: Int
    }

    private static func ref(_ page: PDFPage?, _ sources: [PDFDocument]) -> PageRef? {
        guard let page else { return nil }
        for (s, doc) in sources.enumerated() {
            let i = doc.index(for: page)
            if i != NSNotFound, i < doc.pageCount, doc.page(at: i) === page { return PageRef(source: s, index: i) }
        }
        return nil
    }

    /// A bookmark read from a source before its pages move.
    private struct OutlineNode {
        var label: String?
        var target: PageRef?
        var point: CGPoint
        var url: URL?
        var isOpen: Bool
        var children: [OutlineNode]
    }

    private static func nodes(of outline: PDFOutline, source: Int, sources: [PDFDocument]) -> [OutlineNode] {
        (0..<outline.numberOfChildren).compactMap { i in
            guard let child = outline.child(at: i) else { return nil }
            let dest = child.destination ?? (child.action as? PDFActionGoTo)?.destination
            return OutlineNode(label: child.label, target: ref(dest?.page, sources), point: dest?.point ?? .zero,
                               url: (child.action as? PDFActionURL)?.url, isOpen: child.isOpen,
                               children: nodes(of: child, source: source, sources: sources))
        }
    }

    /// Adds a bookmark whose page is in the result. One that lost its page is dropped and its children move up.
    private static func add(_ node: OutlineNode, to parent: PDFOutline, landed: [PageRef: PDFPage]) {
        if let page = node.target.flatMap({ landed[$0] }) {
            let item = PDFOutline()
            item.label = node.label
            item.destination = PDFDestination(page: page, at: node.point)
            for child in node.children { add(child, to: item, landed: landed) }
            item.isOpen = node.isOpen
            parent.insertChild(item, at: parent.numberOfChildren)
        } else if let url = node.url {
            let item = PDFOutline()
            item.label = node.label
            item.action = PDFActionURL(url: url)
            parent.insertChild(item, at: parent.numberOfChildren)
        } else {
            for child in node.children { add(child, to: parent, landed: landed) }
        }
    }

    private static func copyAttributes(from source: PDFDocument, to doc: PDFDocument) {
        var attrs = source.documentAttributes ?? [:]
        attrs[PDFDocumentAttribute.creatorAttribute] = "Forma"
        attrs[PDFDocumentAttribute.modificationDateAttribute] = Date()
        doc.documentAttributes = attrs
    }

    static func write(_ doc: PDFDocument, to url: URL) throws {
        guard doc.write(to: url) else { throw PDFToolError.writeFailed(url.path) }
    }
}

/// Progress and stop flag shared by the split workers.
private final class ParallelCounter: @unchecked Sendable {
    private var done = 0
    private var stop = false
    private let lock = NSLock()
    func increment() -> Int { lock.withLock { done += 1; return done } }
    func cancel() { lock.withLock { stop = true } }
    var cancelled: Bool { lock.withLock { stop } }
}

/// Fixed-size results filled from `concurrentPerform` (each slot written by one iteration only).
private final class ParallelBox<T>: @unchecked Sendable {
    private var storage: [T?]
    private let lock = NSLock()
    init(count: Int) { storage = Array(repeating: nil, count: count) }
    func set(_ i: Int, _ value: T) { lock.withLock { storage[i] = value } }
    var values: [T?] { lock.withLock { storage } }
}
