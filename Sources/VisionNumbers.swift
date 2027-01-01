import AppKit

/// Finds the short numbers every reader overlooks. A lone "8" in a table is too
/// little for them to notice, yet leaving it out changes what the table says.
///
/// Shapes the size of a digit that nothing was read from are set side by side
/// as one line, black on white, and read again. In a line they are noticed.
enum MissedNumbers {
    private static let height: CGFloat = 40, gap: CGFloat = 26, rowWidth: CGFloat = 1400

    static func add(to page: TextPage, from image: CGImage, pixels: GrayPixels,
                    read: (CGImage) async -> TextPage) async -> TextPage {
        let boxes = candidates(page, pixels)
        guard !boxes.isEmpty, let (sheet, places) = lineUp(boxes, image, pixels) else { return page }
        var found = [Int: String]()
        for line in await read(sheet).lines {
            for word in line.words {
                // Neighbours are often read as one word, so each character is
                // handed to the shape it stands over.
                for (from, to) in zip(word.stops, word.stops.dropFirst()) {
                    let middle = CGPoint(x: (from.x + to.x) / 2, y: word.box.midY)
                    guard let index = places.firstIndex(where: { $0.insetBy(dx: -gap / 2, dy: -gap / 2).contains(middle) }) else { continue }
                    found[index, default: ""] += line.text(from.offset..<to.offset)
                }
            }
        }
        var page = page
        for (index, text) in found.sorted(by: { $0.key < $1.key }) {
            // Only numbers. Icons read as letters now and then.
            guard text.contains(where: \.isNumber), text.allSatisfy({ $0.isNumber || ".,:%-+".contains($0) }) else { continue }
            page.insert(TextLine(text, pieces: [(text, boxes[index])]))
        }
        return page
    }

    /// Small shapes in the same row as some text, with nothing read from them.
    private static func candidates(_ page: TextPage, _ pixels: GrayPixels) -> [CGRect] {
        let taken = page.lines.map { $0.box.insetBy(dx: -2, dy: -2) }
        let found = pixels.shapes().filter { box in
            guard box.height >= 7, box.height <= 60, box.width <= box.height * 3,
                  // Digits are narrow. Radio buttons and icons are not.
                  box.width < box.height * 0.85 || box.width > box.height * 1.15,
                  !taken.contains(where: { $0.intersects(box) }) else { return false }
            return page.lines.contains { line in
                let shared = min(line.box.maxY, box.maxY) - max(line.box.minY, box.minY)
                return shared > box.height * 0.7 && box.height > line.box.height * 0.4 && box.height < line.box.height * 1.5
            }
        }
        // A picture full of odd shapes is a drawing, not a table.
        return found.count <= 200 ? found : []
    }

    private static func lineUp(_ boxes: [CGRect], _ image: CGImage, _ pixels: GrayPixels) -> (CGImage, [CGRect])? {
        var places = [CGRect](), x = gap, y = gap
        for box in boxes {
            let width = box.width * height / box.height
            if x + width + gap > rowWidth { x = gap; y += height + gap * 1.5 }
            places.append(CGRect(x: x, y: y, width: width, height: height))
            x += width + gap
        }
        let size = CGSize(width: rowWidth, height: y + height + gap)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.interpolationQuality = .high
        for (box, place) in zip(boxes, places) {
            let around = box.insetBy(dx: -2, dy: -2).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let part = image.cropping(to: around) else { continue }
            let scale = place.height / box.height
            let target = CGRect(x: place.minX - (box.minX - around.minX) * scale,
                                y: size.height - place.maxY - (around.maxY - box.maxY) * scale,
                                width: around.width * scale, height: around.height * scale)
            context.saveGState()
            context.clip(to: target)
            context.draw(part, in: target)
            if pixels.isDark(around) { context.invert(target) }
            context.restoreGState()
        }
        return context.makeImage().map { ($0, places) }
    }
}

extension CGContext {
    func invert(_ rect: CGRect) {
        saveGState()
        setBlendMode(.difference)
        setFillColor(gray: 1, alpha: 1)
        fill(rect)
        restoreGState()
    }
}

extension GrayPixels {
    /// By its edge, which is background even when the inside is all ink.
    func isDark(_ box: CGRect) -> Bool {
        let minX = max(0, Int(box.minX)), maxX = min(width, Int(box.maxX)) - 1
        let minY = max(0, Int(box.minY)), maxY = min(height, Int(box.maxY)) - 1
        guard maxX > minX, maxY > minY else { return false }
        var sum = 0, count = 0
        for x in minX...maxX { sum += Int(bytes[minY * width + x]) + Int(bytes[maxY * width + x]); count += 2 }
        for y in minY...maxY { sum += Int(bytes[y * width + minX]) + Int(bytes[y * width + maxX]); count += 2 }
        return sum < count * 110
    }
}

extension TextPage {
    /// Labels with their numbers beside them are sometimes reported as two
    /// columns, one after the other. A column of numbers that lines up with the
    /// column before it is read across instead, so each number follows its label.
    mutating func readAcross() {
        guard table == nil else { return }
        var columns = [[TextLine]]()
        for line in lines {
            if let last = columns.last?.last, line.box.minY > last.box.midY, line.box.minX < last.box.maxX, last.box.minX < line.box.maxX {
                columns[columns.count - 1].append(line)
            } else { columns.append([line]) }
        }
        func share(_ a: TextLine, _ b: TextLine) -> Bool { abs(a.box.midY - b.box.midY) < min(a.box.height, b.box.height) * 0.35 }
        var result = [TextLine](), index = 0
        while index < columns.count {
            let labels = columns[index]
            var rows = labels.map { [$0] }
            index += 1
            while labels.count > 1, index < columns.count {
                let numbers = columns[index]
                let places = numbers.map { number in labels.firstIndex { share($0, number) } }
                guard numbers.count > 1, !places.contains(nil), !(labels + numbers).contains(where: \.wraps),
                      numbers.filter({ $0.string.contains(where: \.isNumber) }).count * 2 > numbers.count else { break }
                for (number, place) in zip(numbers, places) { rows[place!].append(number) }
                index += 1
            }
            result += rows.flatMap { $0 }
        }
        lines = result
    }

    /// Puts a line where it belongs in its row, and in the table if it fills a cell.
    mutating func insert(_ line: TextLine) {
        func inRow(_ other: TextLine) -> Bool {
            let shared = min(other.box.maxY, line.box.maxY) - max(other.box.minY, line.box.minY)
            return shared > min(other.box.height, line.box.height) * 0.6
        }
        let row = lines.indices.filter { inRow(lines[$0]) }
        guard let near = row.min(by: { abs(lines[$0].box.midX - line.box.midX) < abs(lines[$1].box.midX - line.box.midX) }) else { return }
        let left = row.filter { lines[$0].box.maxX <= line.box.minX }.max { lines[$0].box.maxX < lines[$1].box.maxX }
        let index = left.map { $0 + 1 } ?? near
        if let old = table, let r = old.firstIndex(where: { $0.joined().contains(near) }) {
            var grid = old
            // The column whose other cells it lines up with best.
            func distance(_ column: Int) -> CGFloat {
                old.compactMap { $0[column].first }.map { other in
                    let box = lines[other].box
                    return min(abs(box.minX - line.box.minX), abs(box.maxX - line.box.maxX), abs(box.midX - line.box.midX))
                }.min() ?? .infinity
            }
            let empty = grid[r].indices.filter { grid[r][$0].isEmpty }
            let column = empty.min { distance($0) < distance($1) }.flatMap { distance($0) < line.box.height * 2 ? $0 : nil }
            grid = grid.map { row in row.map { cell in cell.map { $0 >= index ? $0 + 1 : $0 } } }
            if let column { grid[r][column] = [index] }
            table = grid
        }
        lines.insert(line, at: index)
    }
}
