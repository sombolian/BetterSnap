import AppKit

// Marks, undo and what is saved. Every picture is invented and the pointer
// events go straight to the view, so nothing on the screen is touched.

@main
enum CanvasTests {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        exportKeepsEveryPixel()
        exportMatchesTheCanvas()
        hidingDestroysThePixels()
        hidingWorksOnMarksBelow()
        undoGoesAllTheWay()
        undoRepeatsPictureSteps()
        pointerDrawsWhereItIs()
        hitTesting()
        eraserAndSteps()
        typing()
        cropping()
        escapeBacksOut()
        print("Canvas tests passed")
    }

    // MARK: Helpers

    static func picture(_ w: Int = 400, _ h: Int = 240, space: CFString = CGColorSpace.sRGB, _ draw: ((CGContext) -> Void)? = nil) -> CGImage {
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: space)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: 1, y: -1)
        draw?(context)
        return context.makeImage()!
    }

    static func bytes(_ image: CGImage) -> [UInt8] {
        // Rows without padding, which may hold anything.
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeRawBufferPointer(start: context.data!, count: context.bytesPerRow * image.height))
    }

    static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        bytes(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!).prefix(4).map(Int.init)
    }

    static func write(_ text: String, _ p: CGPoint, _ size: CGFloat, _ context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        (text as NSString).draw(at: p, withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
    }

    static func mark(_ tool: EditorTool, _ a: CGPoint, _ b: CGPoint, size: CGFloat = 6) -> Mark {
        Mark(tool, from: a, to: b, color: .red, size: size, scale: 2)
    }

    final class Stage {
        let canvas: CanvasView
        let window: NSWindow
        init(_ image: CGImage = picture()) {
            canvas = CanvasView(image, scale: 2, styles: EditorStyles(defaults: nil))
            window = NSWindow(contentRect: canvas.bounds, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = canvas
            canvas.choose = { [weak canvas] in canvas?.tool = $0 }
        }
        func event(_ type: NSEvent.EventType, _ p: CGPoint, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.convert(p, to: nil), modifierFlags: flags, timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func drag(_ points: CGPoint..., flags: NSEvent.ModifierFlags = []) {
            canvas.mouseDown(with: event(.leftMouseDown, points[0], flags))
            for p in points.dropFirst() { canvas.mouseDragged(with: event(.leftMouseDragged, p, flags)) }
            canvas.mouseUp(with: event(.leftMouseUp, points.last!, flags))
        }
        var saved: CGImage { canvas.painter.flatten(canvas.state)! }
    }

    // MARK: Saving

    static func exportKeepsEveryPixel() {
        let source = picture(space: CGColorSpace.displayP3) { write("Exact pixels", CGPoint(x: 20, y: 20), 30, $0) }
        precondition(CanvasPainter().flatten(CanvasState(source: source)) === source, "An unmarked picture must not be redrawn")
        let one = mark(.rectangle, CGPoint(x: 300, y: 150), CGPoint(x: 380, y: 220))
        let flat = CanvasPainter().flatten(CanvasState(source: source, marks: [one]))!
        precondition(flat.colorSpace?.name == CGColorSpace.displayP3, "The colours of the display were lost")
        let area = CGRect(x: 0, y: 0, width: 280, height: 240)
        precondition(bytes(source.cropping(to: area)!) == bytes(flat.cropping(to: area)!), "Pixels away from the mark changed")
    }

    static func exportMatchesTheCanvas() {
        let stage = Stage(picture { write("Same on screen and in the file", CGPoint(x: 20, y: 100), 24, $0) })
        // The view draws in strips, as it does while something is dragged.
        func check(_ what: String) {
            let whole = CanvasPainter.context(stage.canvas.state.size)!, parts = CanvasPainter.context(stage.canvas.state.size)!
            for context in [whole, parts] { context.translateBy(x: 0, y: 240); context.scaleBy(x: 1, y: -1) }
            stage.canvas.painter.draw(stage.canvas.state, in: whole)
            for x in stride(from: 0, to: 400, by: 37) {
                stage.canvas.painter.draw(stage.canvas.state, in: parts, dirty: CGRect(x: x, y: 0, width: 37, height: 240))
            }
            let a = bytes(whole.makeImage()!), b = bytes(parts.makeImage()!)
            // Core Graphics rounds the edge of a curve differently per clip, by a shade or two.
            let worst = zip(a, b).map { abs(Int($0) - Int($1)) }.max()!
            precondition(worst <= 8, "Redrawing a part of \(what) differs by \(worst)")
            precondition(zip(a, bytes(stage.saved)).allSatisfy { $0 == $1 }, "The file differs from the canvas: \(what)")
        }
        for (i, tool) in [EditorTool.arrow, .rectangle, .pen, .highlighter, .hide, .step, .measure, .spotlight].enumerated() {
            stage.canvas.tool = tool
            stage.drag(CGPoint(x: 20 + i * 40, y: 30), CGPoint(x: 60 + i * 40, y: 120), CGPoint(x: 90 + i * 36, y: 190))
            stage.canvas.selected = nil
            check(tool.name)
        }
    }

    // MARK: Hiding

    static func hidingDestroysThePixels() {
        func secret(_ text: String) -> CGImage { picture { write(text, CGPoint(x: 40, y: 40), 28, $0) } }
        let a = secret("PIN 4826 1957"), b = secret("PIN 7301 6648")
        let area = CGRect(x: 30, y: 36, width: 260, height: 44)
        for cover in Cover.allCases {
            var hide = mark(.hide, area.origin, CGPoint(x: area.maxX, y: area.maxY), size: 12)
            hide.cover = cover
            let flat = CanvasPainter().flatten(CanvasState(source: a, marks: [hide]))!
            let hidden = bytes(flat.cropping(to: area)!)
            if cover == .solid {
                precondition(hidden.enumerated().allSatisfy { $0.offset % 4 == 3 ? $0.element == 255 : $0.element == 0 }, "Black must be black")
                continue
            }
            // What is left is no closer to the real text than to another one.
            func distance(_ other: CGImage) -> Double {
                let coarse = CanvasPainter.scramble(other.cropping(to: area)!, tile: 1, seed: UUID()) != nil ? bytes(other.cropping(to: area)!) : []
                return zip(hidden, coarse).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(hidden.count)
            }
            precondition(abs(distance(a) - distance(b)) < 3, "\(cover) tells the texts apart")
            // The tiles have been moved: no two marks hide the same text alike.
            let other = CanvasPainter().flatten(CanvasState(source: a, marks: [hide.copy()].map { var m = $0; m.cover = cover; return m }))!
            precondition(bytes(other.cropping(to: area)!) != hidden, "\(cover) can be repeated by trying texts")
            precondition(pixel(flat, 20, 20) == [255, 255, 255, 255], "Hiding reached outside its box")
        }
    }

    static func hidingWorksOnMarksBelow() {
        let source = picture { $0.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); $0.fill(CGRect(x: 100, y: 50, width: 80, height: 80)) }
        var black = mark(.hide, CGPoint(x: 90, y: 40), CGPoint(x: 190, y: 140))
        black.cover = .solid
        let blur = mark(.hide, CGPoint(x: 80, y: 30), CGPoint(x: 200, y: 150), size: 12)
        let flat = CanvasPainter().flatten(CanvasState(source: source, marks: [black, blur]))!
        let center = pixel(flat, 140, 90)
        precondition(center[2] <= center[0] + 2, "A blur on top brought back what was covered")
    }

    // MARK: Undo

    static func undoGoesAllTheWay() {
        let stage = Stage(), canvas = stage.canvas
        var states = [canvas.state]
        canvas.tool = .rectangle
        stage.drag(CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 100)); states.append(canvas.state)
        canvas.duplicateSelected(); states.append(canvas.state)
        canvas.tool = .arrow
        stage.drag(CGPoint(x: 200, y: 200), CGPoint(x: 300, y: 60)); states.append(canvas.state)
        canvas.deleteSelected(); states.append(canvas.state)
        canvas.crop = CGRect(x: 10, y: 10, width: 200, height: 150); canvas.applyCrop(); states.append(canvas.state)
        let revision = canvas.history.revision
        for expected in states.dropLast().reversed() {
            canvas.undo()
            precondition(canvas.state.marks == expected.marks && canvas.state.size == expected.size, "Undo went somewhere else")
        }
        precondition(!canvas.history.canUndo && canvas.history.revision == 0)
        for expected in states.dropFirst() {
            canvas.redo()
            precondition(canvas.state.marks == expected.marks && canvas.state.size == expected.size, "Redo went somewhere else")
        }
        precondition(canvas.history.revision == revision && !canvas.history.canRedo)
        // Slider movements between begin and commit are one step.
        canvas.selected = canvas.state.marks[0].id
        canvas.history.begin()
        for size in 1...20 { canvas.restyle { $0.size = CGFloat(size) } }
        canvas.history.commit()
        canvas.undo()
        precondition(canvas.state.marks == states.last!.marks, "One slider drag must be one step")
    }

    static func undoRepeatsPictureSteps() {
        let source = picture { write("Turn me", CGPoint(x: 40, y: 90), 40, $0) }
        let history = CanvasHistory(source)
        history.edit { $0.append(mark(.step, CGPoint(x: 60, y: 60), CGPoint(x: 60, y: 60), size: 30)) }
        let marks = history.state.marks
        precondition(history.apply([.burn(marks), .change(ImageChange(turns: 1))], marks: []))
        let turned = bytes(history.state.source)
        precondition(history.state.size == CGSize(width: 240, height: 400))
        history.apply([.change(ImageChange(size: CGSize(width: 120, height: 200)))], marks: [])
        let small = bytes(history.state.source)
        let packed = PictureStep.pack(history.state.source)!
        history.apply([packed], marks: [])
        precondition(bytes(history.state.source) == small, "Packing changed the picture")
        history.undo(); history.undo()
        precondition(bytes(history.state.source) == turned, "Repeating the steps gave another picture")
        history.undo()
        precondition(history.state.source === source && history.state.marks == marks, "The original must come back itself")
        history.redo(); history.redo()
        precondition(bytes(history.state.source) == small)
        // Four quarter turns are lossless.
        var image = source
        for _ in 0..<4 { image = ImageChange(turns: 1).apply(to: image)! }
        precondition(bytes(image) == bytes(source), "Turning blurred the picture")
        precondition(pixel(ImageChange(flipX: true).apply(to: source)!, 399 - 45, 110) == pixel(source, 45, 110))
    }

    // MARK: Pointer

    static func pointerDrawsWhereItIs() {
        let stage = Stage(), canvas = stage.canvas
        canvas.tool = .pen
        stage.drag(CGPoint(x: 50, y: 50), CGPoint(x: 80.5, y: 70.25), CGPoint(x: 120, y: 60), CGPoint(x: 180.5, y: 130.5))
        let stroke = canvas.state.marks[0]
        precondition(stroke.points.first == CGPoint(x: 50, y: 50) && stroke.points.last == CGPoint(x: 180.5, y: 130.5))
        precondition(stroke.centerline.currentPoint == CGPoint(x: 180.5, y: 130.5), "The line must end at the pointer")
        precondition(canvas.selected == nil, "A pen stroke must not be boxed after drawing")
        // Redrawing only the end of a growing stroke must leave no trace of the old end.
        var before = mark(.highlighter, CGPoint(x: 20, y: 20), CGPoint(x: 20, y: 20), size: 20)
        before.points = (0..<12).map { CGPoint(x: 20 + $0 * 25, y: 120 + ($0 % 3) * 30) }
        var after = before
        after.points.append(CGPoint(x: 330, y: 30))
        let source = picture(), painter = CanvasPainter(), fresh = after.freshBounds(since: before)!
        let patched = CanvasPainter.context(CGSize(width: 400, height: 240))!, whole = CanvasPainter.context(CGSize(width: 400, height: 240))!
        for context in [patched, whole] { context.translateBy(x: 0, y: 240); context.scaleBy(x: 1, y: -1) }
        painter.draw(CanvasState(source: source, marks: [before]), in: patched)
        painter.draw(CanvasState(source: source, marks: [after]), in: patched, dirty: fresh.integral)
        painter.draw(CanvasState(source: source, marks: [after]), in: whole)
        let worst = zip(bytes(patched.makeImage()!), bytes(whole.makeImage()!)).map { abs(Int($0) - Int($1)) }.max()!
        precondition(worst <= 8, "A growing stroke leaves traces: \(worst)")
        precondition(fresh.width < 200, "Only the end should be redrawn")
        canvas.tool = .rectangle
        stage.drag(CGPoint(x: 200, y: 50), CGPoint(x: 260, y: 80), flags: .shift)
        precondition(canvas.selectedMark!.rect == CGRect(x: 200, y: 50, width: 60, height: 60), "Shift draws a square")
        stage.drag(CGPoint(x: 260, y: 110), CGPoint(x: 280, y: 140))
        precondition(canvas.selectedMark!.rect == CGRect(x: 200, y: 50, width: 80, height: 90), "A corner handle resizes")
        // A click without a drag leaves nothing behind.
        let count = canvas.state.marks.count
        stage.drag(CGPoint(x: 20, y: 200), CGPoint(x: 20, y: 200))
        precondition(canvas.state.marks.count == count)
        // Moving with Option leaves the original.
        canvas.tool = .select
        stage.drag(CGPoint(x: 200, y: 90), CGPoint(x: 230, y: 100), flags: .option)
        precondition(canvas.state.marks.count == count + 1 && canvas.selectedMark!.rect.origin == CGPoint(x: 230, y: 60))
    }

    static func hitTesting() {
        let box = mark(.rectangle, CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 180))
        precondition(box.contains(CGPoint(x: 100, y: 140), tolerance: 4) && !box.contains(CGPoint(x: 150, y: 140), tolerance: 4),
                     "An outline is only hit on its line")
        var full = box
        full.filled = true
        precondition(full.contains(CGPoint(x: 150, y: 140), tolerance: 4))
        var arrow = mark(.arrow, CGPoint(x: 20, y: 20), CGPoint(x: 220, y: 20))
        arrow = arrow.dragged(.bend, to: CGPoint(x: 120, y: 90), square: false)
        precondition(arrow.contains(CGPoint(x: 120, y: 90), tolerance: 3) && !arrow.contains(CGPoint(x: 120, y: 20), tolerance: 3))
        let stage = Stage()
        stage.canvas.history.edit { $0 = [full, { var m = full.copy(); m.color = .blue; return m }()] }
        stage.canvas.tool = .select
        stage.drag(CGPoint(x: 150, y: 140), CGPoint(x: 150, y: 140))
        precondition(stage.canvas.selected == stage.canvas.state.marks[1].id, "The top mark is hit first")
        precondition(!stage.canvas.history.isLive, "A plain click must not count as an edit")
    }

    static func eraserAndSteps() {
        let stage = Stage(), canvas = stage.canvas
        canvas.tool = .step
        for x in [60, 160, 260] { stage.drag(CGPoint(x: x, y: 60), CGPoint(x: x, y: 60)) }
        precondition(canvas.state.marks.map(canvas.state.number) == [1, 2, 3])
        canvas.tool = .eraser
        // One quick swipe, two events far apart.
        stage.drag(CGPoint(x: 10, y: 60), CGPoint(x: 200, y: 60))
        precondition(canvas.state.marks.count == 1 && canvas.state.number(of: canvas.state.marks[0]) == 1, "Steps renumber themselves")
        canvas.undo()
        precondition(canvas.state.marks.count == 3, "One swipe is one step")
    }

    static func typing() {
        let stage = Stage(), canvas = stage.canvas
        canvas.tool = .text
        canvas.mouseDown(with: stage.event(.leftMouseDown, CGPoint(x: 60, y: 60)))
        canvas.field!.insertText("Two\nlines", replacementRange: NSRange(location: 0, length: 0))
        let live = bytes(stage.saved)
        precondition(canvas.finishText() && canvas.subviews.isEmpty)
        precondition(bytes(stage.saved) == live, "Text moved when typing ended")
        precondition(canvas.selectedMark?.text == "Two\nlines")
        canvas.undo()
        precondition(canvas.state.marks.isEmpty)
        // Clicking and typing nothing changes nothing.
        let revision = canvas.history.revision
        canvas.mouseDown(with: stage.event(.leftMouseDown, CGPoint(x: 60, y: 60)))
        canvas.finishText()
        precondition(canvas.state.marks.isEmpty && canvas.history.revision == revision)
    }

    static func cropping() {
        let stage = Stage(picture { $0.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); $0.fill(CGRect(x: 100, y: 60, width: 1, height: 1)) })
        let canvas = stage.canvas
        canvas.history.edit { $0 = [mark(.arrow, CGPoint(x: 150, y: 100), CGPoint(x: 250, y: 150))] }
        canvas.tool = .crop
        precondition(canvas.crop == canvas.state.bounds)
        stage.drag(CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 60))
        precondition(canvas.crop == CGRect(x: 100, y: 60, width: 300, height: 180), "Dragging the corner cuts from there")
        canvas.applyCrop()
        precondition(canvas.state.size == CGSize(width: 300, height: 180) && canvas.tool == .select)
        precondition(pixel(canvas.state.source, 0, 0)[1] < 60, "The crop is off by a pixel")
        precondition(canvas.state.marks[0].start == CGPoint(x: 50, y: 40), "Marks must stay where they point")
    }

    static func escapeBacksOut() {
        let stage = Stage(), canvas = stage.canvas
        canvas.tool = .text
        canvas.mouseDown(with: stage.event(.leftMouseDown, CGPoint(x: 60, y: 60)))
        canvas.field!.insertText("Hi", replacementRange: NSRange(location: 0, length: 0))
        precondition(canvas.escape() && canvas.field == nil && canvas.selected != nil)
        precondition(canvas.escape() && canvas.selected == nil && canvas.tool == .text)
        precondition(canvas.escape() && canvas.tool == .select)
        precondition(!canvas.escape(), "Then it is up to the window")
        precondition(canvas.state.marks.count == 1, "Esc keeps the text")
    }
}
