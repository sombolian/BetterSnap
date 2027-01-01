import CoreGraphics

/// Readers box their words loosely, each a little differently. This measures
/// where the letters really are, so lines of the same size get boxes of the
/// same height, on their baseline.
extension TextPage {
    mutating func fit(to pixels: GrayPixels) {
        for index in lines.indices where !lines[index].isCode {
            guard let fitted = pixels.fitted(lines[index]) else { continue }
            lines[index] = fitted
        }
    }
}

private extension GrayPixels {
    func fitted(_ line: TextLine) -> TextLine? {
        let around = line.box.insetBy(dx: -2, dy: -line.box.height * 0.12).integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard around.width >= 4, around.height >= 6 else { return nil }
        let left = Int(around.minX), top = Int(around.minY), w = Int(around.width), h = Int(around.height)
        var columns = [Int](repeating: 0, count: w), rows = [Int](repeating: 0, count: h)
        let isClear = bytes.use { gray -> Bool in
            var histogram = [Int](repeating: 0, count: 256)
            for y in 0..<h { for x in 0..<w { histogram[Int(gray[(top + y) * width + left + x])] += 1 } }
            // Letters cover less than half, so the commonest shade is what they stand on.
            var background = 0, most = 0
            for shade in 0..<256 {
                let count = histogram[max(0, shade - 3)...min(255, shade + 3)].reduce(0, +)
                if count > most { (background, most) = (shade, count) }
            }
            // On a photo there is no such shade, and no telling ink from picture.
            guard most * 5 > w * h * 2 else { return false }
            let darkest = histogram.firstIndex { $0 > 0 }!, lightest = histogram.lastIndex { $0 > 0 }!
            let limit = max(24, max(background - darkest, lightest - background) * 2 / 5)
            for y in 0..<h {
                for x in 0..<w where abs(Int(gray[(top + y) * width + left + x]) - background) > limit {
                    columns[x] += 1
                    rows[y] += 1
                }
            }
            return true
        }
        guard isClear else { return nil }

        // Only the rows that belong to this line: the run of ink around its middle.
        let middle = h / 2
        guard let near = (0..<h).filter({ rows[$0] > 0 }).min(by: { abs($0 - middle) < abs($1 - middle) }) else { return nil }
        var first = near, last = near
        func isInk(_ y: Int) -> Bool { rows[y] > 0 }
        // Dots and accents stand apart from their letters by a row or two.
        let gap = max(1, h / 10)
        while let next = (max(0, first - gap - 1)..<first).last(where: isInk) { first = next }
        while let next = ((last + 1)..<min(h, last + gap + 2)).first(where: isInk) { last = next }
        // Most letters stand on the baseline, only a few reach below it. The
        // middle value, because the bar of a 4 or a T outweighs any other row.
        let typical = rows[first...last].sorted()[(last - first) / 2]
        let baseline = (first...last).last { rows[$0] * 5 > typical * 2 } ?? last
        let letters = CGFloat(baseline - first + 1)
        guard letters >= 4, letters > line.box.height * 0.3 else { return nil }
        let y0 = min(CGFloat(first), CGFloat(first) - letters * 0.12), y1 = max(CGFloat(last + 1), CGFloat(baseline + 1) + letters * 0.36)
        let box = CGRect(x: 0, y: CGFloat(top) + y0, width: 0, height: y1 - y0)

        let words = line.words.map { word -> (text: String, box: CGRect) in
            let from = max(0, Int(word.box.minX) - left), to = min(w, Int(word.box.maxX.rounded(.up)) - left)
            let ink = from < to ? (from..<to).filter { columns[$0] > 0 } : []
            let minX = ink.first.map { CGFloat(left + $0) } ?? word.box.minX
            let maxX = ink.last.map { CGFloat(left + $0 + 1) } ?? word.box.maxX
            return (line.text(word.range), CGRect(x: minX, y: box.minY, width: max(1, maxX - minX), height: box.height))
        }
        return TextLine(line.string, pieces: words, wraps: line.wraps, rightToLeft: line.rightToLeft)
    }
}
