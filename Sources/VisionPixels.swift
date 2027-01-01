import CoreGraphics
import Foundation

/// A large buffer that goes back to the system the moment it is let go.
/// `malloc` keeps freed blocks of this size, 20 MB after one full screen.
final class PageBuffer: @unchecked Sendable {
    let count: Int
    private let base: UnsafeMutableRawPointer

    init?(_ count: Int) {
        guard count > 0, let memory = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
              memory != MAP_FAILED else { return nil }
        self.count = count
        base = memory
    }

    deinit { munmap(base, count) }

    subscript(index: Int) -> UInt8 { base.load(fromByteOffset: index, as: UInt8.self) }

    func use<T>(_ body: (UnsafeMutablePointer<UInt8>) throws -> T) rethrows -> T {
        try withExtendedLifetime(self) { try body(base.assumingMemoryBound(to: UInt8.self)) }
    }
}

/// The brightness of every pixel, for quick looks that need no framework.
struct GrayPixels {
    let width: Int, height: Int
    let bytes: PageBuffer

    init(_ bytes: PageBuffer, _ width: Int, _ height: Int) {
        self.bytes = bytes
        self.width = width
        self.height = height
    }

    init?(_ image: CGImage, scale: CGFloat = 1) {
        width = max(1, Int(CGFloat(image.width) * scale))
        height = max(1, Int(CGFloat(image.height) * scale))
        guard let bytes = PageBuffer(width * height) else { return nil }
        let (w, h) = (width, height)
        let drawn = bytes.use { pointer -> Bool in
            guard let context = CGContext(data: pointer, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            else { return false }
            // Clear parts count as white, not black.
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            context.interpolationQuality = scale == 1 ? .none : .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        self.bytes = bytes
    }

    // MARK: Lines of text

    /// Boxes that could hold a line of text: upright edges close together.
    func textBoxes() -> [CGRect] {
        guard let edges = uprightEdges() else { return [] }
        var boxes = [CGRect]()
        for box in groups(edges, in: CGRect(x: 0, y: 0, width: width, height: height), gap: 14) {
            if removeFrame(in: box, edges) { boxes += groups(edges, in: box, gap: 14) } else { boxes.append(box) }
        }
        return boxes.filter { box in box.height >= 6 && box.width >= 10 && box.width * 2 >= box.height * 3 }
    }

    /// Single letters and numbers, and anything else of that size.
    func shapes() -> [CGRect] {
        guard let edges = uprightEdges() else { return [] }
        return groups(edges, in: CGRect(x: 0, y: 0, width: width, height: height), gap: 5).filter { $0.width >= 3 && $0.height >= 6 }
    }

    private static let tallest = 90

    /// 1 where a pixel differs clearly from the one to its right.
    private func uprightEdges() -> PageBuffer? {
        guard let edges = PageBuffer(width * height) else { return nil }
        bytes.use { gray in
            edges.use { edge in
                for y in 0..<height {
                    let row = y * width
                    for x in 0..<(width - 1) { edge[row + x] = abs(Int(gray[row + x + 1]) - Int(gray[row + x])) > 32 ? 1 : 0 }
                }
                // Window borders would tie everything beside them together.
                for x in 0..<width {
                    var start = -1
                    for y in 0...height {
                        if y < height, edge[y * width + x] != 0 { if start < 0 { start = y }; continue }
                        if start >= 0, y - start > Self.tallest { for z in start..<y { edge[z * width + x] = 0 } }
                        start = -1
                    }
                }
            }
        }
        return edges
    }

    /// The outline of a button or a field ties its text into a box as tall as
    /// the button. Its sides go from top to bottom and stand far apart, and the
    /// text between them reaches neither the top nor the bottom. Letters have
    /// tall strokes too, but close together. Erases the sides.
    private func removeFrame(in box: CGRect, _ edges: PageBuffer) -> Bool {
        let left = Int(box.minX), top = Int(box.minY), w = min(Int(box.width), width - left), h = Int(box.height)
        guard h >= 14, w >= h * 2 else { return false }
        return edges.use { edge in
            func isEdge(_ x: Int, _ y: Int) -> Bool { edge[(top + y) * width + left + x] != 0 }
            var sides = [Range<Int>]()
            for x in 0..<w {
                var run = 0, longest = 0
                for y in 0..<h {
                    run = isEdge(x, y) ? run + 1 : 0
                    longest = max(longest, run)
                }
                guard longest * 100 >= h * 55 else { continue }
                if let last = sides.last, x - last.upperBound < 3 { sides[sides.count - 1] = last.lowerBound..<(x + 1) }
                else { sides.append(x..<(x + 1)) }
            }
            guard !sides.isEmpty, zip(sides, sides.dropFirst()).allSatisfy({ ($1.lowerBound - $0.upperBound) * 5 > h * 6 }) else { return false }
            // Round corners reach away from the sides, at the top and the bottom only.
            let corner = h / 3
            func isFrame(_ x: Int, _ y: Int) -> Bool {
                sides.contains { side in
                    side.contains(x) || ((y * 4 < h || (h - y) * 4 < h) && x >= side.lowerBound - corner && x < side.upperBound + corner)
                }
            }
            var first = h, last = -1
            for y in 0..<h where (0..<w).contains(where: { isEdge($0, y) && !isFrame($0, y) }) {
                first = min(first, y)
                last = y
            }
            guard last >= first, first * 100 >= h * 12, (h - 1 - last) * 100 >= h * 8, (last - first + 1) * 100 < h * 68 else { return false }
            for y in 0..<h { for x in 0..<w where isFrame(x, y) { edge[(top + y) * width + left + x] = 0 } }
            return true
        }
    }

    private func groups(_ edges: PageBuffer, in area: CGRect, gap: Int) -> [CGRect] {
        struct Run { var from: Int, to: Int, group: Int }
        let left = Int(area.minX), right = min(width, Int(area.maxX)), top = Int(area.minY), bottom = min(height, Int(area.maxY))
        var groups = [(minX: Int, minY: Int, maxX: Int, maxY: Int)](), parent = [Int]()
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        var above = [Run]()
        edges.use { edge in
            for y in top..<bottom {
                var runs = [Run]()
                let row = y * width
                for x in left..<right where edge[row + x] != 0 {
                    if let last = runs.last, x - last.to <= gap { runs[runs.count - 1].to = x }
                    else { runs.append(Run(from: x, to: x, group: -1)) }
                }
                var j = 0
                for i in runs.indices {
                    while j < above.count, above[j].to < runs[i].from { j += 1 }
                    var k = j
                    while k < above.count, above[k].from <= runs[i].to {
                        let other = root(above[k].group)
                        if runs[i].group < 0 { runs[i].group = other }
                        else {
                            let mine = root(runs[i].group)
                            if mine != other {
                                parent[other] = mine
                                let a = groups[mine], b = groups[other]
                                groups[mine] = (min(a.minX, b.minX), min(a.minY, b.minY), max(a.maxX, b.maxX), max(a.maxY, b.maxY))
                            }
                        }
                        k += 1
                    }
                    if runs[i].group < 0 {
                        runs[i].group = groups.count
                        parent.append(groups.count)
                        groups.append((runs[i].from, y, runs[i].to, y))
                    } else {
                        let g = root(runs[i].group), old = groups[g]
                        groups[g] = (min(old.minX, runs[i].from), old.minY, max(old.maxX, runs[i].to), y)
                    }
                }
                above = runs
            }
        }
        return groups.indices.filter { parent[$0] == $0 }.compactMap { index in
            let g = groups[index]
            guard g.maxY - g.minY < Self.tallest else { return nil }
            return CGRect(x: g.minX, y: g.minY, width: g.maxX - g.minX + 2, height: g.maxY - g.minY + 1)
        }
    }

    // MARK: QR codes

    /// True when the three corner squares of a QR code are there. Each is dark,
    /// light, dark, light and dark in the proportions 1:1:3:1:1, across and down.
    func mayHoldCode() -> Bool {
        var corners = [(x: Int, y: Int, unit: Double)]()
        return bytes.use { gray in
            func matches(_ runs: [Int]) -> Bool {
                let unit = Double(runs.reduce(0, +)) / 7
                guard unit >= 1.5 else { return false }
                return zip(runs, [1.0, 1, 3, 1, 1]).allSatisfy { abs(Double($0) - $1 * unit) < unit * 0.6 * max(1, $1 / 2) }
            }
            /// The five runs around the dark middle at `index`, walking by `step`.
            func across(_ index: Int, _ step: Int, _ back: Int, _ ahead: Int, _ dark: Bool) -> [Int]? {
                func walk(_ direction: Int, _ limit: Int) -> [Int]? {
                    var runs = [0, 0, 0], part = 0, i = index, left = limit
                    while left >= 0 {
                        let isDark = (gray[i] < 128) == dark
                        if isDark != (part != 1) { part += 1; if part > 2 { return runs } }
                        runs[part] += 1
                        i += direction * step
                        left -= 1
                    }
                    return part == 2 ? runs : nil
                }
                guard let a = walk(-1, back), let b = walk(1, ahead) else { return nil }
                return [a[2], a[1], a[0] + b[0] - 1, b[1], b[2]]
            }
            for y in stride(from: 0, to: height, by: 3) {
                let row = y * width
                var runs = [Int](), start = 0
                for x in 1...width {
                    if x < width, (gray[row + x] < 128) == (gray[row + x - 1] < 128) { continue }
                    runs.append(x - start)
                    start = x
                    guard runs.count >= 5, matches(runs.suffix(5)) else { continue }
                    let middle = x - runs[runs.count - 1] - runs[runs.count - 2] - runs[runs.count - 3] / 2 - 1
                    let dark = gray[row + middle] < 128
                    if let down = across(row + middle, width, y, height - 1 - y, dark), matches(down) {
                        let unit = Double(runs.suffix(5).reduce(0, +)) / 7
                        // Every row through the same square finds it again.
                        guard !corners.contains(where: { hypot(Double($0.x - middle), Double($0.y - y)) < unit * 4 }) else { continue }
                        corners.append((middle, y, unit))
                        if corners.filter({ abs($0.unit - unit) < unit * 0.35 }).count >= 3 { return true }
                        if corners.count > 60 { return false }
                    }
                }
            }
            return false
        }
    }
}
