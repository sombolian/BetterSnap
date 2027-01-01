import AppKit

// How each mark looks. The canvas and the exported file both draw with this.
// The context is flipped: the origin is at the top left, in picture pixels.

extension Mark {
    /// The line a freehand stroke, line or arrow follows.
    var centerline: CGPath {
        let path = CGMutablePath()
        if tool.isFreehand {
            guard let first = points.first, let last = points.last else { return path }
            path.move(to: first)
            // Curves run through the middle of each pair of points, which
            // smooths the corners and still ends exactly at the pointer.
            for (a, b) in zip(points.dropFirst(), points.dropFirst(2)) {
                path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
            }
            path.addLine(to: points.count == 1 ? CGPoint(x: last.x + 0.01, y: last.y) : last)
        } else {
            path.move(to: start)
            if bend == .zero { path.addLine(to: end) } else { path.addQuadCurve(to: end, control: control) }
        }
        return path
    }

    /// A curve through `bendPoint` needs its control point twice as far out.
    private var control: CGPoint { CGPoint(x: middle.x + bend.width * 2, y: middle.y + bend.height * 2) }

    var outline: CGPath {
        if tool == .ellipse { return CGPath(ellipseIn: rect, transform: nil) }
        let radius = min((filled ? 4 : 3) * scale + size * 0.5, min(rect.width, rect.height) / 2)
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// `number` is the place of a step among the steps.
    func draw(in context: CGContext, number: Int = 1) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineWidth(size)
        switch tool {
        case .pen, .line:
            context.addPath(centerline)
            context.strokePath()
        case .highlighter:
            // Multiplying keeps the letters black. On dark pictures it would vanish.
            context.setBlendMode(onDark ? .normal : .multiply)
            context.setAlpha(onDark ? 0.42 : 0.55)
            context.addPath(centerline)
            context.strokePath()
        case .arrow: drawArrow(in: context)
        case .rectangle, .ellipse:
            context.addPath(outline)
            filled ? context.fillPath() : context.strokePath()
        case .text: drawText(in: context)
        case .step: drawStep(number, in: context)
        case .measure: drawMeasure(in: context)
        case .select, .eraser, .hide, .spotlight, .crop: break
        }
    }

    /// One tapered shape: thin at the tail, full width at a solid head.
    private func drawArrow(in context: CGContext) {
        let length = max(1, self.length)
        let head = min(size * 3.6 + 7 * scale, length * 0.7), wing = head * 0.46
        func point(_ t: CGFloat) -> CGPoint {
            let u = 1 - t, c = control
            return CGPoint(x: u * u * start.x + 2 * u * t * c.x + t * t * end.x,
                           y: u * u * start.y + 2 * u * t * c.y + t * t * end.y)
        }
        func normal(_ t: CGFloat) -> CGPoint {
            let u = 1 - t, c = control
            let d = CGPoint(x: u * (c.x - start.x) + t * (end.x - c.x), y: u * (c.y - start.y) + t * (end.y - c.y))
            let l = max(0.001, hypot(d.x, d.y))
            return CGPoint(x: -d.y / l, y: d.x / l)
        }
        // Walk back from the tip until the head fits on the curve.
        var neck: CGFloat = 1
        while neck > 0.02, hypot(point(neck).x - end.x, point(neck).y - end.y) < head * 0.82 { neck -= 0.01 }
        let base = point(neck)
        let direction = CGPoint(x: (end.x - base.x) / max(0.001, hypot(end.x - base.x, end.y - base.y)),
                                y: (end.y - base.y) / max(0.001, hypot(end.x - base.x, end.y - base.y)))
        let back = CGPoint(x: end.x - direction.x * head, y: end.y - direction.y * head)
        let steps = bend == .zero ? 1 : 28
        var left = [CGPoint](), right = [CGPoint]()
        for i in 0...steps {
            let t = neck * CGFloat(i) / CGFloat(steps), p = point(t), n = normal(t)
            let half = size * (0.22 + 0.28 * CGFloat(i) / CGFloat(steps))
            left.append(CGPoint(x: p.x + n.x * half, y: p.y + n.y * half))
            right.append(CGPoint(x: p.x - n.x * half, y: p.y - n.y * half))
        }
        let path = CGMutablePath()
        path.addLines(between: left)
        path.addLine(to: CGPoint(x: back.x - direction.y * wing, y: back.y + direction.x * wing))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: back.x + direction.y * wing, y: back.y - direction.x * wing))
        right.reversed().forEach { path.addLine(to: $0) }
        path.closeSubpath()
        // The outline rounds every corner without changing the shape.
        context.setLineWidth(max(1, size * 0.3))
        context.addPath(path)
        context.drawPath(using: .fillStroke)
    }

    var contrast: NSColor {
        guard let c = color.usingColorSpace(.sRGB) else { return .white }
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent > 0.62 ? .black : .white
    }

    private func drawText(in context: CGContext) {
        let box = rect
        if filled {
            let radius = size * 0.28
            context.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        Self.withAppKit(context) {
            (text as NSString).draw(
                with: CGRect(x: box.minX + padding, y: box.minY + padding / 2, width: 1e6, height: 1e6),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font, .foregroundColor: filled ? contrast : color])
        }
    }

    private func drawStep(_ number: Int, in context: CGContext) {
        context.fillEllipse(in: rect)
        let label = "\(number)" as NSString
        let size = self.size * (number > 99 ? 0.75 : number > 9 ? 0.95 : 1.1)
        let base = NSFont.systemFont(ofSize: size, weight: .bold)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: contrast]
        let width = label.size(withAttributes: attributes).width
        Self.withAppKit(context) {
            // Centred on the digits themselves. The line box has room for descenders.
            label.draw(at: CGPoint(x: start.x - width / 2, y: start.y - font.ascender + font.capHeight / 2),
                       withAttributes: attributes)
        }
    }

    private func drawMeasure(in context: CGContext) {
        let length = max(0.001, self.length)
        let n = CGPoint(x: -(end.y - start.y) / length, y: (end.x - start.x) / length), tick = 5 * scale + size
        for p in [start, end] {
            context.move(to: CGPoint(x: p.x - n.x * tick, y: p.y - n.y * tick))
            context.addLine(to: CGPoint(x: p.x + n.x * tick, y: p.y + n.y * tick))
        }
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
        let label = "\(Int(self.length.rounded())) px" as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12 * scale, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: contrast]
        let text = label.size(withAttributes: attributes)
        let pill = CGRect(x: middle.x - text.width / 2 - 7 * scale, y: middle.y - text.height / 2 - 3 * scale,
                          width: text.width + 14 * scale, height: text.height + 6 * scale)
        context.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
        context.fillPath()
        Self.withAppKit(context) {
            label.draw(at: CGPoint(x: pill.minX + 7 * scale, y: pill.minY + 3 * scale), withAttributes: attributes)
        }
    }

    private static func withAppKit(_ context: CGContext, _ draw: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw()
        NSGraphicsContext.restoreGraphicsState()
    }
}
