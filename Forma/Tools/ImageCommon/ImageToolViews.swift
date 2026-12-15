import SwiftUI
import AppKit
import QuickLookThumbnailing

// View pieces shared by the image tools: Quick Look thumbnails of any file (results included: SVG, PNG with
// transparency), a checkerboard to show transparency, and a row status that also shows why a file was skipped.

enum Thumbnails {
    /// A Quick Look thumbnail (SVG, PDF, images…), `side` points on its long side. Nil when Quick Look has none.
    static func load(_ url: URL, side: CGFloat) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}

/// The thumbnail of a file, loaded off the main thread, refreshed when the file changes.
struct QuickLookThumbnail: View {
    let url: URL?
    var side: CGFloat = 44
    var placeholder = "photo"
    var checkerboard = false
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .background { if checkerboard { Checkerboard().clipShape(.rect(cornerRadius: 2)) } }
            } else {
                Image(systemName: placeholder).foregroundStyle(.tertiary)
            }
        }
        .frame(width: side, height: side)
        .task(id: url) {
            image = nil
            guard let url else { return }
            image = await Thumbnails.load(url, side: side * 2)
        }
    }
}

/// Grey and white squares, behind transparent images.
struct Checkerboard: View {
    var square: CGFloat = 5

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            let cols = Int((size.width / square).rounded(.up)), rows = Int((size.height / square).rounded(.up))
            var path = Path()
            for r in 0..<rows {
                for c in 0..<cols where (r + c) % 2 == 0 {
                    path.addRect(CGRect(x: CGFloat(c) * square, y: CGFloat(r) * square, width: square, height: square))
                }
            }
            ctx.fill(path, with: .color(Color(white: 0.85)))
        }
    }
}

/// The detail line of an image row: "4032 × 3024 px · 2,1 Mo".
@MainActor
func imageDetail(_ item: ToolItem) -> String {
    var parts: [String] = []
    if let s = item.pixelSize { parts.append("\(Int(s.width)) × \(Int(s.height)) px") }
    if let n = item.pageCount { parts.append("\(n) page\(n > 1 ? "s" : "")") }
    parts.append(item.size.formattedBytes)
    return parts.joined(separator: " · ")
}

/// Context menu of an image tool's row (same as the PDF tools' lists).
struct ImageRowMenu: View {
    let store: ToolStore
    let item: ToolItem

    var body: some View {
        let ids = store.selection.contains(item.id) ? store.selection : [item.id]
        Button("Afficher dans le Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting(store.items.filter { ids.contains($0.id) }.map(\.url))
        }
        if !item.outputs.isEmpty {
            Button("Afficher le résultat", systemImage: "doc.viewfinder") {
                NSWorkspace.shared.activateFileViewerSelecting(item.outputs)
            }
            Button("Ouvrir le résultat", systemImage: "arrow.up.forward.app") {
                item.outputs.forEach { NSWorkspace.shared.open($0) }
            }
        }
        Divider()
        Button(ids.count > 1 ? "Retirer \(ids.count) fichiers" : "Retirer de la liste", systemImage: "minus.circle", role: .destructive) {
            store.remove(ids)
        }
        .disabled(store.isRunning)
    }
}
