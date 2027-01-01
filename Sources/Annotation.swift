import AppKit

enum EditorTool: String, CaseIterable {
    case select, pen, highlighter, eraser, rectangle, ellipse, line, arrow, text, step, hide, spotlight, measure, crop

    var name: String {
        switch self {
        case .select: "Select"
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .eraser: "Eraser"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .line: "Line"
        case .arrow: "Arrow"
        case .text: "Text"
        case .step: "Numbered steps"
        case .hide: "Blur"
        case .spotlight: "Spotlight"
        case .measure: "Measure"
        case .crop: "Crop"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .pen: "pencil"
        case .highlighter: "highlighter"
        case .eraser: "eraser"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .text: "textformat"
        case .step: "1.circle"
        case .hide: "checkerboard.rectangle"
        case .spotlight: "circle.dashed.inset.filled"
        case .measure: "ruler"
        case .crop: "crop"
        }
    }

    /// Pressed alone, without ⌘.
    var key: String {
        switch self {
        case .select: "v"
        case .pen: "p"
        case .highlighter: "h"
        case .eraser: "e"
        case .rectangle: "r"
        case .ellipse: "o"
        case .line: "l"
        case .arrow: "a"
        case .text: "t"
        case .step: "n"
        case .hide: "b"
        case .spotlight: "s"
        case .measure: "m"
        case .crop: "c"
        }
    }

    static let shapes: [Self] = [.arrow, .rectangle, .ellipse, .line]
    var isShape: Bool { Self.shapes.contains(self) }
    var isFreehand: Bool { self == .pen || self == .highlighter }
    var isLine: Bool { self == .line || self == .arrow || self == .measure }
    var hasColor: Bool { ![.select, .eraser, .hide, .spotlight, .crop].contains(self) }
    var hasStyle: Bool { ![.select, .spotlight, .crop].contains(self) }
    /// Marks made by these can be filled.
    var fills: Bool { [.rectangle, .ellipse, .text].contains(self) }

    /// Points, so a picture from any display gets the same look.
    var sizes: ClosedRange<CGFloat> {
        switch self {
        case .highlighter: 8...40
        case .text: 10...80
        case .step: 10...48
        case .hide: 6...30
        default: 1...20
        }
    }
}

/// How a hide mark removes what is under it.
enum Cover: String, CaseIterable {
    case blur, pixelate, solid
    var name: String { self == .solid ? "Black" : rawValue.capitalized }
}

/// A handle's place on the box, from -1 to 1 on each axis, or a point on a line.
enum Handle: Equatable {
    case box(x: Int, y: Int), start, end, bend
}

/// One annotation. Positions and sizes are picture pixels, origin at the top left.
struct Mark: Equatable, Identifiable {
    let id: UUID
    var tool: EditorTool
    var start: CGPoint
    var end: CGPoint
    var color: NSColor
    /// Stroke width, or the font size of text, steps and measurements.
    var size: CGFloat
    /// Pixels per point of the picture, for details that keep their size.
    var scale: CGFloat
    var filled = false
    var points: [CGPoint] = []
    var text = ""
    var bend = CGSize.zero
    var cover = Cover.blur
    /// Highlighters mix differently on dark pictures.
    var onDark = false

    init(_ tool: EditorTool, from start: CGPoint, to end: CGPoint, color: NSColor, size: CGFloat, scale: CGFloat = 1) {
        id = UUID()
        self.tool = tool
        self.start = start
        self.end = end
        self.color = color
        self.size = size
        self.scale = scale
        if tool.isFreehand { points = [start] }
    }

    func copy() -> Mark {
        var copy = Mark(tool, from: start, to: end, color: color, size: size, scale: scale)
        copy.filled = filled
        copy.points = points
        copy.text = text
        copy.bend = bend
        copy.cover = cover
        copy.onDark = onDark
        return copy
    }

    // MARK: Geometry

    var middle: CGPoint { CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2) }
    var bendPoint: CGPoint { CGPoint(x: middle.x + bend.width, y: middle.y + bend.height) }
    var length: CGFloat { hypot(end.x - start.x, end.y - start.y) }
    var font: NSFont { .systemFont(ofSize: size, weight: .semibold) }
    var padding: CGFloat { filled ? size * 0.35 : 0 }
    var stepRadius: CGFloat { size * 0.95 }

    /// The box the user sees and resizes.
    var rect: CGRect {
        switch tool {
        case .step:
            return CGRect(x: start.x - stepRadius, y: start.y - stepRadius, width: stepRadius * 2, height: stepRadius * 2)
        case .text:
            let box = Self.textSize(text.isEmpty ? " " : text, font)
            return CGRect(x: start.x, y: start.y, width: box.width + padding * 2, height: box.height + padding)
        case .pen, .highlighter:
            var box = CGRect(origin: points.first ?? start, size: .zero)
            for p in points { box = box.union(CGRect(origin: p, size: .zero)) }
            return box
        default:
            return CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        }
    }

    static func textSize(_ text: String, _ font: NSFont) -> CGSize {
        let box = (text as NSString).boundingRect(with: CGSize(width: 1e6, height: 1e6),
                                                  options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                  attributes: [.font: font])
        return CGSize(width: ceil(box.width), height: ceil(box.height))
    }

    /// Everything drawn for this mark lies inside.
    var drawnBounds: CGRect {
        switch tool {
        case .arrow, .line, .measure:
            var box = rect
            if bend != .zero { box = box.union(CGRect(origin: bendPoint, size: .zero)) }
            let room = tool == .measure ? max(size * 4, 40 * scale) : size * 4 + 12 * scale
            return box.insetBy(dx: -room, dy: -room)
        case .hide: return rect.integral
        default: return rect.insetBy(dx: -size - 3 * scale, dy: -size - 3 * scale)
        }
    }

    /// Where a growing stroke differs from what it was. A long scribble covers
    /// the whole picture, but each movement only adds a little at its end.
    func freshBounds(since old: Mark) -> CGRect? {
        guard tool.isFreehand, points.count > old.points.count, old.points.count > 2, size == old.size, color == old.color,
              points[old.points.count - 1] == old.points[old.points.count - 1], points[0] == old.points[0] else { return nil }
        // The last curve changes shape when a point follows it.
        var box = CGRect.null
        for p in points[(old.points.count - 3)...] { box = box.union(CGRect(origin: p, size: .zero)) }
        return box.insetBy(dx: -size - 3 * scale, dy: -size - 3 * scale)
    }

    var handles: [(Handle, CGPoint)] {
        switch tool {
        case .line, .measure: return [(.start, start), (.end, end)]
        case .arrow: return [(.start, start), (.end, end), (.bend, bendPoint)]
        case .text, .step:
            return [(-1, -1), (1, -1), (-1, 1), (1, 1)].map { (.box(x: $0.0, y: $0.1), corner($0.0, $0.1)) }
        default:
            var result = [(Handle, CGPoint)]()
            for y in -1...1 { for x in -1...1 where x != 0 || y != 0 { result.append((.box(x: x, y: y), corner(x, y))) } }
            return result
        }
    }

    private func corner(_ x: Int, _ y: Int) -> CGPoint {
        let box = rect
        return CGPoint(x: box.midX + box.width / 2 * CGFloat(x), y: box.midY + box.height / 2 * CGFloat(y))
    }

    mutating func move(by delta: CGSize) {
        func moved(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + delta.width, y: p.y + delta.height) }
        start = moved(start)
        end = moved(end)
        points = points.map(moved)
    }

    /// `original` is the mark when the drag began, so rounding never adds up.
    func dragged(_ handle: Handle, to point: CGPoint, square: Bool) -> Mark {
        var mark = self
        switch handle {
        case .start: mark.start = square ? Self.snapped(from: end, to: point) : point
        case .end: mark.end = square ? Self.snapped(from: start, to: point) : point
        case .bend:
            // Close to straight means straight.
            let bend = CGSize(width: point.x - middle.x, height: point.y - middle.y)
            mark.bend = hypot(bend.width, bend.height) < 4 * scale ? .zero : bend
        case .box(let x, let y):
            let old = rect
            let fixed = CGPoint(x: x < 0 ? old.maxX : old.minX, y: y < 0 ? old.maxY : old.minY)
            if tool == .text || tool == .step {
                let center = CGPoint(x: old.midX, y: old.midY), anchor = tool == .step ? center : fixed
                let before = hypot(corner(x, y).x - anchor.x, corner(x, y).y - anchor.y)
                let after = hypot(point.x - anchor.x, point.y - anchor.y)
                mark.size = min(400, max(8, size * after / max(1, before)))
                if tool == .text {
                    let new = mark.rect
                    mark.start = CGPoint(x: x < 0 ? fixed.x - new.width : fixed.x, y: y < 0 ? fixed.y - new.height : fixed.y)
                }
                return mark
            }
            var corner = CGPoint(x: x == 0 ? old.maxX : point.x, y: y == 0 ? old.maxY : point.y)
            if square, x != 0, y != 0 { corner = Self.squared(from: fixed, to: corner) }
            mark.start = fixed
            mark.end = corner
            if tool.isFreehand {
                let sx = (corner.x - fixed.x) / max(1, old.width) * (x < 0 ? -1 : 1)
                let sy = (corner.y - fixed.y) / max(1, old.height) * (y < 0 ? -1 : 1)
                mark.points = points.map { CGPoint(x: fixed.x + ($0.x - fixed.x) * sx, y: fixed.y + ($0.y - fixed.y) * sy) }
            }
        }
        return mark
    }

    /// The nearest multiple of 45 degrees.
    static func snapped(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let step = CGFloat.pi / 4, angle = (atan2(b.y - a.y, b.x - a.x) / step).rounded() * step
        let length = hypot(b.x - a.x, b.y - a.y)
        return CGPoint(x: a.x + cos(angle) * length, y: a.y + sin(angle) * length)
    }

    static func squared(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let side = max(abs(b.x - a.x), abs(b.y - a.y))
        return CGPoint(x: a.x + (b.x < a.x ? -side : side), y: a.y + (b.y < a.y ? -side : side))
    }

    /// Outlines are only hit on the line, so what they surround stays reachable.
    func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        switch tool {
        case .pen, .highlighter, .line, .arrow, .measure:
            return centerline.copy(strokingWithWidth: max(size, tool == .arrow ? size * 2 : 0) + tolerance * 2,
                                   lineCap: .round, lineJoin: .round, miterLimit: 1).contains(point)
        case .rectangle, .ellipse:
            let path = outline
            if filled { return path.contains(point) }
            return path.copy(strokingWithWidth: size + tolerance * 2, lineCap: .round, lineJoin: .round, miterLimit: 1)
                .contains(point)
        case .step: return hypot(point.x - start.x, point.y - start.y) <= stepRadius + tolerance
        default: return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }
    }

    /// Too small to be meant.
    var isEmpty: Bool {
        switch tool {
        case .pen, .highlighter, .step: false
        case .text: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .line, .arrow, .measure: length < 3 * scale
        default: rect.width < 3 * scale || rect.height < 3 * scale
        }
    }
}
