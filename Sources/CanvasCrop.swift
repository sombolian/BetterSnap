import AppKit

// The crop frame: drag its edges, move it, or draw a new one outside.

extension CanvasView {
    private func handles(of rect: CGRect) -> [(Handle, CGPoint)] {
        var result = [(Handle, CGPoint)]()
        for y in -1...1 {
            for x in -1...1 where x != 0 || y != 0 {
                result.append((.box(x: x, y: y), CGPoint(x: rect.midX + rect.width / 2 * CGFloat(x),
                                                         y: rect.midY + rect.height / 2 * CGFloat(y))))
            }
        }
        return result
    }

    /// Edges can be grabbed anywhere along their length.
    func cropHandle(at p: CGPoint) -> Handle? {
        guard let crop else { return nil }
        let reach = 9 * unit
        guard crop.insetBy(dx: -reach, dy: -reach).contains(p) else { return nil }
        let x = abs(p.x - crop.minX) < reach ? -1 : abs(p.x - crop.maxX) < reach ? 1 : 0
        let y = abs(p.y - crop.minY) < reach ? -1 : abs(p.y - crop.maxY) < reach ? 1 : 0
        return x == 0 && y == 0 ? nil : .box(x: x, y: y)
    }

    func cropCursor(at p: CGPoint) -> NSCursor {
        if let handle = cropHandle(at: p) { return Self.resizeCursor(handle) }
        guard let crop, crop != state.bounds, crop.contains(p) else { return .crosshair }
        return .openHand
    }

    func cropped(_ original: CGRect, _ handle: Handle?, to p: CGPoint, square: Bool) -> CGRect {
        var result = original
        if case .box(let x, let y)? = handle {
            let fixed = CGPoint(x: x < 0 ? original.maxX : original.minX, y: y < 0 ? original.maxY : original.minY)
            var corner = CGPoint(x: x == 0 ? original.maxX : p.x, y: y == 0 ? original.maxY : p.y)
            if square, x != 0, y != 0 { corner = Mark.squared(from: fixed, to: corner) }
            result = CGRect(x: min(fixed.x, corner.x), y: min(fixed.y, corner.y),
                            width: abs(corner.x - fixed.x), height: abs(corner.y - fixed.y))
        } else if original != state.bounds, original.contains(dragStart) {
            result.origin.x = min(max(0, original.minX + p.x - dragStart.x), bounds.maxX - original.width)
            result.origin.y = min(max(0, original.minY + p.y - dragStart.y), bounds.maxY - original.height)
        } else {
            let start = CGPoint(x: min(bounds.maxX, max(0, dragStart.x)), y: min(bounds.maxY, max(0, dragStart.y)))
            let end = square ? Mark.squared(from: start, to: p) : p
            result = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                            width: abs(end.x - start.x), height: abs(end.y - start.y))
        }
        return result.integral.intersection(state.bounds)
    }

    func drawCrop(_ rect: CGRect, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.addRect(bounds)
        context.addRect(rect)
        context.setFillColor(gray: 0, alpha: 0.5)
        context.fillPath(using: .evenOdd)

        let line = 1 * unit
        context.setLineWidth(line)
        if drag != nil {
            context.setStrokeColor(gray: 1, alpha: 0.45)
            for i in 1...2 {
                let x = rect.minX + rect.width * CGFloat(i) / 3, y = rect.minY + rect.height * CGFloat(i) / 3
                context.move(to: CGPoint(x: x, y: rect.minY)); context.addLine(to: CGPoint(x: x, y: rect.maxY))
                context.move(to: CGPoint(x: rect.minX, y: y)); context.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.strokePath()
        }
        // Inside the frame, so they still show when it is the whole picture.
        context.setShadow(offset: .zero, blur: 6, color: CGColor(gray: 0, alpha: 0.65))
        context.setStrokeColor(gray: 1, alpha: 0.95)
        context.stroke(rect.insetBy(dx: line / 2, dy: line / 2))
        let thick = 3.5 * unit, long = min(20 * unit, rect.width / 3, rect.height / 3)
        context.setLineWidth(thick)
        let inner = rect.insetBy(dx: thick / 2, dy: thick / 2)
        for x in [inner.minX, inner.maxX] {
            for y in [inner.minY, inner.maxY] {
                let dx = x == inner.minX ? long : -long, dy = y == inner.minY ? long : -long
                context.move(to: CGPoint(x: x + dx, y: y))
                context.addLine(to: CGPoint(x: x, y: y))
                context.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
        for x in [inner.minX, inner.maxX] {
            context.move(to: CGPoint(x: x, y: inner.midY - long / 2)); context.addLine(to: CGPoint(x: x, y: inner.midY + long / 2))
        }
        for y in [inner.minY, inner.maxY] {
            context.move(to: CGPoint(x: inner.midX - long / 2, y: y)); context.addLine(to: CGPoint(x: inner.midX + long / 2, y: y))
        }
        context.strokePath()
    }
}
