import Foundation

// Diaporama 4b: a device mockup supplied as a picture (the PNG of a phone, a tablet…) whose screen is transparent or one
// plain colour. `MockupScreenDetector` finds that screen in the picture's pixels; Engines/DeviceMockup.swift reads the
// file and draws with it. Foundation only: shared with the tests.

/// The screen of a mockup, in the mockup's pixels (top-left origin): its bounds and the radius of its corners.
struct MockupScreen: Codable, Equatable, Hashable, Sendable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
    var cornerRadius: Double = 0

    static let minimumSide = 8

    var rect: SlideshowRect { SlideshowRect(x: x, y: y, w: width, h: height) }

    /// The same screen kept inside a mockup of `w × h` pixels, at least 8 × 8, corners at most half the short side.
    /// Nil when nothing of it is left inside.
    func clamped(toWidth w: Int, height h: Int) -> MockupScreen? {
        let x0 = max(0, x), y0 = max(0, y)
        let x1 = min(w, x + width), y1 = min(h, y + height)
        guard x1 - x0 >= Self.minimumSide, y1 - y0 >= Self.minimumSide else { return nil }
        let r = min(max(0, cornerRadius), Double(min(x1 - x0, y1 - y0)) / 2)
        return MockupScreen(x: x0, y: y0, width: x1 - x0, height: y1 - y0, cornerRadius: r.rounded())
    }

    /// `X,Y,L,H` or `X,Y,L,H,R`, in pixels of the mockup (the CLI's --mockup-screen).
    static func parse(_ text: String) -> MockupScreen? {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " }).map { Double($0.replacingOccurrences(of: " ", with: "")) }
        guard parts.count == 4 || parts.count == 5, parts.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        let v = parts.map { $0! }
        guard v[2] >= Double(minimumSide), v[3] >= Double(minimumSide) else { return nil }
        return MockupScreen(x: Int(v[0].rounded()), y: Int(v[1].rounded()), width: Int(v[2].rounded()), height: Int(v[3].rounded()),
                            cornerRadius: parts.count == 5 ? v[4] : 0)
    }

    /// « 1179 × 2556 px, coins de 160 px ».
    var label: String {
        let corners = cornerRadius >= 1 ? ", coins de \(Int(cornerRadius.rounded())) px" : ", coins droits"
        return "\(width) × \(height) px\(corners)"
    }
}

/// A mockup as the slideshow's geometry needs it: its size and its screen.
struct SlideshowMockup: Equatable, Hashable, Sendable {
    var width: Int
    var height: Int
    var screen: MockupScreen
}

/// What fills the screen of a mockup.
enum MockupScreenFill: Equatable, Hashable, Sendable {
    case transparent
    /// One opaque colour: it is cleared from the mockup before the mockup is drawn over the pictures.
    case plain(r: Int, g: Int, b: Int)
}

/// A screen found in a mockup, with its exact shape.
struct MockupScreenDetection: Equatable, Sendable {
    var screen: MockupScreen
    var fill: MockupScreenFill
    /// The area `clip` and `cut` cover, row by row: the screen's bounds grown by a few pixels.
    var bounds: SlideshowRect
    /// Where pictures show (255) over `bounds`: the screen with its holes filled (a camera drawn on the glass), grown by
    /// 2 px so the picture always reaches under the border's soft edge.
    var clip: [UInt8]
    /// Pixels to clear from the mockup (255) over `bounds`: a plain screen grown by 1 px, which takes its blended edge
    /// too. Empty for a transparent screen.
    var cut: [UInt8]
    /// Share of the screen's bounds it covers (1 for a sharp rectangle, a little less with rounded corners).
    var fillRatio: Double
}

/// Finds the screen of a device mockup: the largest area of transparent pixels, or failing that of one plain colour,
/// that is closed (it does not touch the picture's edge, so it lies inside the device) and about rectangular. Its corners
/// may be rounded; a camera or a notch drawn on it is a hole that does not count against it.
enum MockupScreenDetector {
    /// Pixels less opaque than this are transparent.
    static let alphaLimit: UInt8 = 128
    /// A plain screen: each channel within this of the colour where the area starts (JPEG noise, soft gradients).
    static let tolerance = 24
    /// The screen covers at least this share of the picture, and is at least 16 px on each side.
    static let minimumShare = 0.01
    static let minimumSide = 16
    /// Screen and holes cover at least this share of their bounds (a rounded 9 × 19.5 screen: 0.99; a circle: 0.79).
    static let minimumFillRatio = 0.8
    /// Holes (camera, notch, status icons) are at most this share of the screen.
    static let maximumHoleShare = 0.1
    static let clipGrowth = 2
    static let cutGrowth = 1
    /// A plain screen is checked this far outside its bounds (past the blended edge), where the device must be opaque.
    static let frameDistance = 3
    static let minimumFramedShare = 0.9

    static func detect(rgba: [UInt8], width: Int, height: Int) -> MockupScreenDetection? {
        rgba.withUnsafeBufferPointer { detect(rgba: $0, width: width, height: height) }
    }

    /// `rgba`: 4 bytes per pixel, row by row, top row first (premultiplied or not: only opaque pixels are compared).
    static func detect(rgba p: UnsafeBufferPointer<UInt8>, width w: Int, height h: Int) -> MockupScreenDetection? {
        let n = w * h
        guard w >= minimumSide, h >= minimumSide, p.count >= n * 4 else { return nil }
        let labels = UnsafeMutableBufferPointer<Int32>.allocate(capacity: n)
        labels.initialize(repeating: 0)
        defer { labels.deallocate() }

        struct Region {
            var label: Int32
            var count: Int
            var minX: Int, minY: Int, maxX: Int, maxY: Int
            var fill: MockupScreenFill
            var boundsArea: Int { (maxX - minX + 1) * (maxY - minY + 1) }
        }
        var candidates: [Region] = []
        let minCount = max(minimumSide * minimumSide, Int(Double(n) * minimumShare))
        var stack: [Int] = []
        stack.reserveCapacity(4096)
        var next: Int32 = 0
        let alpha = alphaLimit, tol = tolerance

        // 1. Every pixel goes to one area: pixels like the first one met (transparent, or the same opaque colour),
        //    joined by their sides.
        for seed in 0..<n where labels[seed] == 0 {
            next += 1
            let label = next
            let k0 = seed * 4
            let clear = p[k0 + 3] < alpha
            let r0 = Int(p[k0]), g0 = Int(p[k0 + 1]), b0 = Int(p[k0 + 2])
            labels[seed] = label
            stack.append(seed)
            var count = 0, minX = w, minY = h, maxX = -1, maxY = -1
            var edge = false
            while let i = stack.popLast() {
                let y = i / w, x = i - y * w
                count += 1
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
                if x == 0 || y == 0 || x == w - 1 || y == h - 1 { edge = true }
                for d in 0..<4 {
                    let j: Int
                    switch d {
                    case 0: guard x > 0 else { continue }; j = i - 1
                    case 1: guard x < w - 1 else { continue }; j = i + 1
                    case 2: guard y > 0 else { continue }; j = i - w
                    default: guard y < h - 1 else { continue }; j = i + w
                    }
                    guard labels[j] == 0 else { continue }
                    let k = j * 4
                    let same: Bool
                    if clear {
                        same = p[k + 3] < alpha
                    } else {
                        same = p[k + 3] >= alpha && abs(Int(p[k]) - r0) <= tol && abs(Int(p[k + 1]) - g0) <= tol && abs(Int(p[k + 2]) - b0) <= tol
                    }
                    if same {
                        labels[j] = label
                        stack.append(j)
                    }
                }
            }
            guard !edge, count >= minCount, maxX - minX + 1 >= minimumSide, maxY - minY + 1 >= minimumSide else { continue }
            let region = Region(label: label, count: count, minX: minX, minY: minY, maxX: maxX, maxY: maxY,
                                fill: clear ? .transparent : .plain(r: r0, g: g0, b: b0))
            // Quick test before the exact one (holes are not counted yet).
            if Double(count) / Double(region.boundsArea) >= minimumFillRatio * (1 - maximumHoleShare) { candidates.append(region) }
        }

        // 2. A transparent screen first, then a plain one; the largest that passes.
        candidates.sort { a, b in
            let ta = a.fill == .transparent, tb = b.fill == .transparent
            return ta != tb ? ta : a.count > b.count
        }
        for region in candidates {
            if case .plain = region.fill,
               !isFramed(minX: region.minX, minY: region.minY, maxX: region.maxX, maxY: region.maxY, rgba: p, width: w, height: h) {
                continue
            }
            if let found = shape(of: region.label, count: region.count, minX: region.minX, minY: region.minY,
                                 maxX: region.maxX, maxY: region.maxY, fill: region.fill, labels: labels, width: w, height: h) {
                return found
            }
        }
        return nil
    }

    /// A plain area is a screen only if the device frames it: a few pixels outside its bounds, along the middle of each
    /// side, the picture is opaque. A flat device body with no screen fails (transparent all around it).
    static func isFramed(minX: Int, minY: Int, maxX: Int, maxY: Int, rgba p: UnsafeBufferPointer<UInt8>, width w: Int, height h: Int) -> Bool {
        let d = frameDistance
        let x0 = minX - d, y0 = minY - d, x1 = maxX + d, y1 = maxY + d
        guard x0 >= 0, y0 >= 0, x1 < w, y1 < h else { return false }
        var total = 0, opaque = 0
        func sample(_ x: Int, _ y: Int) {
            total += 1
            if p[(y * w + x) * 4 + 3] >= alphaLimit { opaque += 1 }
        }
        // The middle half of each side: round screen corners can come close to the device's own corners.
        let qx = (x1 - x0) / 4, qy = (y1 - y0) / 4
        for x in (x0 + qx)...(x1 - qx) { sample(x, y0); sample(x, y1) }
        for y in (y0 + qy)...(y1 - qy) { sample(x0, y); sample(x1, y) }
        return total > 0 && Double(opaque) >= minimumFramedShare * Double(total)
    }

    /// The exact test and shape of one area: holes, fill ratio, corners, masks.
    private static func shape(of label: Int32, count: Int, minX: Int, minY: Int, maxX: Int, maxY: Int, fill: MockupScreenFill,
                              labels: UnsafeMutableBufferPointer<Int32>, width w: Int, height h: Int) -> MockupScreenDetection? {
        let g = clipGrowth
        let bx = max(0, minX - g), by = max(0, minY - g)
        let bw = min(w - 1, maxX + g) - bx + 1, bh = min(h - 1, maxY + g) - by + 1
        let m = bw * bh
        var inside = [UInt8](repeating: 0, count: m)
        for y in 0..<bh {
            let row = (by + y) * w + bx
            for x in 0..<bw where labels[row + x] == label { inside[y * bw + x] = 1 }
        }
        // Outside = reached from the border of the bounds without crossing the area; what is left is a hole.
        var outside = [UInt8](repeating: 0, count: m)
        var stack: [Int] = []
        func push(_ i: Int) { if inside[i] == 0, outside[i] == 0 { outside[i] = 1; stack.append(i) } }
        for x in 0..<bw { push(x); push((bh - 1) * bw + x) }
        for y in 0..<bh { push(y * bw); push(y * bw + bw - 1) }
        while let i = stack.popLast() {
            let y = i / bw, x = i - y * bw
            if x > 0 { push(i - 1) }
            if x < bw - 1 { push(i + 1) }
            if y > 0 { push(i - bw) }
            if y < bh - 1 { push(i + bw) }
        }
        var filled = [UInt8](repeating: 0, count: m)
        var holes = 0
        for i in 0..<m where outside[i] == 0 {
            filled[i] = 1
            if inside[i] == 0 { holes += 1 }
        }
        let screenArea = (maxX - minX + 1) * (maxY - minY + 1)
        let ratio = Double(count + holes) / Double(screenArea)
        guard ratio >= minimumFillRatio, Double(holes) <= maximumHoleShare * Double(count + holes) else { return nil }

        // Corners: steps along each diagonal from a corner of the bounds to the screen. A circular corner of radius r
        // is met after r·(1 − 1/√2) steps.
        let ox = minX - bx, oy = minY - by, sw = maxX - minX + 1, sh = maxY - minY + 1
        func steps(_ cx: Int, _ cy: Int, _ dx: Int, _ dy: Int) -> Int {
            var k = 0
            while k < min(sw, sh) / 2 {
                if filled[(oy + cy + dy * k) * bw + ox + cx + dx * k] != 0 { return k }
                k += 1
            }
            return k
        }
        let diagonal = [steps(0, 0, 1, 1), steps(sw - 1, 0, -1, 1), steps(0, sh - 1, 1, -1), steps(sw - 1, sh - 1, -1, -1)]
        let mean = Double(diagonal.reduce(0, +)) / 4
        let radius = min(Double(min(sw, sh)) / 2, mean / (1 - 1 / 2.0.squareRoot()))

        let clip = grow(filled, width: bw, height: bh, by: g).map { $0 != 0 ? UInt8(255) : 0 }
        let cut: [UInt8] = fill == .transparent ? [] : grow(inside, width: bw, height: bh, by: cutGrowth).map { $0 != 0 ? UInt8(255) : 0 }
        return MockupScreenDetection(screen: MockupScreen(x: minX, y: minY, width: sw, height: sh, cornerRadius: radius.rounded()),
                                     fill: fill, bounds: SlideshowRect(x: bx, y: by, w: bw, h: bh), clip: clip, cut: cut, fillRatio: ratio)
    }

    /// Grows a 0/1 mask by `r` pixels in every direction (a square), rows then columns.
    static func grow(_ mask: [UInt8], width w: Int, height h: Int, by r: Int) -> [UInt8] {
        guard r > 0 else { return mask }
        var rows = [UInt8](repeating: 0, count: mask.count)
        for y in 0..<h {
            let base = y * w
            for x in 0..<w where mask[base + x] != 0 {
                for xx in max(0, x - r)...min(w - 1, x + r) { rows[base + xx] = 1 }
            }
        }
        var out = [UInt8](repeating: 0, count: mask.count)
        for y in 0..<h {
            for x in 0..<w where rows[y * w + x] != 0 {
                for yy in max(0, y - r)...min(h - 1, y + r) { out[yy * w + x] = 1 }
            }
        }
        return out
    }
}
