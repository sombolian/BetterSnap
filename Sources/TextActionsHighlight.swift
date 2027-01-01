import CoreGraphics

/// The shapes that show what was found: one per paragraph, following its lines.
/// They stay as bright as the picture was while everything around them dims.
struct TextHighlight {
    /// Light shapes on dark parts need a lift. Dimming black shows nothing.
    private(set) var onLight = CGMutablePath()
    private(set) var onDark = CGMutablePath()

    var isEmpty: Bool { onLight.isEmpty && onDark.isEmpty }

    init() {}

    init(_ page: TextPage) {
        for group in Self.paragraphs(page.lines.map { ($0.box, $0.onDark) }) {
            let height = group.rows.map(\.height).min()!
            (group.onDark ? onDark : onLight).addPath(Self.outline(group.rows, radius: height * 0.24))
        }
    }

    struct Paragraph {
        var rows: [CGRect]
        var onDark: Bool
    }

    /// Lines padded evenly. Those that touch, or nearly do, become one shape.
    static func paragraphs(_ lines: [(box: CGRect, onDark: Bool)]) -> [Paragraph] {
        var rows = [(box: CGRect, onDark: Bool)]()
        for line in lines where !line.box.isNull {
            let pad = min(line.box.height * 0.28, 16)
            var box = line.box.insetBy(dx: -pad * 1.2, dy: -pad * 0.65)
            // Neighbours in a row that touch are one piece.
            while let near = rows.firstIndex(where: { $0.onDark == line.onDark && Self.areBeside($0.box, box) }) {
                box = box.union(rows.remove(at: near).box)
            }
            rows.append((box, line.onDark))
        }
        rows.sort { $0.box.minY < $1.box.minY }
        var result = [Paragraph]()
        for row in rows {
            // Each line continues at most one shape, and each shape goes on in one line.
            func shared(_ index: Int) -> CGFloat {
                let last = result[index].rows.last!
                return min(row.box.maxX, last.maxX) - max(row.box.minX, last.minX)
            }
            let above = result.indices.filter { index in
                let last = result[index].rows.last!, small = min(row.box.height, last.height)
                return result[index].onDark == row.onDark && row.box.midY > last.maxY - last.height * 0.3
                    // A sliver between two shapes looks like a mistake.
                    && row.box.minY - last.maxY < small * 0.3 && shared(index) > min(row.box.width, last.width) * 0.3
            }.max { shared($0) < shared($1) }
            if let above { result[above].rows.append(row.box) } else { result.append(Paragraph(rows: [row.box], onDark: row.onDark)) }
        }
        return result
    }

    private static func areBeside(_ a: CGRect, _ b: CGRect) -> Bool {
        min(a.maxY, b.maxY) - max(a.minY, b.minY) > min(a.height, b.height) * 0.6 && a.minX <= b.maxX && b.minX <= a.maxX
    }

    /// Goes down the right ends of the lines and up the left ends, with every
    /// corner rounded, inner ones too.
    static func outline(_ rows: [CGRect], radius: CGFloat) -> CGPath {
        var left = rows.map(\.minX), right = rows.map(\.maxX)
        // Ends that nearly line up are made to. Tiny steps look like mistakes.
        for _ in 0..<2 {
            for i in rows.indices.dropLast() {
                if abs(left[i] - left[i + 1]) < radius * 2.5 { let x = min(left[i], left[i + 1]); left[i] = x; left[i + 1] = x }
                if abs(right[i] - right[i + 1]) < radius * 2.5 { let x = max(right[i], right[i + 1]); right[i] = x; right[i + 1] = x }
            }
        }
        var edges = [rows[0].minY]
        for (a, b) in zip(rows, rows.dropFirst()) { edges.append((a.maxY + b.minY) / 2) }
        edges.append(rows.last!.maxY)

        var corners = [CGPoint]()
        for i in rows.indices { corners += [CGPoint(x: right[i], y: edges[i]), CGPoint(x: right[i], y: edges[i + 1])] }
        for i in rows.indices.reversed() { corners += [CGPoint(x: left[i], y: edges[i + 1]), CGPoint(x: left[i], y: edges[i])] }
        // Where two lines end at the same place there is no corner.
        var points = [CGPoint]()
        for (i, p) in corners.enumerated() {
            let before = corners[(i + corners.count - 1) % corners.count], after = corners[(i + 1) % corners.count]
            if p == after || (before.x == p.x && p.x == after.x) || (before.y == p.y && p.y == after.y) { continue }
            points.append(p)
        }
        guard points.count >= 4 else { return CGPath(rect: rows[0], transform: nil) }

        let path = CGMutablePath()
        func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        path.move(to: middle(points.last!, points[0]))
        for (i, p) in points.enumerated() {
            let before = points[(i + points.count - 1) % points.count], after = points[(i + 1) % points.count]
            let room = min(hypot(p.x - before.x, p.y - before.y), hypot(after.x - p.x, after.y - p.y)) / 2
            path.addArc(tangent1End: p, tangent2End: after, radius: min(radius, room))
        }
        path.closeSubpath()
        return path
    }
}
