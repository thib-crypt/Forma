import Foundation

/// The chunks of a PNG file, read and written without decoding the picture.
///
/// The PNG optimizers (pngquant, oxipng) drop every metadata chunk: oxipng's « safe » mode keeps only the color ones.
/// The compressor reads the metadata chunks ImageIO wrote from the settings (the copyright of « Tout retirer », for
/// instance) before optimizing, and puts them back afterwards with `replacingMetadata`.
enum PNGChunks {
    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    /// Chunks that hold metadata: EXIF and text (XMP travels in an `iTXt`).
    static let metadataTypes: Set<String> = ["eXIf", "iTXt", "tEXt", "zTXt"]

    /// One chunk: its type and where it lies in the file, length and CRC included.
    struct Chunk: Equatable {
        let type: String
        let range: Range<Int>
    }

    /// The chunks of `png` in file order, up to `IEND`. Nil when `png` is not a whole PNG (bad signature, a chunk
    /// running past the end, no `IHDR` first or no `IEND`).
    static func chunks(_ png: Data) -> [Chunk]? {
        let bytes = [UInt8](png)
        guard bytes.count >= 8, Array(bytes[0..<8]) == signature else { return nil }
        var list: [Chunk] = []
        var i = 8
        while i + 12 <= bytes.count {
            let length = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            guard length <= bytes.count - i - 12 else { return nil }
            let type = String(decoding: bytes[(i + 4)..<(i + 8)], as: UTF8.self)
            list.append(Chunk(type: type, range: i..<(i + 12 + length)))
            i += 12 + length
            if type == "IEND" { break }
        }
        guard list.first?.type == "IHDR", list.last?.type == "IEND" else { return nil }
        return list
    }

    /// The metadata chunks of `png`, whole (length, type, data, CRC), in file order. Empty when there are none or when
    /// `png` is not a PNG.
    static func metadata(of png: Data) -> [Data] {
        guard let list = chunks(png) else { return [] }
        let bytes = [UInt8](png)
        return list.filter { metadataTypes.contains($0.type) }.map { Data(bytes[$0.range]) }
    }

    /// `png` with its own metadata chunks removed and `chunks` put in their place, just before the picture data (the
    /// first `IDAT`): ImageIO only reads text placed there. The picture chunks are left byte for byte. Nil when `png`
    /// is not a PNG or has no `IDAT`.
    static func replacingMetadata(in png: Data, with chunks: [Data]) -> Data? {
        guard let list = self.chunks(png), list.contains(where: { $0.type == "IDAT" }) else { return nil }
        let bytes = [UInt8](png)
        var out = Data(signature)
        var inserted = false
        for c in list where !metadataTypes.contains(c.type) {
            if c.type == "IDAT", !inserted {
                for chunk in chunks { out.append(chunk) }
                inserted = true
            }
            out.append(contentsOf: bytes[c.range])
        }
        return out
    }

    /// A whole chunk: length, type, data, CRC.
    static func chunk(_ type: String, _ data: Data) -> Data {
        let typeBytes = Array(type.utf8.prefix(4))
        var out = Data()
        let n = UInt32(data.count)
        out.append(contentsOf: [UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)])
        out.append(contentsOf: typeBytes)
        out.append(data)
        let crc = crc32(typeBytes + [UInt8](data))
        out.append(contentsOf: [UInt8(crc >> 24), UInt8(crc >> 16 & 0xFF), UInt8(crc >> 8 & 0xFF), UInt8(crc & 0xFF)])
        return out
    }

    /// The CRC-32 of PNG chunks (ISO 3309, the one zlib computes).
    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }
}
