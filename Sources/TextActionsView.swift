import AppKit

/// Makes the text in the picture selectable where it is. Lies over the canvas
/// in the same coordinates. Everything but the text is dimmed, so it is clear
/// at a glance what was found.
final class TextActionsView: NSView {
    var page = TextPage() {
        didSet {
            selection = nil
            let isFirst = highlight.isEmpty
            highlight = TextHighlight(page)
            needsDisplay = true
            if isFirst, !highlight.isEmpty { fadeIn() }
            refreshCursor()
        }
    }
    private var highlight = TextHighlight()
    private(set) var selection: Range<TextPosition>? {
        didSet {
            guard oldValue != selection else { return }
            // A new page may already be in place, so the old rects are kept.
            let rects = selection.map(page.rects) ?? []
            for rect in shown + rects { setNeedsDisplay(rect.insetBy(dx: -4, dy: -4)) }
            shown = rects
            if selection == nil, let act = whenDeselected {
                whenDeselected = nil
                DispatchQueue.main.async(execute: act)
            }
        }
    }
    /// Called once, when the selection is gone.
    var whenDeselected: (() -> Void)?
    private var shown = [CGRect]()
    var copyText: ((String) -> Void)?
    var redact: (([CGRect]) -> Void)?
    var unhandledKey: ((NSEvent) -> Bool)?

    private var unit = TextPage.Unit.character
    private var anchor: Range<TextPosition>?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Text in the picture")
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityValue() -> Any? { page.string() }
    override func accessibilitySelectedText() -> String? { selectedText }

    var selectedText: String { selection.map { page.string(in: $0) } ?? "" }

    override func draw(_ dirty: NSRect) {
        // Without any text there is nothing to point out.
        guard !highlight.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        context.beginTransparencyLayer(in: dirty, auxiliaryInfo: nil)
        context.setFillColor(gray: 0, alpha: 0.32)
        context.fill(dirty)
        context.setBlendMode(.clear)
        context.addPath(highlight.onLight)
        context.addPath(highlight.onDark)
        context.fillPath()
        context.setBlendMode(.normal)
        context.setFillColor(gray: 1, alpha: 0.11)
        context.addPath(highlight.onDark)
        context.fillPath()
        context.endTransparencyLayer()

        NSColor.controlAccentColor.withAlphaComponent(0.42).setFill()
        for rect in shown where rect.insetBy(dx: -4, dy: -4).intersects(dirty) {
            let room = rect.height * 0.06
            rect.insetBy(dx: -room, dy: -room).fill(using: .sourceOver)
        }
    }

    private func fadeIn() {
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.1
            animator().alphaValue = 1
        }
    }

    // MARK: Selecting

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard !page.isEmpty else { return }
        let p = convert(event.locationInWindow, from: nil)
        let position = page.position(at: p)
        if event.modifierFlags.contains(.shift), let selection {
            // Extends from the end that is further away, as text views do.
            unit = .character
            let end = position < selection.lowerBound ? selection.upperBound : selection.lowerBound
            anchor = end..<end
            extend(to: p)
            return
        }
        unit = event.clickCount >= 3 ? .line : event.clickCount == 2 ? .word : .character
        let start = unit == .word ? page.word(at: p) : page.unit(unit, at: position)
        anchor = start
        selection = start.isEmpty ? nil : start
    }

    override func mouseDragged(with event: NSEvent) {
        extend(to: convert(event.locationInWindow, from: nil))
        autoscroll(with: event)
    }

    override func mouseUp(with event: NSEvent) { anchor = nil }

    /// Grows by whole words or lines when it began with a double or triple click.
    private func extend(to p: CGPoint) {
        guard let anchor else { return }
        let here = page.unit(unit, at: page.position(at: p))
        let range = min(anchor.lowerBound, here.lowerBound)..<max(anchor.upperBound, here.upperBound)
        selection = range.isEmpty ? nil : range
    }

    override func selectAll(_ sender: Any?) { selection = page.isEmpty ? nil : page.all }

    /// False when there was nothing to clear.
    func clearSelection() -> Bool {
        defer { selection = nil }
        return selection != nil
    }

    @objc func copy(_ sender: Any?) {
        guard !selectedText.isEmpty else { return }
        copyText?(selectedText)
    }

    override func keyDown(with event: NSEvent) {
        if unhandledKey?(event) != true { super.keyDown(with: event) }
    }

    // MARK: Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        if page.isText(at: p), !shown.contains(where: { $0.contains(p) }) {
            let word = page.word(at: p)
            selection = word.isEmpty ? nil : word
        }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ key: String = "", _ value: Any? = nil) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.representedObject = value
        }
        if let link = page.link(at: p) {
            let mail = link.scheme == "mailto"
            add(mail ? "New email" : "Open link", #selector(openLink), "", link)
            add(mail ? "Copy address" : "Copy link", #selector(copyLink), "",
                mail ? link.absoluteString.replacingOccurrences(of: "mailto:", with: "") : link.absoluteString)
            menu.addItem(.separator())
        }
        if selection != nil {
            add("Copy", #selector(copy(_:)), "c")
            add("Redact", #selector(redactSelection))
        }
        if !page.isEmpty { add("Select all", #selector(selectAll(_:)), "a") }
        return menu.items.isEmpty ? nil : menu
    }

    @objc private func openLink(_ item: NSMenuItem) {
        // Only ever a web or mail address: the text comes from a picture.
        guard let url = item.representedObject as? URL, ["http", "https", "mailto"].contains(url.scheme) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func copyLink(_ item: NSMenuItem) { (item.representedObject as? String).map { copyText?($0) } }

    @objc private func redactSelection() {
        redact?(shown.map(TextPage.cover))
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { setCursor(convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { setCursor(convert(event.locationInWindow, from: nil)) }

    private func setCursor(_ p: CGPoint) { (page.isText(at: p) ? NSCursor.iBeam : .arrow).set() }

    private func refreshCursor() {
        guard let window, window.isKeyWindow else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if visibleRect.contains(p) { setCursor(p) }
    }
}
