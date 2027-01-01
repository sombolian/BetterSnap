import AppKit

/// Shows the canvas centred, scrolls and zooms it. Zoom 1 is the picture's
/// size on the display it came from.
final class EditorViewport: NSScrollView {
    /// Space the toolbar and panels need, plus a margin.
    var insets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20) {
        didSet { if !NSEdgeInsetsEqual(insets, oldValue) { settle() } }
    }
    private let canvas: CanvasView
    private let mat = Mat()
    /// Until the user zooms, the picture keeps fitting the window.
    private(set) var fits = true

    init(canvas: CanvasView) {
        self.canvas = canvas
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        contentView = CenteringClipView()
        contentView.drawsBackground = false
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        hasHorizontalScroller = true
        hasVerticalScroller = true
        scrollerStyle = .overlay
        autohidesScrollers = true
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
        allowsMagnification = true
        minMagnification = 0.02
        maxMagnification = 16 / canvas.scale
        mat.setFrameSize(canvas.frame.size)
        mat.addSubview(canvas)
        documentView = mat
        NotificationCenter.default.addObserver(self, selector: #selector(pinched),
                                               name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }

    required init?(coder: NSCoder) { nil }

    var zoom: CGFloat { magnification * canvas.scale }

    /// The zoom that shows everything, but never larger than life.
    private var fitting: CGFloat {
        let room = CGSize(width: bounds.width - insets.left - insets.right, height: bounds.height - insets.top - insets.bottom)
        let size = canvas.frame.size
        guard size.width > 0, size.height > 0, room.width > 10, room.height > 10 else { return 1 / canvas.scale }
        return min(1 / canvas.scale, room.width / size.width, room.height / size.height)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        settle()
    }

    /// After the window or the picture changed size.
    func settle() {
        if mat.frame.size != canvas.frame.size { mat.setFrameSize(canvas.frame.size) }
        if fits { fit() } else { recenter() }
    }

    func fit() {
        fits = true
        set(fitting)
    }

    /// 1 is actual size.
    func setZoom(_ zoom: CGFloat) {
        fits = abs(zoom / canvas.scale - fitting) < 0.0001
        set(zoom / canvas.scale)
    }

    func zoom(by factor: CGFloat) {
        fits = false
        set(magnification * factor)
    }

    private func set(_ value: CGFloat) {
        let visible = documentVisibleRect
        setMagnification(min(maxMagnification, max(minMagnification, value)),
                         centeredAt: CGPoint(x: visible.midX, y: visible.midY))
        recenter()
        sharpen()
    }

    private func recenter() {
        contentView.scroll(to: contentView.constrainBoundsRect(contentView.bounds).origin)
        reflectScrolledClipView(contentView)
    }

    @objc private func pinched() {
        fits = false
        sharpen()
    }

    /// Draws again at the new scale. During a pinch the old drawing is stretched.
    private func sharpen() {
        canvas.needsDisplay = true
        canvas.layoutField()
        canvas.refreshCursor()
        mat.scale = magnification
    }

    override func smartMagnify(with event: NSEvent) {
        if zoom < 1.99 { setZoom(2) } else { fit() }
    }

    /// Command and the wheel zoom towards the pointer, for a plain mouse.
    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command) else { super.scrollWheel(with: event); return }
        fits = false
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
        setMagnification(min(maxMagnification, max(minMagnification, magnification * exp(min(0.5, max(-0.5, delta))))),
                         centeredAt: contentView.convert(event.locationInWindow, from: nil))
        sharpen()
    }
}

/// Centres a small picture in the space the toolbar leaves free.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        guard let viewport = superview as? EditorViewport, let size = documentView?.frame.size, bounds.width > 0 else {
            return super.constrainBoundsRect(proposed)
        }
        let unit = proposed.width / max(1, frame.width), i = viewport.insets
        func place(_ value: CGFloat, _ length: CGFloat, _ content: CGFloat, _ before: CGFloat, _ after: CGFloat) -> CGFloat {
            let room = length - before - after
            if content <= room { return (content - room) / 2 - before }
            return min(content + after - length, max(-before, value))
        }
        var result = proposed
        result.origin.x = place(proposed.minX, proposed.width, size.width, i.left * unit, i.right * unit)
        result.origin.y = place(proposed.minY, proposed.height, size.height, i.top * unit, i.bottom * unit)
        return result
    }
}

/// A hairline and a soft shadow, so a white picture stands out on a white
/// window and a dark one on a dark window.
private final class Mat: NSView {
    var scale: CGFloat = 1 { didSet { if scale != oldValue { edge() } } }
    private let ring = CALayer()
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = false
        shadow = NSShadow()
        layer?.addSublayer(ring)
    }

    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        edge()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        edge()
    }

    private func edge() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.shadowPath = CGPath(rect: bounds, transform: nil)
        layer.shadowColor = .black
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 7 / scale
        layer.shadowOffset = CGSize(width: 0, height: 1.5 / scale)
        ring.frame = bounds.insetBy(dx: -1 / scale, dy: -1 / scale)
        ring.borderWidth = 1 / scale
        effectiveAppearance.performAsCurrentDrawingAppearance { ring.borderColor = NSColor.separatorColor.cgColor }
        CATransaction.commit()
    }
}
