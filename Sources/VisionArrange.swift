import CoreGraphics

/// Reading order for lines found by their shape. Pages in Hebrew or Arabic are
/// read from the right column to the left one, and so are the cells of a row.
extension TextPage {
    mutating func arrange() {
        guard lines.count > 1 else { return }
        let toLeft = lines.filter(\.rightToLeft).count * 2 > lines.filter { Alphabet.all(in: $0.string).isEmpty == false }.count
        var grids = [[[Int?]]]()
        let order = Self.ordered(Array(lines.indices), lines.map(\.box), toLeft, &grids)
        var places = [Int: Int]()
        for (new, old) in order.enumerated() { places[old] = new }
        lines = order.map { lines[$0] }
        // The largest one is what "Copy as table" copies.
        table = grids.max { $0.count * $0[0].count < $1.count * $1[0].count }.map { grid in
            grid.map { row in row.map { cell in cell.flatMap { places[$0] }.map { [$0] } ?? [] } }
        }
        markWraps()
    }

    /// Cuts the page along its widest empty strip, again and again.
    private static func ordered(_ ids: [Int], _ boxes: [CGRect], _ toLeft: Bool, _ grids: inout [[[Int?]]]) -> [Int] {
        guard ids.count > 1 else { return ids }
        if let grid = grid(ids, boxes, toLeft) {
            grids.append(grid)
            return grid.flatMap { $0.compactMap { $0 } }
        }
        // A table is one piece, whatever stands above and below it.
        if let rows = tableRows(ids, boxes, toLeft) {
            let inside = Set(rows), top = rows.map { boxes[$0].midY }.min()!
            let others = ids.filter { !inside.contains($0) }
            return [others.filter { boxes[$0].midY < top }, rows, others.filter { boxes[$0].midY >= top }].flatMap { ordered($0, boxes, toLeft, &grids) }
        }
        let height = ids.map { boxes[$0].height }.sorted()[ids.count / 2]
        /// The middle of the widest strip that nothing reaches into.
        func cut(_ from: (CGRect) -> CGFloat, _ to: (CGRect) -> CGFloat, atLeast: CGFloat) -> CGFloat? {
            var best: (gap: CGFloat, at: CGFloat)?
            var reach = -CGFloat.infinity
            for id in ids.sorted(by: { from(boxes[$0]) < from(boxes[$1]) }) {
                let gap = from(boxes[id]) - reach
                if gap.isFinite, gap >= atLeast, gap > (best?.gap ?? -.infinity) + 0.5 { best = (gap, reach + gap / 2) }
                reach = max(reach, to(boxes[id]))
            }
            return best?.at
        }
        /// Lines that follow each other closely. The times in a chat don't.
        func isColumn(_ part: [Int]) -> Bool {
            let sorted = part.map { boxes[$0] }.sorted { $0.minY < $1.minY }
            let gaps = zip(sorted, sorted.dropFirst()).map { $1.minY - $0.maxY }.sorted()
            return !gaps.isEmpty && gaps[gaps.count / 2] < height * 4
        }
        let x = cut(\.minX, \.maxX, atLeast: height * 1.2)
        func besideEachOther(_ x: CGFloat) -> [[Int]] {
            let left = ids.filter { boxes[$0].midX < x }, right = ids.filter { boxes[$0].midX >= x }
            return toLeft ? [right, left] : [left, right]
        }
        if let x, besideEachOther(x).allSatisfy(isColumn) { return besideEachOther(x).flatMap { ordered($0, boxes, toLeft, &grids) } }
        if let y = cut(\.minY, \.maxY, atLeast: -height * 0.25) {
            let above = ids.filter { boxes[$0].midY < y }, below = ids.filter { boxes[$0].midY >= y }
            if !above.isEmpty, !below.isEmpty { return [above, below].flatMap { ordered($0, boxes, toLeft, &grids) } }
        }
        if let x { return besideEachOther(x).flatMap { ordered($0, boxes, toLeft, &grids) } }
        return ids.sorted { a, b in
            let p = boxes[a], q = boxes[b]
            if min(p.maxY, q.maxY) - max(p.minY, q.minY) > min(p.height, q.height) * 0.5 { return toLeft ? p.minX > q.minX : p.minX < q.minX }
            return p.minY < q.minY
        }
    }

    private static func rows(_ ids: [Int], _ boxes: [CGRect]) -> [[Int]] {
        var rows = [[Int]]()
        for id in ids.sorted(by: { boxes[$0].midY < boxes[$1].midY }) {
            if let last = rows.last?.last, min(boxes[last].maxY, boxes[id].maxY) - max(boxes[last].minY, boxes[id].minY) > min(boxes[last].height, boxes[id].height) * 0.6 {
                rows[rows.count - 1].append(id)
            } else { rows.append([id]) }
        }
        return rows
    }

    /// The longest run of rows that line up in columns, if it is not all there is.
    private static func tableRows(_ ids: [Int], _ boxes: [CGRect], _ toLeft: Bool) -> [Int]? {
        let rows = rows(ids, boxes)
        var best = [[Int]](), start = 0
        while start < rows.count {
            guard rows[start].count > 1 else { start += 1; continue }
            var end = start + 1
            while end < rows.count, rows[end].count > 1, grid(rows[start...end].flatMap { $0 }, boxes, toLeft) != nil || end == start + 1 { end += 1 }
            while end > start + 1, grid(rows[start..<end].flatMap { $0 }, boxes, toLeft) == nil { end -= 1 }
            if end - start > max(1, best.count) { best = Array(rows[start..<end]) }
            start = max(end, start + 1)
        }
        return best.isEmpty || best.count == rows.count ? nil : best.flatMap { $0 }
    }

    /// Rows of cells that line up in columns, or nil. Two columns of running text
    /// line up as well, but their lines are long.
    private static func grid(_ ids: [Int], _ boxes: [CGRect], _ toLeft: Bool) -> [[Int?]]? {
        let rows = rows(ids, boxes)
        let count = rows.map(\.count).max() ?? 0
        guard count > 1, rows.count > (count > 2 ? 1 : 2) else { return nil }
        var columns = [ClosedRange<CGFloat>]()
        let full = rows.filter { $0.count == count }
        guard full.count * 2 >= rows.count, full.count > 1 else { return nil }
        for index in 0..<count {
            let cells = full.map { row in boxes[row.sorted { boxes[$0].minX < boxes[$1].minX }[index]] }
            columns.append(cells.map(\.minX).min()!...cells.map(\.maxX).max()!)
        }
        guard zip(columns, columns.dropFirst()).allSatisfy({ $0.upperBound < $1.lowerBound }) else { return nil }
        if count == 2 {
            let long = full.joined().filter { boxes[$0].width > boxes[$0].height * 12 }.count
            guard long * 3 < full.count * 2 else { return nil }
        }
        var grid = [[Int?]]()
        for row in rows {
            var cells = [Int?](repeating: nil, count: count)
            for id in row {
                guard let column = columns.firstIndex(where: { $0.contains(boxes[id].midX) }), cells[column] == nil else { return nil }
                cells[column] = id
            }
            grid.append(toLeft ? cells.reversed() : cells)
        }
        return grid
    }

    /// A line goes on in the next one when the next word had no room left in it.
    private mutating func markWraps() {
        let cells = Set((table ?? []).flatMap { $0.flatMap { $0 } })
        func isNext(_ index: Int) -> Bool {
            let a = lines[index], b = lines[index + 1]
            guard a.rightToLeft == b.rightToLeft, !a.isCode, !b.isCode, !cells.contains(index), !cells.contains(index + 1) else { return false }
            let height = min(a.box.height, b.box.height)
            return max(a.box.height, b.box.height) < height * 1.6 && b.box.minY - a.box.maxY < height * 1.1 && b.box.minY > a.box.midY
                && abs(a.rightToLeft ? a.box.maxX - b.box.maxX : a.box.minX - b.box.minX) < height * 0.8
        }
        var start = 0
        while start < lines.count {
            var end = start
            while end + 1 < lines.count, isNext(end) { end += 1 }
            if end > start, lines[start...end].contains(where: { !$0.wraps }) {
                let block = lines[start...end].reduce(CGRect.null) { $0.union($1.box) }
                let isFull = (start..<end).map { index -> Bool in
                    let line = lines[index], room = line.rightToLeft ? line.box.minX - block.minX : block.maxX - line.box.maxX
                    // Two lines alone could as well be a list, unless they are long.
                    guard let word = lines[index + 1].words.first, line.box.width > line.box.height * (end - start > 1 ? 8 : 14) else { return false }
                    return word.box.width + line.box.height * 0.2 > room
                }
                // In running text only the end of a paragraph leaves room, and it
                // has a full stop. Otherwise these are lines of their own. The first
                // one may be a heading.
                let isRunning = zip(start..<end, isFull).allSatisfy { index, full in
                    full || (index == start && end - start > 1) || lines[index].string.last.map { ".?!:؟।…".contains($0) } == true
                }
                for (index, full) in zip(start..<end, isFull) where isRunning && full {
                    // A new sentence that starts with a capital after no full stop is a new line.
                    let next = lines[index + 1].string.first { $0.isLetter }
                    if next?.isUppercase == true, lines[index].string.last?.isPunctuation != true { continue }
                    lines[index].wraps = true
                }
            }
            start = end + 1
        }
    }
}
