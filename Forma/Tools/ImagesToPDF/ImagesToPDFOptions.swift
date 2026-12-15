import Foundation

/// Page size of « Images en PDF ». Stored as a plain string with the custom size beside it (not as an enum with a
/// payload), so the preferences' tolerant decoding can merge it.
enum PDFPageSizeKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case fitToImage, a4, letter, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fitToImage: "Ajustée à l'image"
        case .a4: "A4"
        case .letter: "US Letter"
        case .custom: "Personnalisée"
        }
    }
}

struct ImagesToPDFOptions: Codable, Equatable, Sendable {
    /// Blank = `<first image>.pdf`.
    var outputName = ""
    var pageSize: PDFPageSizeKind = .fitToImage
    var customWidthMM = 210.0
    var customHeightMM = 297.0
    /// JPEG quality of the embedded images, 40–100.
    var quality = 85
    /// Needed to open the PDF. Never saved in the preferences (kept for the session only).
    var password = ""

    static let qualityRange = 40...100
    var clampedQuality: Int { min(max(quality, Self.qualityRange.lowerBound), Self.qualityRange.upperBound) }

    /// The same options without the password, to save in the preferences.
    var forStorage: ImagesToPDFOptions { var o = self; o.password = ""; return o }
}

// MARK: - Page geometry (Images en PDF)

enum PDFPageGeometry {
    /// ISO A4 and US Letter, in PostScript points, portrait.
    static let a4 = CGSize(width: 595.276, height: 841.89)
    static let letter = CGSize(width: 612, height: 792)

    static func points(mm: Double) -> Double { mm * 72 / 25.4 }

    /// The image's size on paper: pixels at its own resolution (72 ppp when it has none or a silly one).
    static func imageSize(pixels: CGSize, dpi: Double?) -> CGSize {
        let d = (dpi ?? 72) >= 36 && (dpi ?? 72) <= 2400 ? (dpi ?? 72) : 72
        return CGSize(width: pixels.width * 72 / d, height: pixels.height * 72 / d)
    }

    /// The page for one image. A4 and Letter turn to follow the image (landscape image, landscape page);
    /// a custom size stays as typed; « ajustée » wraps the image exactly.
    static func pageSize(_ kind: PDFPageSizeKind, customMM: CGSize, image: CGSize) -> CGSize {
        let landscape = image.width > image.height
        func oriented(_ s: CGSize) -> CGSize { landscape ? CGSize(width: s.height, height: s.width) : s }
        switch kind {
        case .fitToImage: return CGSize(width: max(1, image.width), height: max(1, image.height))
        case .a4: return oriented(a4)
        case .letter: return oriented(letter)
        case .custom:
            return CGSize(width: points(mm: max(10, customMM.width)), height: points(mm: max(10, customMM.height)))
        }
    }

    /// Where the image goes on its page: scaled to fit, centred, never cropped.
    static func imageRect(image: CGSize, page: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0 else { return CGRect(x: 0, y: 0, width: page.width, height: page.height) }
        let sx: CGFloat = page.width / image.width
        let sy: CGFloat = page.height / image.height
        let scale: CGFloat = min(sx, sy)
        let w: CGFloat = image.width * scale
        let h: CGFloat = image.height * scale
        let x: CGFloat = (page.width - w) / 2
        let y: CGFloat = (page.height - h) / 2
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
