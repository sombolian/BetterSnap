import CoreGraphics
import Foundation

/// Joins successive views of one region that is being scrolled down.
final class ScrollStitcher {
    enum Step: Equatable {
        case first
        case added(Int)
        case duplicate
        case noMatch
        case limit
        case invalid
    }

    private let pixelLimit: Int
    private let heightLimit: Int
    /// Columns at the right where a scroll bar may be, in pixels.
    private let edge: Int
    private var previous: Profile?
    private var pixels = Data()
    /// Of the first frame, so the result keeps the display's own colours.
    private var colors = ScrollStitcher.sRGB
    private(set) var width = 0
    private(set) var height = 0
    private(set) var count = 0

    init(scale: CGFloat = 1, pixelLimit: Int = 56_000_000, heightLimit: Int = 32_000) {
        edge = Int(18 * scale)
        self.pixelLimit = pixelLimit
        self.heightLimit = heightLimit
    }

    /// A suggested distance is only a tie breaker for visually repetitive pages.
    /// A mismatch never mutates the accumulated capture.
    func append(_ image: CGImage, suggestedDistance: Int? = nil) -> Step {
        let w = image.width, h = image.height
        guard w >= 32, h >= 64, previous == nil || (width == w && previous?.height == h) else { return .invalid }
        guard h <= heightLimit, w <= pixelLimit / h else { return .limit }
        guard let next = Profile(image) else { return .invalid }

        let newHeight: Int, seam: Int, step: Step
        if let previous {
            switch previous.compare(to: next, preferred: suggestedDistance) {
            case .duplicate:
                // The page stands still. Its scroll bar may have faded by now.
                let overlap = EdgeOverlap(old: pixels, new: image, colors: colors, top: height - h, height: height, edge: edge)
                pixels.withUnsafeMutableBytes { if let base = $0.baseAddress { overlap?.removeScrollBar(from: base, seam: h) } }
                return .duplicate
            case .noMatch: return .noMatch
            case .match(let distance, let join):
                newHeight = height + distance
                seam = join
                step = .added(distance)
            }
        } else {
            newHeight = h
            seam = 0
            step = .first
            if let space = image.colorSpace, space.model == .rgb { colors = space }
        }
        guard newHeight <= heightLimit, w <= pixelLimit / newHeight else { return .limit }

        // Replace the tail after a matched interior seam. This keeps the first
        // header and only the latest footer, even on pages with sticky bars.
        let rows = h - seam, bytes = w * 4
        guard let strip = image.cropping(to: CGRect(x: 0, y: seam, width: w, height: rows)) else { return .invalid }
        let overlap = previous == nil ? nil : EdgeOverlap(old: pixels, new: image, colors: colors, top: newHeight - h, height: height, edge: edge)
        pixels.count = newHeight * bytes
        let drawn = pixels.withUnsafeMutableBytes { storage -> Bool in
            guard let base = storage.baseAddress,
                  let context = Self.context(base.advanced(by: (newHeight - rows) * bytes), w, rows, colors) else { return false }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(strip, in: CGRect(x: 0, y: 0, width: w, height: rows))
            overlap?.removeScrollBar(from: base, seam: seam)
            return true
        }
        guard drawn else {
            pixels.count = height * bytes
            return .invalid
        }
        width = w
        height = newHeight
        previous = next
        count += 1
        return step
    }

    func image() -> CGImage? {
        guard count > 0, let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: colors, bitmapInfo: CGBitmapInfo(rawValue: Self.format), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    /// No alpha: a screen has nothing to see through.
    private static let format = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    private static func context(_ base: UnsafeMutableRawPointer, _ width: Int, _ height: Int,
                                _ space: CGColorSpace = ScrollStitcher.sRGB) -> CGContext? {
        CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: space, bitmapInfo: format)
    }

    /// A scroll bar moves against the page, so every part of the page it covers
    /// is seen uncovered in the view before or after. Where two views agree on
    /// a row but not on its right edge, the plainer edge is the page.
    private struct EdgeOverlap {
        /// One column of page left of the edge, then the edge.
        let columns: Int
        let width: Int
        /// The first row both views show, in the joined picture, and how many follow.
        let top: Int
        let rows: Int
        private let old: [UInt8]
        private let new: [UInt8]

        init?(old pixels: Data, new image: CGImage, colors: CGColorSpace, top: Int, height: Int, edge: Int) {
            let columns = edge + 1, rows = height - top, width = image.width
            guard edge > 0, columns * 4 < width, rows > 0,
                  let part = image.cropping(to: CGRect(x: width - columns, y: 0, width: columns, height: rows)) else { return nil }
            var before = [UInt8](repeating: 0, count: columns * rows * 4), after = before
            pixels.withUnsafeBytes { source in
                before.withUnsafeMutableBytes { target in
                    for row in 0..<rows {
                        let from = ((top + row) * width + width - columns) * 4
                        target.baseAddress!.advanced(by: row * columns * 4)
                            .copyMemory(from: source.baseAddress!.advanced(by: from), byteCount: columns * 4)
                    }
                }
            }
            let drawn = after.withUnsafeMutableBytes { target -> Bool in
                guard let context = ScrollStitcher.context(target.baseAddress!, columns, rows, colors) else { return false }
                context.interpolationQuality = .none
                context.draw(part, in: CGRect(x: 0, y: 0, width: columns, height: rows))
                return true
            }
            guard drawn else { return nil }
            (old, new, self.columns, self.width, self.top, self.rows) = (before, after, columns, width, top, rows)
        }

        func removeScrollBar(from base: UnsafeMutableRawPointer, seam: Int) {
            for row in 0..<rows {
                let start = row * columns * 4
                // Different pages under it, such as a sticky header: leave it.
                guard (0..<3).allSatisfy({ abs(Int(old[start + $0]) - Int(new[start + $0])) <= 6 }) else { continue }
                func unevenness(_ bytes: [UInt8]) -> Int {
                    var sum = 0
                    for column in 1..<columns {
                        for channel in 0..<3 { sum += abs(Int(bytes[start + column * 4 + channel]) - Int(bytes[start + channel])) }
                    }
                    return sum
                }
                let shown = row < seam ? old : new, other = row < seam ? new : old
                guard unevenness(other) + columns * 3 < unevenness(shown) else { continue }
                let target = base.advanced(by: ((top + row) * width + width - columns) * 4)
                other.withUnsafeBytes { target.copyMemory(from: $0.baseAddress!.advanced(by: start), byteCount: columns * 4) }
            }
        }
    }

    /// A thin copy of the screenshot. Preserve every vertical pixel but
    /// collapse columns to keep matching independent of display width.
    private struct Profile {
        static let columns = 64
        let height: Int
        let rgb: [UInt8]

        init?(_ image: CGImage) {
            let h = image.height
            var samples = [UInt8](repeating: 0, count: Self.columns * h * 4)
            let success = samples.withUnsafeMutableBytes { buffer -> Bool in
                guard let base = buffer.baseAddress,
                      let context = ScrollStitcher.context(base, Self.columns, h) else { return false }
                context.interpolationQuality = .low
                context.draw(image, in: CGRect(x: 0, y: 0, width: Self.columns, height: h))
                return true
            }
            guard success else { return nil }
            height = h
            rgb = samples
        }

        enum Match {
            case duplicate, noMatch
            case match(distance: Int, join: Int)
        }

        @inline(__always)
        func difference(_ offset: Int, _ other: Profile, _ otherOffset: Int) -> Int {
            let r = abs(Int(rgb[offset]) - Int(other.rgb[otherOffset]))
            let g = abs(Int(rgb[offset + 1]) - Int(other.rgb[otherOffset + 1]))
            let b = abs(Int(rgb[offset + 2]) - Int(other.rgb[otherOffset + 2]))
            return max(r, g, b)
        }

        /// Sample moving edges, excluding static chrome, flat margins and the
        /// outer scroll bar. Using only changed columns avoids accepting two
        /// unrelated pages just because their backgrounds are both white.
        private struct Anchor {
            let row: Int
            let offset: Int
            let tolerance: Int
        }

        func compare(to next: Profile, preferred: Int?) -> Match {
            let stride = Self.columns * 4
            var anchors = [Anchor]()
            var changedRows = 0
            var bottom = height
            for y in 1..<(height - 1) {
                var changed = 0
                for x in 2..<(Self.columns - 2) {
                    let offset = y * stride + x * 4
                    let change = difference(offset, next, offset)
                    guard change >= 7 else { continue }
                    changed += 1
                    let edge = max(next.difference(offset, next, offset - stride),
                                   next.difference(offset, next, offset + stride))
                    guard edge >= 4 else { continue }
                    anchors.append(Anchor(row: y, offset: offset, tolerance: min(20, max(5, change / 4))))
                }
                if changed > 0 { changedRows += 1; bottom = y + 2 }
            }
            guard changedRows >= max(4, height / 150) else { return .duplicate }
            guard anchors.count >= 8 else { return .noMatch }
            // Bound work on long 5K screens and images dense with fine edges.
            if anchors.count > 840 {
                let total = anchors.count
                anchors = (0..<840).map { anchors[$0 * total / 840] }
            }
            let minSupport = min(32, max(7, anchors.count / 12))
            let maxShift = height - max(24, height / 7)
            var candidates = [(shift: Int, score: Int, first: Int, last: Int)]()
            for shift in 1...maxShift {
                let delta = shift * stride
                var examined = 0
                var support = 0
                var score = 0
                var first = height
                var last = 0
                for anchor in anchors {
                    guard anchor.row + shift < bottom - 1 else { break }
                    examined += 1
                    let residual = difference(anchor.offset + delta, next, anchor.offset)
                    guard residual <= anchor.tolerance else { continue }
                    // Verify the vertical neighborhood as well as the center,
                    // so a single row of repeated text cannot dominate a match.
                    let above = difference(anchor.offset + delta - stride, next, anchor.offset - stride)
                    let below = difference(anchor.offset + delta + stride, next, anchor.offset + stride)
                    guard above + below <= 3 * anchor.tolerance else { continue }
                    support += 1
                    score += 24 - min(18, residual + (above + below) / 2)
                    first = min(first, anchor.row)
                    last = max(last, anchor.row)
                }
                guard support >= minSupport, support * 100 >= examined * 60, last - first >= 5 else { continue }
                candidates.append((shift, score, first, last))
            }
            guard var best = candidates.max(by: { $0.score < $1.score }) else { return .noMatch }
            // Repeating tables may yield multiple near-perfect offsets. Only
            // prefer the expected wheel distance when there is actual support.
            if let preferred, let closest = candidates.min(by: {
                abs($0.shift - preferred) < abs($1.shift - preferred)
            }), abs(closest.shift - preferred) <= 2, closest.score * 10 >= best.score * 6 {
                best = closest
            }
            let middle = (best.first + best.last) / 2
            let radius = min((best.last - best.first) / 2, 64)
            var cut = middle
            var minError = Int.max
            for y in (middle - radius)...(middle + radius) {
                var error = abs(y - middle)
                for x in 2..<(Self.columns - 2) {
                    let index = y * stride + x * 4
                    error += difference(index + best.shift * stride, next, index)
                }
                if error < minError { minError = error; cut = y }
            }
            return .match(distance: best.shift, join: cut)
        }
    }
}
