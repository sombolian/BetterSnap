import AppKit

// One editor window from opening to closing, without showing it. A stand-in
// takes the place of the capture half, so no clipboard or file is touched.

@main
enum EditorTests {
    final class Services: SnipServices {
        var copied: Snip?, saved: Snip?, updated: Snip?, text: String?
        var toasts = 0, pins = 0
        var answer: Result<URL, Error>? = .success(URL(fileURLWithPath: "/dev/null"))
        var openEditors = [Bool]()
        func editorsChanged(open: Bool) { openEditors.append(open) }
        func newSnip() {}
        func copy(_ snip: Snip) { copied = snip }
        func copyText(_ text: String) { self.text = text }
        func save(_ snip: Snip, on window: NSWindow?, done: @escaping (Result<URL, Error>?) -> Void) { saved = snip; done(answer) }
        func pin(_ snip: Snip) { pins += 1 }
        var canUpload: Bool { false }
        func upload(_ snip: Snip) {}
        func updated(_ snip: Snip) { updated = snip }
        func dragWriter(for snip: Snip) -> NSPasteboardWriting { snip.nsImage }
        func toast(_ message: String, symbol: String) { toasts += 1 }
    }

    static func main() {
        VisionHelper.answerIfAsked()
        NSApplication.shared.setActivationPolicy(.prohibited)
        savingAndNagging()
        stylesAndUndo()
        escapeOrder()
        textMode()
        betterTextWaitsForTheSelection()
        wholePicture()
        combining()
        onePerSnip()
        closingFreesEverything()
        print("Editor tests passed")
    }

    static func picture(_ w: Int = 1000, _ h: Int = 600) -> CGImage {
        let context = CanvasPainter.context(CGSize(width: w, height: h))!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (i, line) in ["Harbour office", "Write to crew@pier.example", "Call +1 (555) 010-0199"].enumerated() {
            (line as NSString).draw(at: CGPoint(x: 60, y: h - 100 - i * 90), withAttributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    static func open(_ services: Services, _ image: CGImage = picture()) -> EditorWindow {
        EditorWindow(Snip(image: image, scale: 2), services: services, styles: EditorStyles(defaults: nil))
    }

    static func draw(_ window: EditorWindow, _ a: CGPoint, _ b: CGPoint) {
        let canvas = window.model.canvas
        func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        canvas.mouseDown(with: event(.leftMouseDown, a))
        canvas.mouseDragged(with: event(.leftMouseDragged, b))
        canvas.mouseUp(with: event(.leftMouseUp, b))
    }

    static func wait(_ what: String, _ ready: () -> Bool) {
        let end = Date().addingTimeInterval(15)
        while !ready() {
            precondition(Date() < end, "Waited too long for \(what)")
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    static func savingAndNagging() {
        let services = Services(), window = open(services), model = window.model
        precondition(window.windowShouldClose(window), "An untouched snip closes at once")
        precondition(model.current?.image === model.snip.image, "Nothing changed, nothing redrawn")
        model.choose(.rectangle)
        draw(window, CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200))
        precondition(model.hasChanges && window.isDocumentEdited)
        model.copy()
        precondition(!model.hasChanges && services.copied?.id == model.snip.id && services.updated != nil, "Copied work is safe")
        precondition(window.windowShouldClose(window), "It must not ask again after copying")
        model.undo()
        precondition(model.hasChanges, "Going back is a change as well")
        model.redo()
        precondition(!model.hasChanges, "Back at the copied state")
        draw(window, CGPoint(x: 400, y: 100), CGPoint(x: 500, y: 200))
        services.answer = nil
        model.save()
        precondition(model.hasChanges, "A cancelled save saves nothing")
        services.answer = .success(URL(fileURLWithPath: "/dev/null"))
        model.save()
        precondition(!model.hasChanges && services.saved!.image.width == 1000)
        window.close()
    }

    static func stylesAndUndo() {
        let window = open(Services()), model = window.model
        model.choose(.rectangle)
        draw(window, CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200))
        for size in 5...15 { model.restyle(.rectangle) { $0.size = CGFloat(size) } }
        model.endStyling()
        precondition(model.selection?.size == 30, "Sizes are in points: 15 at 2x")
        precondition(model.styles[.rectangle].size == 15, "The next one looks the same")
        model.pickShape(.ellipse)
        precondition(model.selection?.tool == .ellipse && model.tool == .ellipse)
        model.undo()
        precondition(model.canvas.state.marks[0].tool == .rectangle)
        model.undo()
        precondition(model.canvas.state.marks[0].size == 7, "The whole slider drag is one step")
        // Pressing the active tool opens its choices, pressing again closes them.
        model.choose(.pen)
        model.press(.pen)
        precondition(model.popover == .pen)
        model.press(.pen)
        precondition(model.popover == nil)
        window.close()
    }

    static func escapeOrder() {
        let window = open(Services()), model = window.model
        model.choose(.arrow)
        draw(window, CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200))
        model.popover = .arrow
        model.escape(); precondition(model.popover == nil && model.selection != nil)
        model.escape(); precondition(model.selection == nil && model.tool == .arrow)
        model.escape(); precondition(model.tool == .select)
        model.choose(.crop)
        precondition(model.panel == .crop)
        model.escape(); precondition(model.panel == nil && model.tool == .select && model.canvas.crop == nil)
        model.enterText()
        model.escape(); precondition(!model.isReadingText)
        model.copyPicture()
        window.close()
    }

    static func textMode() {
        let services = Services(), window = open(services), model = window.model
        let frame = window.frame, zoom = model.viewport.magnification
        model.enterText()
        wait("the text") { model.page != nil }
        precondition(window.frame == frame && model.viewport.magnification == zoom, "Same window, same size")
        model.copyAllText()
        precondition(services.text == "Harbour office\nWrite to crew@pier.example\nCall +1 (555) 010-0199", services.text ?? "nothing")
        model.redact([.email, .phone])
        precondition(model.canvas.state.marks.count == 2 && model.page!.string() == "Harbour office\nWrite to\nCall", model.page!.string())
        model.undo()
        precondition(model.canvas.state.marks.isEmpty && model.page!.string().contains("crew@pier.example"), "Undo brings the text back")
        model.redact([.email])
        precondition(model.canvas.state.marks.count == 1)
        model.toggleText()
        precondition(!model.isReadingText && model.canvas.subviews.isEmpty)
        // A second time it is there at once.
        model.toggleText()
        precondition(model.page != nil, "Text that was read once must be ready")
        window.close()
    }

    /// Small print is shown as soon as it is read, and corrected a moment later.
    /// The correction must not take a selection away.
    static func betterTextWaitsForTheSelection() {
        let usual = TextReader.wide, gate = DispatchSemaphore(value: 0)
        defer { TextReader.wide = usual }
        TextReader.wide = { _, lines, _ in
            await withCheckedContinuation { done in
                DispatchQueue.global().async {
                    gate.wait()
                    done.resume(returning: lines.enumerated().map { index, box in
                        // Sixteen letters over the whole line, the same for each.
                        "Corrected text \(index + 1)".enumerated().map { place, letter in
                            let step = Double(box.width) / 16
                            return SeenCharacter(text: String(letter), minX: Double(box.minX) + Double(place) * step, maxX: Double(box.minX) + Double(place + 1) * step, sure: 1)
                        }
                    })
                }
            }
        }
        let context = CanvasPainter.context(CGSize(width: 500, height: 160))!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 500, height: 160))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (i, line) in ["Harbour office", "Morning ferry", "Evening ferry"].enumerated() {
            (line as NSString).draw(at: CGPoint(x: 30, y: 110 - i * 35), withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        let services = Services(), model = EditorModel(Snip(image: context.makeImage()!, scale: 1), services: services)
        model.enterText()
        wait("the first text") { model.page?.lines.count == 3 }
        precondition(model.page?.lines[0].string == "Harbour office")
        model.textView!.selectAll(nil)
        let before = model.textView!.selection
        // Copying everything waits for the better text.
        model.copyAllText()
        precondition(services.text == nil)
        gate.signal()
        wait("the copy") { services.text != nil }
        precondition(services.text?.hasPrefix("Corrected text 1") == true, services.text ?? "")
        precondition(model.textView!.selection == before && model.page?.lines[0].string == "Harbour office", "The selection was taken away")
        _ = model.textView!.clearSelection()
        wait("the better text") { model.page?.lines[0].string == "Corrected text 1" }
    }

    static func wholePicture() {
        let window = open(Services()), model = window.model, canvas = model.canvas
        model.choose(.step)
        draw(window, CGPoint(x: 100, y: 100), CGPoint(x: 100, y: 100))
        model.apply(ImageChange(turns: 1))
        wait("turning") { canvas.state.size == CGSize(width: 600, height: 1000) }
        precondition(canvas.state.marks.isEmpty)
        model.undo()
        precondition(canvas.state.size == CGSize(width: 1000, height: 600) && canvas.state.marks.count == 1, "Undo brings the marks back")
        model.open(.resize)
        model.change.size = CGSize(width: 500, height: 300)
        model.applyPanel()
        wait("resizing") { canvas.state.size == CGSize(width: 500, height: 300) }
        model.open(.backdrop)
        model.change.padding = 40
        model.applyPanel()
        wait("the background") { canvas.state.size == CGSize(width: 580, height: 380) }
        model.open(.adjust)
        let revision = canvas.history.revision
        model.closePanel()
        precondition(canvas.history.revision == revision && model.panel == nil, "Cancel changes nothing")
        window.close()
    }

    static func combining() {
        let window = open(Services()), model = window.model
        model.startCombining([picture(500, 200), picture(1000, 300)])
        precondition(model.panel == .combine && model.pile.items.count == 3)
        model.pile.gap = 20
        model.applyPanel()
        wait("combining") { model.canvas.state.size.height > 600 }
        precondition(model.canvas.state.size == CGSize(width: 500, height: 300 + 20 + 200 + 20 + 150))
        model.undo()
        precondition(model.canvas.state.size == CGSize(width: 1000, height: 600))
        window.close()
    }

    static func onePerSnip() {
        let services = Services(), presenter = EditorPresenter(services: services)
        let a = Snip(image: picture(), scale: 2), b = Snip(image: picture(), scale: 2)
        var answers = [String?]()
        presenter.readText(a) { answers.append($0) }
        wait("the text") { answers.count == 1 }
        precondition(answers[0]?.hasPrefix("Harbour office") == true)
        presenter.open(a); presenter.open(a); presenter.openText(b)
        let windows = NSApp.windows.compactMap { $0 as? EditorWindow }.filter(\.isVisible)
        precondition(windows.count == 2, "Opening a snip again brings its window forward")
        precondition(windows.contains { $0.model.isReadingText } && services.openEditors == [true])
        precondition(!presenter.hasUnsavedWork)
        windows.forEach { $0.close() }
        precondition(services.openEditors == [true, false])
    }

    /// Everything a window held must go with it, also after it was used.
    static func closingFreesEverything() {
        weak var image: CGImage?
        weak var model: EditorModel?
        weak var canvas: CanvasView?
        weak var gone: EditorWindow?
        autoreleasepool {
            let window = open(Services(), picture(1400, 900))
            (image, model, canvas, gone) = (window.model.snip.image, window.model, window.model.canvas, window)
            window.model.choose(.rectangle)
            draw(window, CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200))
            window.model.enterText()
            wait("the text") { window.model.page != nil }
            window.model.open(.adjust)
            window.model.change.brightness = 0.1
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            window.model.closePanel()
            window.close()
        }
        let end = Date().addingTimeInterval(5)
        while Date() < end, image != nil || model != nil || canvas != nil || gone != nil {
            autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        precondition(gone == nil, "The window stays in memory")
        precondition(model == nil, "The model stays in memory")
        precondition(canvas == nil, "The canvas stays in memory")
        precondition(image == nil, "The picture stays in memory")
    }
}
