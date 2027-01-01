import AppKit

// Mouse, keys and pointer shapes of the canvas.

extension CanvasView {
    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    private func inside(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(bounds.maxX, max(0, p.x)), y: min(bounds.maxY, max(0, p.y)))
    }

    private func hit(_ p: CGPoint) -> Mark? {
        state.marks.last { $0.contains(p, tolerance: 4 * unit) }
    }

    private func handle(at p: CGPoint) -> Handle? {
        guard let mark = selectedMark else { return nil }
        return visibleHandles(mark).last { hypot($0.1.x - p.x, $0.1.y - p.y) < 8 * unit }?.0
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let p = point(event)
        if isPanning, let clip = enclosingScrollView?.contentView {
            drag = .pan(event.locationInWindow, clip.bounds.origin)
            NSCursor.closedHand.set()
            return
        }
        // The first click outside only ends typing, as in any drawing app.
        if finishText() { return }
        stopDrag()
        window?.makeFirstResponder(self)
        dragStart = p

        if tool == .crop {
            if let crop { drag = .crop(crop, cropHandle(at: p)) }
            return
        }
        if let mark = selectedMark, let handle = handle(at: p) {
            history.begin()
            drag = .resize(mark, handle)
            return
        }
        // Every event counts while drawing, or fast curves turn into corners.
        NSEvent.isMouseCoalescingEnabled = false
        if tool == .eraser {
            history.begin()
            drag = .erase
            erase(from: p, to: p)
            return
        }
        let target = hit(p)
        if let target, event.clickCount == 2, target.tool == .text, tool == .select || tool == .text {
            beginText(target)
            return
        }
        let grabs = tool == .select || event.modifierFlags.contains(.command)
        if let target, grabs || (target.id == selected && !tool.isFreehand) {
            startMove(target, copying: event.modifierFlags.contains(.option))
            return
        }
        selected = nil
        if tool == .select { drag = .out; return }
        if tool == .text {
            if let target, target.tool == .text { beginText(target) } else { beginText(newMark(at: p)) }
            return
        }
        let mark = newMark(at: p)
        history.begin()
        history.update { $0.append(mark) }
        drag = .draw(mark.id)
    }

    private func startMove(_ mark: Mark, copying: Bool) {
        history.begin()
        var moved = mark
        if copying {
            moved = mark.copy()
            history.update { $0.append(moved) }
        }
        selected = moved.id
        drag = .move(moved)
    }

    private func newMark(at p: CGPoint) -> Mark {
        let style = styles[tool]
        let start = tool == .hide || tool == .spotlight ? inside(p) : p
        var mark = Mark(tool, from: start, to: start, color: style.ink, size: style.size * scale, scale: scale)
        mark.filled = tool.fills && style.filled
        mark.cover = Cover(rawValue: style.cover) ?? .blur
        if tool == .highlighter { mark.onDark = isDark(around: p) }
        if tool == .text { mark.start.y -= mark.rect.height / 2 }
        return mark
    }

    private func isDark(around p: CGPoint) -> Bool {
        let area = CGRect(x: p.x, y: p.y, width: 0, height: 0).insetBy(dx: -40 * scale, dy: -20 * scale)
            .integral.intersection(state.bounds)
        guard !area.isEmpty, let part = state.source.cropping(to: area),
              let one = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
        one.interpolationQuality = .high
        one.draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return withExtendedLifetime(one) { (one.data?.load(as: UInt8.self) ?? 255) < 110 }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let p = point(event), shift = event.modifierFlags.contains(.shift)
        switch drag {
        case .pan(let mouse, let origin):
            guard let scroll = enclosingScrollView else { return }
            let q = event.locationInWindow
            scroll.contentView.scroll(to: CGPoint(x: origin.x - (q.x - mouse.x) * unit, y: origin.y + (q.y - mouse.y) * unit))
            scroll.reflectScrolledClipView(scroll.contentView)
            return
        case .out:
            if hypot(p.x - dragStart.x, p.y - dragStart.y) > 4 * unit { self.drag = nil; dragOut(event) }
            return
        case .crop(let original, let handle):
            crop = cropped(original, handle, to: inside(p), square: shift)
        case .erase:
            erase(from: dragStart, to: p)
            dragStart = p
        case .draw(let id): history.update { draw(&$0, id, to: p, shift) }
        case .move(let original):
            var delta = CGSize(width: p.x - dragStart.x, height: p.y - dragStart.y)
            if shift { if abs(delta.width) > abs(delta.height) { delta.height = 0 } else { delta.width = 0 } }
            var moved = original
            moved.move(by: delta)
            put(moved)
        case .resize(let original, let handle):
            put(original.dragged(handle, to: p, square: shift))
        }
        autoscroll(with: event)
    }

    private func draw(_ marks: inout [Mark], _ id: UUID, to p: CGPoint, _ shift: Bool) {
        guard let index = marks.firstIndex(where: { $0.id == id }) else { return }
        var mark = marks[index]
        if mark.tool == .step {
            mark.start = p
            mark.end = p
        } else if mark.tool.isFreehand {
            if shift { mark.points = [mark.points[0], Mark.snapped(from: mark.points[0], to: p)] }
            else if let last = mark.points.last, hypot(p.x - last.x, p.y - last.y) >= 0.5 { mark.points.append(p) }
        } else {
            let q = mark.tool == .hide || mark.tool == .spotlight ? inside(p) : p
            mark.end = !shift ? q : mark.tool.isLine ? Mark.snapped(from: mark.start, to: q) : Mark.squared(from: mark.start, to: q)
        }
        marks[index] = mark
    }

    private func put(_ mark: Mark) {
        history.update { marks in
            if let index = marks.firstIndex(where: { $0.id == mark.id }) { marks[index] = mark }
        }
    }

    /// Takes whole marks, like the Windows eraser, also between two events.
    private func erase(from a: CGPoint, to b: CGPoint) {
        let distance = hypot(b.x - a.x, b.y - a.y), steps = max(1, Int(distance / (4 * unit)))
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            history.update { $0.removeAll { $0.contains(p, tolerance: 5 * unit) } }
        }
    }

    override func mouseUp(with event: NSEvent) {
        NSEvent.isMouseCoalescingEnabled = true
        guard let drag else { return }
        if case .out = drag {} else { mouseDragged(with: event) }
        self.drag = nil
        switch drag {
        case .draw(let id):
            guard let mark = mark(id), !mark.isEmpty else { history.cancel(); break }
            history.commit()
            // Ready to adjust at once. A box around every pen stroke would only be in the way.
            if !mark.tool.isFreehand { selected = id }
        case .move, .resize, .erase: history.commit()
        case .crop(let original, _): if let crop, crop.width < 4 || crop.height < 4 { self.crop = original }
        case .pan, .out: break
        }
        cursor(at: point(event)).set()
    }

    private func dragOut(_ event: NSEvent) {
        guard let writer = dragWriter?(), let picture = painter.flatten(state) else { return }
        let fit = min(1, 220 * unit / max(state.size.width, state.size.height))
        let size = CGSize(width: state.size.width * fit, height: state.size.height * fit)
        let p = point(event)
        let item = NSDraggingItem(pasteboardWriter: writer)
        item.setDraggingFrame(CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height),
                              contents: NSImage(cgImage: picture, size: size))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func rightMouseDown(with event: NSEvent) {
        finishText()
        guard tool != .crop else { return }
        selected = hit(point(event))?.id
        super.rightMouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let mark = selectedMark else { return nil }
        let menu = NSMenu()
        if mark.tool == .text { menu.addItem(withTitle: "Edit text", action: #selector(editSelectedText), keyEquivalent: "") }
        menu.addItem(withTitle: "Duplicate", action: #selector(duplicateFromMenu), keyEquivalent: "d")
        if state.marks.count > 1 {
            menu.addItem(withTitle: "Bring to front", action: #selector(bringToFront), keyEquivalent: "")
            menu.addItem(withTitle: "Send to back", action: #selector(sendToBack), keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Delete", action: #selector(delete(_:)), keyEquivalent: "\u{8}").keyEquivalentModifierMask = []
        menu.items.forEach { $0.target = self }
        return menu
    }

    @objc private func editSelectedText() { if let mark = selectedMark { beginText(mark) } }
    @objc private func duplicateFromMenu() { duplicateSelected() }
    @objc private func bringToFront() { reorderSelected(toFront: true) }
    @objc private func sendToBack() { reorderSelected(toFront: false) }
    @objc func delete(_ sender: Any?) { deleteSelected() }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let step = (event.modifierFlags.contains(.shift) ? 10 : 1) * scale
        let plain = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        if plain, event.keyCode == 49 {
            if !isPanning { isPanning = true }
            return
        }
        if plain, tool == .crop, event.keyCode == 36 || event.keyCode == 76 { applyCrop(); return }
        if plain, let mark = selectedMark {
            let moves: [UInt16: CGSize] = [123: CGSize(width: -step, height: 0), 124: CGSize(width: step, height: 0),
                                           125: CGSize(width: 0, height: step), 126: CGSize(width: 0, height: -step)]
            if let delta = moves[event.keyCode] {
                history.edit { marks in
                    if let index = marks.firstIndex(where: { $0.id == mark.id }) { marks[index].move(by: delta) }
                }
                return
            }
            if event.keyCode == 51 || event.keyCode == 117 { deleteSelected(); return }
            if event.keyCode == 36, mark.tool == .text { beginText(mark); return }
        }
        if unhandledKey?(event) != true { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49, isPanning { isPanning = false } else { super.keyUp(with: event) }
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { cursor(at: point(event)).set() }
    override func mouseMoved(with event: NSEvent) { if drag == nil { cursor(at: point(event)).set() } }

    func refreshCursor() {
        guard let window, window.isKeyWindow else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if visibleRect.contains(p) { cursor(at: p).set() }
    }

    private func cursor(at p: CGPoint) -> NSCursor {
        if isPanning { return .openHand }
        if tool == .crop { return cropCursor(at: p) }
        if let handle = handle(at: p) { return Self.resizeCursor(handle) }
        switch tool {
        case .select: return .arrow
        case .text: return .iBeam
        case .pen, .highlighter: return dotCursor(styles[tool].size * scale / unit, styles[tool].ink)
        case .eraser: return dotCursor(10, .white)
        default:
            if let mark = selectedMark, mark.contains(p, tolerance: 4 * unit) { return .arrow }
            return .crosshair
        }
    }

    static func resizeCursor(_ handle: Handle) -> NSCursor {
        guard case .box(let x, let y) = handle else { return .crosshair }
        if #available(macOS 15.0, *) {
            let place: NSCursor.FrameResizePosition = switch (x, y) {
            case (-1, -1): .topLeft
            case (0, -1): .top
            case (1, -1): .topRight
            case (-1, 0): .left
            case (1, 0): .right
            case (-1, 1): .bottomLeft
            case (0, 1): .bottom
            default: .bottomRight
            }
            return .frameResize(position: place, directions: .all)
        }
        return x == 0 ? .resizeUpDown : y == 0 ? .resizeLeftRight : .crosshair
    }

    /// Shows how thick the stroke will be, centred on where it starts.
    private func dotCursor(_ diameter: CGFloat, _ color: NSColor) -> NSCursor {
        let d = min(60, max(4, diameter)), side = d + 4
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
            color.withAlphaComponent(0.85).setFill()
            dot.fill()
            NSColor.black.withAlphaComponent(0.55).setStroke()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5)).stroke()
            NSColor.white.setStroke()
            dot.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: side / 2, y: side / 2))
    }
}

extension CanvasView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}
