import CoreGraphics

enum CaptureMode: String, CaseIterable {
    case area, window, freeform, extractor, record, scrolling, color, measure

    /// Shown with the screen dimmed. Picking and measuring need the true colours.
    var dims: Bool { self != .color && self != .measure }
    /// Movies and scrolling follow one display.
    var staysOnOneDisplay: Bool { self == .record || self == .scrolling }
    /// Remembered for the next snip, as in Windows.
    var isRemembered: Bool { self == .area || self == .window || self == .freeform }
}

/// What the pointer has selected so far. Plain geometry in Quartz points.
struct CaptureSelection {
    /// Shorter than this is a click, not a drag.
    static let clickDistance: CGFloat = 4

    let displays: [CaptureDisplay]
    var mode: CaptureMode { didSet { if mode != oldValue { reset() } } }
    private(set) var pointer: CGPoint
    private(set) var anchor: CGPoint?
    private(set) var path: [CGPoint] = []
    private(set) var isDragging = false
    /// Space is held: the whole selection follows the pointer.
    var isMoving = false
    /// Shift is held: a square, or a straight line when measuring.
    var isConstrained = false

    init(mode: CaptureMode, displays: [CaptureDisplay], pointer: CGPoint) {
        self.mode = mode
        self.displays = displays
        self.pointer = pointer
    }

    var display: CaptureDisplay? { displays.first { $0.frame.contains(pointer) } ?? displays.first }

    mutating func reset() {
        anchor = nil
        path = []
        isDragging = false
        isMoving = false
    }

    mutating func press(at point: CGPoint) {
        reset()
        pointer = snapped(point)
        anchor = pointer
        path = [pointer]
    }

    mutating func move(to point: CGPoint) {
        var next = snapped(point)
        guard let start = anchor else { pointer = next; return }
        if mode.staysOnOneDisplay, let limit = displays.first(where: { $0.frame.contains(start) })?.frame {
            next.x = min(limit.maxX, max(limit.minX, next.x))
            next.y = min(limit.maxY, max(limit.minY, next.y))
        }
        if hypot(next.x - start.x, next.y - start.y) >= Self.clickDistance { isDragging = true }
        if isMoving {
            let dx = next.x - pointer.x, dy = next.y - pointer.y
            anchor = CGPoint(x: start.x + dx, y: start.y + dy)
            path = path.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        } else if mode == .freeform, next != path.last {
            path.append(next)
        }
        pointer = next
    }

    /// The dragged area, or nothing while it is still only a click.
    var area: CGRect? {
        guard let anchor, isDragging else { return nil }
        if mode == .freeform {
            let xs = path.map(\.x), ys = path.map(\.y)
            guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return nil }
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }
        var dx = pointer.x - anchor.x, dy = pointer.y - anchor.y
        if isConstrained && !isMoving {
            if mode == .measure {
                if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 }
            } else {
                // A square that still fits on the display.
                var side = max(abs(dx), abs(dy))
                if let limit = displays.first(where: { $0.frame.contains(anchor) })?.frame {
                    side = min(side, dx < 0 ? anchor.x - limit.minX : limit.maxX - anchor.x,
                               dy < 0 ? anchor.y - limit.minY : limit.maxY - anchor.y)
                }
                dx = dx < 0 ? -side : side
                dy = dy < 0 ? -side : side
            }
        }
        return CGRect(x: anchor.x, y: anchor.y, width: dx, height: dy).standardized
    }

    /// To the nearest whole pixel of the display under the point.
    private func snapped(_ point: CGPoint) -> CGPoint {
        guard let display = displays.first(where: { $0.frame.contains(point) }) ?? display else { return point }
        let scale = display.scale, origin = display.frame.origin
        return CGPoint(x: ((point.x - origin.x) * scale).rounded() / scale + origin.x,
                       y: ((point.y - origin.y) * scale).rounded() / scale + origin.y)
    }
}
