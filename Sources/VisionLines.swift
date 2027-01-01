import CoreGraphics

/// A line of text found by its shape, before anything is read.
struct FoundLine {
    let box: CGRect
    /// Its words from left to right, parted where the gaps are wide.
    let words: [CGRect]
    let onDark: Bool
    /// Strokes side by side with a gap between them. A word has several, an icon few.
    var strokes = 0
    /// How much of the box is plain ground or plain ink, 0 to 1. Little in a photo.
    var ground = 1.0

    /// Whether it is writing for sure. An icon or a bit of a photo is not.
    var looksWritten: Bool {
        // Across a photo only a long row of strokes is beyond doubt.
        ground > 0.35 ? strokes >= 4 && box.width > box.height * 2.5 : box.width > box.height * 5 && strokes >= Int(box.width / box.height)
    }
}

extension GrayPixels {
    /// `pieces` are the boxes of `textBoxes()`. Pieces of one row belong together
    /// unless the space between them is wider than any space between words.
    func lines(_ pieces: [CGRect]) -> [FoundLine] {
        var rows = [CGRect]()
        for piece in pieces.sorted(by: { $0.minX < $1.minX }) {
            var box = piece
            while let near = rows.firstIndex(where: { row in
                let shared = min(row.maxY, box.maxY) - max(row.minY, box.minY)
                return shared > min(row.height, box.height) * 0.5
                    && max(row.minX, box.minX) - min(row.maxX, box.maxX) < min(row.height, box.height) * 1.3
            }) { box = box.union(rows.remove(at: near)) }
            rows.append(box)
        }
        return rows.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }.map(line)
    }

    /// Adds headings to the boxes of `textBoxes()`. That looks for strokes close
    /// together, and in large type they are far apart. Seen from further away
    /// they are close again.
    func withLargeType(_ boxes: [CGRect]) -> [CGRect] {
        var result = boxes, page = self, scale: CGFloat = 1
        while scale < 8, let smaller = page.halved() {
            page = smaller
            scale *= 2
            for small in page.textBoxes() {
                let box = CGRect(x: small.minX * scale, y: small.minY * scale, width: small.width * scale, height: small.height * scale)
                guard box.height >= 24 else { continue }
                let inside = result.filter { $0.intersection(box).width > $0.width * 0.6 && $0.intersection(box).height > $0.height * 0.6 }
                // Small print beside an icon stays as it is, and so does a line
                // that was found already, down to its last letter.
                guard !inside.contains(where: { $0.height < box.height * 0.6 && line(in: $0).looksWritten }),
                      box.width - inside.reduce(0, { $0 + $1.width }) > box.height * 0.5, line(in: box).looksWritten else { continue }
                result.removeAll { inside.contains($0) }
                result.append(box)
            }
        }
        return result
    }

    /// Half as wide and high, each pixel the average of four.
    private func halved() -> GrayPixels? {
        let w = width / 2, h = height / 2
        guard w > 40, h > 20, let half = PageBuffer(w * h) else { return nil }
        bytes.use { from in
            half.use { to in
                for y in 0..<h {
                    let a = from + y * 2 * width, b = a + width, row = to + y * w
                    for x in 0..<w { row[x] = UInt8((Int(a[x * 2]) + Int(a[x * 2 + 1]) + Int(b[x * 2]) + Int(b[x * 2 + 1]) + 2) / 4) }
                }
            }
        }
        return GrayPixels(half, w, h)
    }

    /// Splits a line at its wide gaps. Letters leave gaps too, but small ones
    /// that are all alike.
    private func line(in box: CGRect) -> FoundLine {
        let isOnDark = isDark(box.insetBy(dx: -2, dy: -2))
        let left = max(0, Int(box.minX)), right = min(width, Int(box.maxX.rounded(.up)))
        let top = max(0, Int(box.minY)), bottom = min(height, Int(box.maxY.rounded(.up)))
        guard right - left > 4, bottom - top > 4 else { return FoundLine(box: box, words: [box], onDark: isOnDark) }
        let (isInk, ground, paper, limit) = bytes.use { gray -> ([Bool], Double, Int, Int) in
            var histogram = [Int](repeating: 0, count: 256)
            for y in top..<bottom { for x in left..<right { histogram[Int(gray[y * width + x])] += 1 } }
            let paper = histogram.indices.max { histogram[$0] < histogram[$1] }!
            let darkest = histogram.firstIndex { $0 > 0 }!, lightest = histogram.lastIndex { $0 > 0 }!
            let limit = max(20, max(paper - darkest, lightest - paper) * 3 / 10)
            // Bold type leaves little ground, but has one color itself. A photo has many.
            func near(_ level: Int) -> Int { histogram[max(0, level - 10)...min(255, level + 10)].reduce(0, +) }
            let ink = histogram.indices.filter { abs($0 - paper) > max(limit, 60) }.max { histogram[$0] < histogram[$1] }
            let plain = near(paper) + (ink.map(near) ?? 0)
            return ((left..<right).map { x in (top..<bottom).contains { abs(Int(gray[$0 * width + x]) - paper) > limit } },
                    Double(plain) / Double((right - left) * (bottom - top)), paper, limit)
        }
        // No plain ground, so this lies on a photo. Strokes are counted by how
        // often light and dark change along the line, where that is least.
        guard ground > 0.35 || box.width < box.height * 5 else {
            return FoundLine(box: box, words: [box], onDark: isOnDark, strokes: changes(left..<right, top..<bottom), ground: ground)
        }
        var strokes = [Range<Int>]()
        for (x, ink) in isInk.enumerated() where ink {
            if let last = strokes.last, last.upperBound == x { strokes[strokes.count - 1] = last.lowerBound..<(x + 1) }
            else { strokes.append(x..<(x + 1)) }
        }
        // In bold type the letters touch, and some scripts join all of them.
        let count = strokes.count < 4 && box.width > box.height * 2.5 ? max(strokes.count, changes(left..<right, top..<bottom)) : strokes.count
        guard strokes.count > 1 else { return FoundLine(box: box, words: [box], onDark: isOnDark, strokes: count, ground: ground) }
        let gaps = zip(strokes, strokes.dropFirst()).map { $1.lowerBound - $0.upperBound }
        let usual = CGFloat(gaps.sorted()[gaps.count / 2]), wide = max(CGFloat(bottom - top) * 0.25, usual * 2, 2.5)
        var result = [strokes[0]]
        for (gap, stroke) in zip(gaps, strokes.dropFirst()) {
            if CGFloat(gap) >= wide { result.append(stroke) }
            else { result[result.count - 1] = result[result.count - 1].lowerBound..<stroke.upperBound }
        }
        let words = result.map { range -> CGRect in
            // As high as its own ink, which tells an icon from a letter.
            let rows = bytes.use { gray in
                (top..<bottom).filter { y in range.contains { abs(Int(gray[y * width + left + $0]) - paper) > limit } }
            }
            return CGRect(x: left + range.lowerBound, y: rows.first ?? top, width: range.count, height: (rows.last ?? bottom - 1) - (rows.first ?? top) + 1)
        }
        return FoundLine(box: box, words: words, onDark: isOnDark, strokes: count, ground: ground)
    }

    /// Letters go up and down all through the middle of a line. A branch or the
    /// edge of a roof does so only here and there.
    private func changes(_ columns: Range<Int>, _ rows: Range<Int>) -> Int {
        bytes.use { gray in
            let middle = rows.lowerBound + rows.count / 4..<max(rows.lowerBound + rows.count / 4 + 1, rows.upperBound - rows.count / 4)
            let counts = middle.map { y -> Int in
                var count = 0, direction = 0
                for x in columns.dropLast(2) {
                    let step = Int(gray[y * width + x + 2]) - Int(gray[y * width + x]), now = step > 40 ? 1 : step < -40 ? -1 : 0
                    if now != 0, now != direction { count += 1; direction = now }
                }
                return count / 2
            }.sorted()
            return counts[counts.count / 4]
        }
    }
}
