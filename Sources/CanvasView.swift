import AppKit

/// The picture and its marks. One unit is one picture pixel, whatever the zoom:
/// the scroll view around it does the magnifying.
final class CanvasView: NSView {
    let history: CanvasHistory
    let styles: EditorStyles
    /// Pixels per point of the display the picture came from.
    let scale: CGFloat
    let painter = CanvasPainter()

    /// Something the toolbar shows may have changed.
    var changed: (() -> Void)?
    /// The canvas switched tools by itself.
    var choose: ((EditorTool) -> Void)?
    /// What leaves the window when the picture is dragged out.
    var dragWriter: (() -> NSPasteboardWriting?)?
    /// Keys the canvas has no use for.
    var unhandledKey: ((NSEvent) -> Bool)?

    var tool = EditorTool.select {
        didSet {
            guard oldValue != tool else { return }
            finishText()
            stopDrag()
            if tool != .select { selected = nil }
            if tool == .crop { crop = state.bounds } else { crop = nil }
            refreshCursor()
            changed?()
        }
    }
    var selected: UUID? {
        didSet {
            guard oldValue != selected else { return }
            for id in [oldValue, selected] { redraw(mark(id)) }
            changed?()
        }
    }
    /// The part to keep, while the crop tool is active.
    var crop: CGRect? { didSet { if oldValue != crop { needsDisplay = true; changed?() } } }

    enum Drag {
        case draw(UUID), move(Mark), resize(Mark, Handle), erase, crop(CGRect, Handle?), pan(CGPoint, CGPoint), out
    }
    var drag: Drag?
    var dragStart = CGPoint.zero
    var isPanning = false { didSet { refreshCursor() } }
    var field: NSTextView?
    var editing: UUID?

    var state: CanvasState { history.state }
    /// One screen point in picture pixels.
    var unit: CGFloat { 1 / max(0.0001, enclosingScrollView?.magnification ?? 1) }

    init(_ image: CGImage, scale: CGFloat, styles: EditorStyles = .shared) {
        history = CanvasHistory(image)
        self.scale = scale
        self.styles = styles
        super.init(frame: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        clipsToBounds = true
        history.changed = { [weak self] in self?.update(from: $0) }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Snip")
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func mark(_ id: UUID?) -> Mark? { id.flatMap { id in state.marks.first { $0.id == id } } }
    var selectedMark: Mark? { mark(selected) }

    // MARK: Drawing

    /// Redraws only what differs, so drawing stays smooth on a full screen picture.
    private func update(from old: CanvasState) {
        let new = state
        if old.source !== new.source {
            setFrameSize(new.size)
            needsDisplay = true
        } else {
            let before = Dictionary(uniqueKeysWithValues: old.marks.map { ($0.id, $0) })
            let after = Dictionary(uniqueKeysWithValues: new.marks.map { ($0.id, $0) })
            var touched = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
            if old.marks.map(\.id) != new.marks.map(\.id) {
                // A changed order can renumber steps and restack anything.
                let steps = new.marks.filter { $0.tool == .step }.map(\.id)
                if steps != old.marks.filter({ $0.tool == .step }).map(\.id) { touched.formUnion(steps) }
                if before.count == after.count { touched.formUnion(after.keys) }
            }
            for id in touched {
                if let a = before[id], let b = after[id], let fresh = b.freshBounds(since: a) {
                    setNeedsDisplay(fresh)
                    continue
                }
                redraw(before[id])
                redraw(after[id])
                if before[id]?.tool == .spotlight || after[id]?.tool == .spotlight { needsDisplay = true }
            }
        }
        if let selected, mark(selected) == nil { self.selected = nil }
        changed?()
    }

    private func redraw(_ mark: Mark?) {
        guard let mark else { return }
        let room = 10 * unit
        setNeedsDisplay(mark.drawnBounds.union(mark.rect).insetBy(dx: -room, dy: -room))
    }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        painter.draw(state, in: context, dirty: dirty.integral)
        if let crop { drawCrop(crop, in: context) }
        else if let mark = selectedMark, editing == nil { drawHandles(mark, in: context) }
    }

    private func drawHandles(_ mark: Mark, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        let accent = NSColor.controlAccentColor.cgColor
        context.setLineWidth(1 * unit)
        // An outline would only hide the edge it runs along.
        if !mark.tool.isLine, mark.tool != .rectangle || mark.filled {
            context.setStrokeColor(accent)
            context.stroke(mark.rect)
        }
        for (_, point) in visibleHandles(mark) {
            let radius = 4 * unit
            let dot = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            context.setShadow(offset: .zero, blur: 2, color: CGColor(gray: 0, alpha: 0.35))
            context.setFillColor(.white)
            context.fillEllipse(in: dot)
            context.setShadow(offset: .zero, blur: 0)
            context.setStrokeColor(accent)
            context.setLineWidth(1.5 * unit)
            context.strokeEllipse(in: dot)
        }
    }

    /// Side handles go when they would crowd the corners.
    func visibleHandles(_ mark: Mark) -> [(Handle, CGPoint)] {
        mark.handles.filter { handle, _ in
            guard case .box(let x, let y) = handle else { return true }
            return (x != 0 || mark.rect.width > 40 * unit) && (y != 0 || mark.rect.height > 40 * unit)
        }
    }

    // MARK: Editing

    func undo() {
        finishText()
        stopDrag()
        history.undo()
    }

    func redo() {
        finishText()
        stopDrag()
        history.redo()
    }

    func deleteSelected() {
        guard let id = selected else { return }
        selected = nil
        history.edit { $0.removeAll { $0.id == id } }
    }

    func deleteAll() {
        finishText()
        selected = nil
        history.edit { $0.removeAll() }
    }

    func duplicateSelected() {
        guard let mark = selectedMark else { return }
        var copy = mark.copy()
        let step = 14 * scale
        copy.move(by: CGSize(width: mark.rect.maxX + step < bounds.maxX ? step : -step,
                             height: mark.rect.maxY + step < bounds.maxY ? step : -step))
        history.edit { $0.append(copy) }
        selected = copy.id
    }

    func reorderSelected(toFront: Bool) {
        guard let mark = selectedMark else { return }
        history.edit {
            $0.removeAll { $0.id == mark.id }
            $0.insert(mark, at: toFront ? $0.count : 0)
        }
    }

    /// Applies a style change to the selected mark, or to the text being typed.
    func restyle(_ change: (inout Mark) -> Void) {
        guard let id = editing ?? selected else { return }
        history.update { marks in
            guard let index = marks.firstIndex(where: { $0.id == id }) else { return }
            change(&marks[index])
        }
        layoutField()
    }

    func applyCrop() {
        guard let rect = crop else { return }
        stopDrag()
        history.crop(to: rect)
        choose?(.select)
    }

    func stopDrag() {
        NSEvent.isMouseCoalescingEnabled = true
        guard drag != nil else { return }
        drag = nil
        history.cancel()
    }

    /// One step back. False when there is nothing left to back out of.
    func escape() -> Bool {
        if finishText() { return true }
        if drag != nil { stopDrag(); return true }
        if selected != nil { selected = nil; return true }
        if tool != .select { choose?(.select); return true }
        return false
    }
}
