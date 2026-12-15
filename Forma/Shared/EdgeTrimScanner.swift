import Foundation

/// « Rogner les bords »: finds the content of an image surrounded by a uniform border (the color of its corners),
/// with a tolerance. Works on 8-bit RGBA pixels, row 0 at the top. Pure, shared with the tests.
enum EdgeTrimScanner {

    struct Rect: Equatable, Sendable {
        var x: Int, y: Int, width: Int, height: Int
    }

    /// The rectangle to keep, or nil when there is nothing to trim (no border, or the image is a single color).
    /// `fuzzPercent`: how far (0…100) a pixel may differ from the border color and still count as border.
    static func contentRect(pixels: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int,
                            fuzzPercent: Double) -> Rect? {
        guard width > 2, height > 2, bytesPerRow >= width * 4, pixels.count >= bytesPerRow * height else { return nil }
        let p = pixels.bindMemory(to: UInt8.self)

        func px(_ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
            let o = y * bytesPerRow + x * 4
            return (Int(p[o]), Int(p[o + 1]), Int(p[o + 2]), Int(p[o + 3]))
        }
        // Border color: the top-left corner, unless the three other corners agree on another one.
        let corners = [px(0, 0), px(width - 1, 0), px(0, height - 1), px(width - 1, height - 1)]
        var bg = corners[0]
        if corners[1] == corners[2], corners[2] == corners[3], corners[1] != corners[0] { bg = corners[1] }

        // Root mean square of the 4 channel differences, compared to the tolerance.
        let limit = max(0, min(100, fuzzPercent)) / 100 * 255
        let limitSq = Int((limit * limit * 4).rounded())
        @inline(__always) func isBorder(_ o: Int) -> Bool {
            let dr = Int(p[o]) - bg.0, dg = Int(p[o + 1]) - bg.1, db = Int(p[o + 2]) - bg.2, da = Int(p[o + 3]) - bg.3
            return dr * dr + dg * dg + db * db + da * da <= limitSq
        }
        func rowIsBorder(_ y: Int) -> Bool {
            let base = y * bytesPerRow
            for x in 0..<width where !isBorder(base + x * 4) { return false }
            return true
        }
        func columnIsBorder(_ x: Int, _ y0: Int, _ y1: Int) -> Bool {
            for y in y0...y1 where !isBorder(y * bytesPerRow + x * 4) { return false }
            return true
        }

        var top = 0
        while top < height, rowIsBorder(top) { top += 1 }
        guard top < height else { return nil }      // a single color: keep the image
        var bottom = height - 1
        while bottom > top, rowIsBorder(bottom) { bottom -= 1 }
        var left = 0
        while left < width - 1, columnIsBorder(left, top, bottom) { left += 1 }
        var right = width - 1
        while right > left, columnIsBorder(right, top, bottom) { right -= 1 }

        let rect = Rect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        return rect.width == width && rect.height == height ? nil : rect
    }
}
