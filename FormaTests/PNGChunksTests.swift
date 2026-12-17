import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing

/// A PNG written by ImageIO from `props`, like the compressor does.
private func imageIOPNG(_ props: [CFString: Any], side: Int = 40) throws -> Data {
    let ctx = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: side / 2, height: side))
    let image = try #require(ctx.makeImage())
    let data = NSMutableData()
    let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
    return data as Data
}

/// What ImageIO reads back: the picture's size (nil when it cannot decode it) and the properties.
private func read(_ png: Data) -> (size: CGSize?, props: [CFString: Any]) {
    guard let src = CGImageSourceCreateWithData(png as CFData, nil) else { return (nil, [:]) }
    let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
    let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
    return (image.map { CGSize(width: $0.width, height: $0.height) }, props)
}

private func copyright(_ props: [CFString: Any]) -> String? {
    (props[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFCopyright] as? String
}

/// A 2 × 2 paletted PNG with transparency, built by hand like pngquant's output (IHDR, PLTE, tRNS, IDAT, IEND).
private func palettePNG() -> Data {
    var ihdr = Data([0, 0, 0, 2, 0, 0, 0, 2])          // 2 × 2
    ihdr.append(contentsOf: [8, 3, 0, 0, 0])            // 8 bits, indexed, deflate, no filter, no interlace
    let rows: [UInt8] = [0, 0, 1, 0, 1, 0]              // each row: filter 0, two palette indexes
    var zlib = Data([0x78, 0x01, 0x01])                 // zlib header, one stored (uncompressed) final block
    let n = UInt16(rows.count)
    zlib.append(contentsOf: [UInt8(n & 0xFF), UInt8(n >> 8), UInt8(~n & 0xFF), UInt8(~n >> 8)])
    zlib.append(contentsOf: rows)
    var a: UInt32 = 1, b: UInt32 = 0
    for r in rows { a = (a + UInt32(r)) % 65521; b = (b + a) % 65521 }
    let adler = b << 16 | a
    zlib.append(contentsOf: [UInt8(adler >> 24), UInt8(adler >> 16 & 0xFF), UInt8(adler >> 8 & 0xFF), UInt8(adler & 0xFF)])
    var png = Data(PNGChunks.signature)
    png.append(PNGChunks.chunk("IHDR", ihdr))
    png.append(PNGChunks.chunk("PLTE", Data([255, 0, 0, 0, 0, 255])))
    png.append(PNGChunks.chunk("tRNS", Data([255, 128])))
    png.append(PNGChunks.chunk("IDAT", zlib))
    png.append(PNGChunks.chunk("IEND", Data()))
    return png
}

@Suite("Compresser · métadonnées des PNG")
struct PNGChunksTests {
    @Test func crcAndChunkLayout() {
        // The CRC every PNG ends with.
        #expect(PNGChunks.crc32(Array("IEND".utf8)) == 0xAE42_6082)
        #expect(PNGChunks.chunk("IEND", Data()) == Data([0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]))
        let png = palettePNG()
        #expect(PNGChunks.chunks(png)?.map(\.type) == ["IHDR", "PLTE", "tRNS", "IDAT", "IEND"])
        #expect(read(png).size == CGSize(width: 2, height: 2))
    }

    @Test func notAPNGIsLeftAlone() {
        #expect(PNGChunks.chunks(Data("pas une image".utf8)) == nil)
        #expect(PNGChunks.metadata(of: Data()) == [])
        #expect(PNGChunks.replacingMetadata(in: Data("GIF89a".utf8), with: []) == nil)
        // Cut in the middle of a chunk: refused rather than half rewritten.
        let png = palettePNG()
        #expect(PNGChunks.replacingMetadata(in: png.prefix(png.count - 20), with: []) == nil)
    }

    /// « Tout retirer » with a copyright: what ImageIO wrote survives an optimizer that strips everything, and
    /// nothing else comes back.
    @Test func copyrightComesBackAfterStripping() throws {
        let written = try imageIOPNG([
            kCGImagePropertyOrientation: 1,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCopyright: "© Łukasz 2026 😀", kCGImagePropertyTIFFArtist: "Łukasz"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCopyrightNotice: "© Łukasz 2026 😀", kCGImagePropertyIPTCCredit: "Studio"],
        ])
        let kept = PNGChunks.metadata(of: written)
        #expect(!kept.isEmpty)
        // What pngquant and oxipng --strip all leave: no metadata at all.
        let stripped = try #require(PNGChunks.replacingMetadata(in: written, with: []))
        #expect(PNGChunks.metadata(of: stripped).isEmpty)
        #expect(copyright(read(stripped).props) == nil)

        let restored = try #require(PNGChunks.replacingMetadata(in: stripped, with: kept))
        let (size, props) = read(restored)
        #expect(size == CGSize(width: 40, height: 40))
        #expect(copyright(props) == "© Łukasz 2026 😀")
        #expect((props[kCGImagePropertyIPTCDictionary] as? [CFString: Any])?[kCGImagePropertyIPTCCredit] as? String == "Studio")
        // Only the copyright: no position, no camera, no date.
        #expect(props[kCGImagePropertyGPSDictionary] == nil)
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        #expect(tiff[kCGImagePropertyTIFFMake] == nil && tiff[kCGImagePropertyTIFFModel] == nil && tiff[kCGImagePropertyTIFFDateTime] == nil)
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        #expect(exif[kCGImagePropertyExifDateTimeOriginal] == nil && exif[kCGImagePropertyExifLensModel] == nil)
        // Done twice, the chunks are not doubled.
        let again = try #require(PNGChunks.replacingMetadata(in: restored, with: kept))
        #expect(again == restored)
    }

    /// pngquant's output is paletted: the chunks go after PLTE and tRNS, before the picture data.
    @Test func chunksGoBeforeThePictureOfAPalettePNG() throws {
        let kept = PNGChunks.metadata(of: try imageIOPNG([kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCopyright: "© Forma"]]))
        let restored = try #require(PNGChunks.replacingMetadata(in: palettePNG(), with: kept))
        let types = try #require(PNGChunks.chunks(restored)).map(\.type)
        #expect(Array(types.prefix(3)) == ["IHDR", "PLTE", "tRNS"])
        #expect(types.last == "IEND")
        #expect(types.firstIndex(of: "IDAT")! > types.lastIndex { PNGChunks.metadataTypes.contains($0) }!)
        let (size, props) = read(restored)
        #expect(size == CGSize(width: 2, height: 2))
        #expect(copyright(props) == "© Forma")
    }
}
