import AppKit

/// Reads the lines a first look left out. In a large picture with little text,
/// readers can lose all of it: 11 pixel text in the corner of a 1440p window
/// came back empty. Cut out and enlarged, the same lines read without a fault.
enum MissedLines {
    static func add(to page: TextPage, from image: CGImage, boxes: [CGRect],
                    read: @escaping (CGImage) async -> TextPage) async -> TextPage {
        let areas = areas(page, boxes, CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !areas.isEmpty else { return page }
        let found = await withTaskGroup(of: (Int, [TextLine]).self) { group in
            for (index, area) in areas.enumerated() {
                group.addTask {
                    guard !Task.isCancelled, let (part, scale) = enlarged(image, area) else { return (index, []) }
                    return (index, await read(part).lines.map { $0.placed(at: area.box.origin, scale: scale) })
                }
            }
            return await group.reduce(into: [Int: [TextLine]]()) { $0[$1.0] = $1.1 }
        }
        var page = page
        for index in areas.indices {
            let known = page.lines.map(\.box)
            page.insert(block: (found[index] ?? []).filter { line in
                // What was read before stays as it was.
                !known.contains { $0.contains(CGPoint(x: line.box.midX, y: line.box.midY)) || line.box.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            })
        }
        return page
    }

    private struct Area {
        var box: CGRect
        var textHeight: CGFloat
    }

    /// Unread boxes that look like lines of text, gathered into blocks.
    private static func areas(_ page: TextPage, _ boxes: [CGRect], _ whole: CGRect) -> [Area] {
        let read = page.lines.map(\.box)
        var areas = [Area]()
        for box in boxes where box.width > box.height * 2.5 && box.height < 60 {
            guard !read.contains(where: { $0.intersects(box) }) else { continue }
            var area = Area(box: box, textHeight: box.height)
            // Joining two blocks can bring a third within reach.
            while let near = areas.firstIndex(where: {
                let reach = max($0.textHeight, area.textHeight)
                return $0.box.insetBy(dx: -reach * 3, dy: -reach * 2).intersects(area.box)
            }) {
                let other = areas.remove(at: near)
                area.box = area.box.union(other.box)
                area.textHeight = max(area.textHeight, other.textHeight)
            }
            areas.append(area)
        }
        // A photo is full of edges that are no letters. Eight blocks are enough.
        return areas.sorted { $0.box.width * $0.box.height > $1.box.width * $1.box.height }.prefix(8).map {
            Area(box: $0.box.insetBy(dx: -$0.textHeight, dy: -$0.textHeight).integral.intersection(whole), textHeight: $0.textHeight)
        }
    }

    /// Letters about 24 pixels tall are what readers do best with.
    private static func enlarged(_ image: CGImage, _ area: Area) -> (CGImage, CGFloat)? {
        let scale = min(3, max(1, (24 / area.textHeight).rounded()))
        guard let part = image.cropping(to: area.box) else { return nil }
        guard scale > 1 else { return (part, 1) }
        let width = Int(area.box.width * scale), height = Int(area.box.height * scale)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        context?.interpolationQuality = .high
        context?.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context?.makeImage().map { ($0, scale) }
    }
}

extension TextLine {
    /// The same line in the picture its part was cut from.
    func placed(at origin: CGPoint, scale: CGFloat = 1) -> TextLine {
        TextLine(string, pieces: words.map { word in
            (text(word.range), CGRect(x: origin.x + word.box.minX / scale, y: origin.y + word.box.minY / scale,
                                      width: word.box.width / scale, height: word.box.height / scale))
        }, wraps: wraps, rightToLeft: rightToLeft, isCode: isCode)
    }
}

extension TextPage {
    /// Puts a block of lines where a reader would come to it.
    mutating func insert(block: [TextLine]) {
        guard let first = block.first else { return }
        let box = block.reduce(CGRect.null) { $0.union($1.box) }
        func isAbove(_ line: TextLine) -> Bool {
            line.box.maxY <= first.box.midY && line.box.minX < box.maxX && box.minX < line.box.maxX
        }
        let index = lines.lastIndex(where: isAbove).map { $0 + 1 }
            ?? lines.firstIndex { $0.box.minY >= first.box.minY && $0.box.minX >= box.minX } ?? lines.count
        lines.insert(contentsOf: block, at: index)
        table = table?.map { row in row.map { cell in cell.map { $0 >= index ? $0 + block.count : $0 } } }
    }
}
