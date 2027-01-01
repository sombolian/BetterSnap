import Accelerate
import CoreGraphics

/// A line of text the way the network wants it: 80 pixels high, dark letters on
/// white, from -1 to 1. Also knows where the words are.
struct LinePicture {
    static let height = LineNetwork.height
    /// The network was made for lines up to this width.
    static let longest = 2048
    /// Row by row, 80 x width.
    let pixels: [Float]
    let width: Int
    /// Pixels here for each pixel of the picture it came from.
    let scale: CGFloat
    /// Stretches of ink between empty columns: letters, or several that touch.
    let letters: [Range<Int>]
    /// The same, joined where the gap is narrower than a space.
    let words: [Range<Int>]
    /// The most ink in each column, 0 to 1.
    let ink: [Float]

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        guard w > 1, h > 4, let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        // Where a picture is see-through, assume paper.
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var histogram = [Int](repeating: 0, count: 256)
        for i in 0..<(w * h) { histogram[Int(bytes[i])] += 1 }
        /// The value that `share` of all pixels stay below.
        func value(_ share: Double) -> Float {
            var left = Int(Double(w * h) * share)
            return Float(histogram.firstIndex { left -= $0; return left < 0 } ?? 255)
        }
        // Letters cover less than half of their box, so the middle value is paper.
        let paper = value(0.5), low = value(0.002), high = value(0.998)
        let pen = paper - low > high - paper ? low : high
        guard abs(pen - paper) > 12 else { return nil }
        // Grey or coloured text becomes black on white.
        let factor = 2 / (paper - pen)
        var values = [Float](repeating: 0, count: w * h)
        withExtendedLifetime(context) {
            for i in 0..<(w * h) { values[i] = min(1, max(-1, (Float(bytes[i]) - pen) * factor - 1)) }
        }
        let wanted = CGFloat(w) * CGFloat(Self.height) / CGFloat(h)
        width = max(16, (Int(wanted.rounded()) + 3) / 4 * 4)
        scale = CGFloat(width) / CGFloat(w)
        pixels = Self.resized(values, w, h, to: width, Self.height)
        var ink = [Float](repeating: 0, count: width)
        // The lines above and below may reach into the room around this one.
        for y in 13..<(Self.height - 13) { for x in 0..<width { ink[x] = max(ink[x], (1 - pixels[y * width + x]) / 2) } }
        self.ink = ink
        letters = Self.letters(ink)
        words = Self.words(letters)
        guard !words.isEmpty else { return nil }
    }

    private static func letters(_ ink: [Float]) -> [Range<Int>] {
        var letters = [Range<Int>](), start: Int?
        for x in 0...ink.count {
            let inked = x < ink.count && ink[x] > 0.25
            if inked, start == nil { start = x }
            if !inked, let from = start { letters.append(from..<x); start = nil }
        }
        return letters
    }

    private static func words(_ letters: [Range<Int>]) -> [Range<Int>] {
        guard !letters.isEmpty else { return [] }
        // Gaps come in two sizes, between letters and between words. How wide
        // they are depends on the font, so look for the emptiest place between.
        let gaps: [Double] = zip(letters, letters.dropFirst()).map { Double($1.lowerBound - $0.upperBound) }
        // In a typewriter font letters stand far apart, and words much further.
        // Where letters touch, the few gaps left are wide as well, but all alike.
        let usual = gaps.isEmpty ? 0 : gaps.sorted()[gaps.count / 2], size = letters.map(\.count).sorted()[letters.count / 2]
        let isTypewriter = usual > 6 && size < 45 && gaps.max()! >= usual * 2.5
        let middle = isTypewriter ? usual * 2 : 9, most = isTypewriter ? usual * 3 : 16
        let sorted: [Double] = ([3, most] + gaps.map { min(most, max(3, $0)) }).sorted()
        var limit = middle, best = -Double.infinity
        for (narrow, wide) in zip(sorted, sorted.dropFirst()) {
            let place = (narrow + wide) / 2, room = wide - narrow - abs(place - middle) / 2
            if room > best { best = room; limit = place }
        }
        var result = Array(letters.prefix(1))
        for (letter, gap) in zip(letters.dropFirst(), gaps) {
            if gap < limit { result[result.count - 1] = result.last!.lowerBound..<letter.upperBound } else { result.append(letter) }
        }
        // What is too long for the network is cut between two letters. The
        // parts touch, which tells them from words.
        return result.flatMap { word in
            var parts = [Range<Int>](), start = word.lowerBound
            while word.upperBound - start > longest {
                let end = letters.last { $0.lowerBound > start && $0.lowerBound <= start + longest }?.lowerBound ?? start + longest
                parts.append(start..<end)
                start = end
            }
            return parts + [start..<word.upperBound]
        }
    }

    /// Cubic, and averaging when it gets smaller. The network was made for pictures scaled like this.
    private static func resized(_ source: [Float], _ w: Int, _ h: Int, to width: Int, _ height: Int) -> [Float] {
        func weights(_ from: Int, _ to: Int) -> [(first: Int, weights: [Float])] {
            let ratio = Double(from) / Double(to), reach = max(1, ratio)
            func curve(_ v: Double) -> Double {
                let x = abs(v)
                return x < 1 ? (1.5 * x - 2.5) * x * x + 1 : x < 2 ? ((-0.5 * x + 2.5) * x - 4) * x + 2 : 0
            }
            return (0..<to).map { i in
                let middle = (Double(i) + 0.5) * ratio
                let first = max(0, Int(middle - 2 * reach + 0.5)), last = min(from, Int(middle + 2 * reach + 0.5))
                let values = (first..<max(first + 1, last)).map { curve((Double($0) + 0.5 - middle) / reach) }, sum = values.reduce(0, +)
                return (first, values.map { Float($0 / sum) })
            }
        }
        var wide = [Float](repeating: 0, count: width * h), result = [Float](repeating: 0, count: width * height)
        let across = weights(w, width), down = weights(h, height)
        source.withUnsafeBufferPointer { source in
            for y in 0..<h {
                for x in 0..<width {
                    var sum: Float = 0
                    let (first, weights) = across[x]
                    for k in weights.indices { sum += source[y * w + first + k] * weights[k] }
                    wide[y * width + x] = sum
                }
            }
        }
        wide.withUnsafeBufferPointer { wide in
            result.withUnsafeMutableBufferPointer { result in
                for y in 0..<height {
                    for (k, weight) in down[y].weights.enumerated() {
                        vDSP_vsma(wide.baseAddress! + (down[y].first + k) * width, 1, [weight], result.baseAddress! + y * width, 1,
                                  result.baseAddress! + y * width, 1, vDSP_Length(width))
                    }
                }
                vDSP_vclip(result.baseAddress!, 1, [-1], [1], result.baseAddress!, 1, vDSP_Length(width * height))
            }
        }
        return result
    }
}
