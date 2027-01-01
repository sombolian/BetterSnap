import AppKit

/// The dimmed screen: one panel per display, and the toolbar. The panels are
/// built once and only shown again, so the screen dims the moment it is asked to.
final class CaptureOverlay {
    enum Choice {
        case area(CGRect, lasso: [CGPoint])
        case window(CaptureWindow)
        case color(PickedColor)
        case measured(CGSize)
    }

    private struct Screen {
        let display: CaptureDisplay
        let panel: StagePanel
        let stage: CaptureStage
        let tag: CaptureTag
        let loupe: CaptureLoupe
    }

    var choose: ((Choice, CaptureMode) -> Void)?
    var perform: ((CaptureToolbar.Command) -> Void)?
    var cancel: (() -> Void)?
    /// Asks for the picture of a window the pointer rests on.
    var wantsWindow: ((CaptureWindow) -> Void)?

    let toolbar = CaptureToolbar()
    private var screens: [Screen] = []
    private var selection: CaptureSelection?
    private var surfaces: [CaptureSurface] = []
    private var windows: [CaptureWindow] = []
    private var pictures: [CGWindowID: CGImage] = [:]
    /// The button was released before the picture of the screen arrived.
    private var releasedEarly = false
    /// Keys still held from the shortcut must not constrain the selection.
    private var staleModifiers: NSEvent.ModifierFlags = []
    private(set) var isVisible = false
    var mode: CaptureMode? { selection?.mode }
    var isFrozen: Bool { !surfaces.isEmpty }

    init() {
        toolbar.perform = { [weak self] in self?.handle($0) }
    }

    // MARK: Showing

    /// Creates the panels ahead of time. Drawing them once, invisibly, saves
    /// the first snip that cost.
    func prepare() {
        let displays = CaptureDisplay.all
        guard !isVisible, screens.map(\.display) != displays else { return }
        screens.forEach { $0.panel.close() }
        screens = displays.map(makeScreen)
        for screen in screens {
            screen.panel.alphaValue = 0
            screen.panel.orderFrontRegardless()
            screen.panel.displayIfNeeded()
            screen.panel.orderOut(nil)
            screen.panel.alphaValue = 1
        }
    }

    private func makeScreen(_ display: CaptureDisplay) -> Screen {
        let panel = StagePanel(level: .screenSaver)
        panel.hasShadow = false
        panel.acceptsMouseMovedEvents = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setFrame(ScreenSpace.flip(display.frame), display: false)
        let content = CaptureInput(frame: CGRect(origin: .zero, size: display.frame.size))
        content.overlay = self
        let stage = CaptureStage(display: display), tag = CaptureTag(), loupe = CaptureLoupe()
        content.addSubview(stage)
        let loupeHost = NSView(frame: content.bounds)
        loupeHost.wantsLayer = true
        loupeHost.layer?.addSublayer(loupe)
        loupe.isHidden = true
        loupe.contentsScale = display.scale
        content.addSubview(loupeHost)
        content.addSubview(tag)
        panel.contentView = content
        panel.initialFirstResponder = content
        return Screen(display: display, panel: panel, stage: stage, tag: tag, loupe: loupe)
    }

    func present(_ mode: CaptureMode) {
        prepare()
        BackgroundCursor.allow()
        staleModifiers = NSEvent.modifierFlags.intersection([.shift, .option, .command, .control])
        selection = CaptureSelection(mode: mode, displays: screens.map(\.display), pointer: Self.mouse)
        isVisible = true
        update()
        screens.forEach { $0.panel.orderFrontRegardless() }
        if let display = selection?.display { toolbar.show(on: display, mode: mode) }
        setCursor()
    }

    func setWindows(_ windows: [CaptureWindow]) {
        self.windows = windows
        if isVisible, selection?.mode == .window { update() }
    }

    func setPicture(_ image: CGImage, of window: CaptureWindow) {
        pictures[window.id] = image
        if isVisible, selection?.mode == .window { update() }
    }

    /// The screen is now frozen. Taking the keyboard waits until here, so that
    /// an open menu or a text cursor is still in the picture.
    func freeze(_ surfaces: [CaptureSurface]) {
        guard isVisible else { return }
        self.surfaces = surfaces
        for screen in screens {
            screen.stage.setPicture(surfaces.first { $0.frame == screen.display.frame }?.image)
        }
        let active = screens.first { $0.display == selection?.display } ?? screens.first
        active?.panel.makeKey()
        update()
        if releasedEarly { release() }
    }

    func dismiss() {
        guard isVisible else { return }
        isVisible = false
        toolbar.hide()
        for screen in screens {
            screen.panel.orderOut(nil)
            screen.stage.setPicture(nil)
            screen.stage.show(.nothing)
            screen.tag.isHidden = true
            screen.loupe.isHidden = true
            screen.loupe.clear()
        }
        selection = nil
        surfaces = []
        windows = []
        pictures = [:]
        releasedEarly = false
        NSCursor.arrow.set()
    }

    // MARK: Input

    private static var mouse: CGPoint { ScreenSpace.flip(NSEvent.mouseLocation) }

    private func handle(_ command: CaptureToolbar.Command) {
        guard isVisible else { return }
        if case .mode(let mode) = command {
            selection?.mode = mode
            if let display = selection?.display { toolbar.show(on: display, mode: mode) }
            update()
        } else {
            perform?(command)
        }
    }

    fileprivate func pointer(_ event: NSEvent) {
        pointer(event.type, at: event.cgEvent?.location ?? Self.mouse, event.modifierFlags)
    }

    func pointer(_ type: NSEvent.EventType, at point: CGPoint, _ modifiers: NSEvent.ModifierFlags = []) {
        guard isVisible, selection != nil else { return }
        applyModifiers(modifiers)
        switch type {
        case .leftMouseDown:
            selection?.press(at: point)
        case .leftMouseUp:
            selection?.move(to: point)
            release()
            return
        case .rightMouseDown:
            cancel?()
            return
        default:
            let before = selection?.display
            selection?.move(to: point)
            if selection?.anchor == nil, let display = selection?.display, display != before {
                toolbar.show(on: display, mode: selection?.mode ?? .area)
            }
        }
        update()
    }

    fileprivate func key(_ event: NSEvent) {
        guard isVisible else { return }
        applyModifiers(event.modifierFlags)
        if event.type == .keyDown || event.type == .keyUp {
            let down = event.type == .keyDown
            switch event.keyCode {
            case 53 where down: cancel?(); return
            case 49 where selection?.anchor != nil: selection?.isMoving = down
            case 49 where down && !event.isARepeat:
                handle(.mode(selection?.mode == .window ? .area : .window))
            case 123...126 where down: nudge(event.keyCode)
            default: break
            }
        }
        update()
    }

    private func applyModifiers(_ flags: NSEvent.ModifierFlags) {
        staleModifiers.formIntersection(flags)
        selection?.isConstrained = flags.subtracting(staleModifiers).contains(.shift)
    }

    /// Arrow keys move the pointer by one pixel.
    private func nudge(_ key: UInt16) {
        guard let selection, let display = selection.display else { return }
        let step = 1 / display.scale
        let dx: CGFloat = key == 123 ? -step : key == 124 ? step : 0
        let dy: CGFloat = key == 126 ? -step : key == 125 ? step : 0
        let point = CGPoint(x: selection.pointer.x + dx, y: selection.pointer.y + dy)
        guard selection.displays.contains(where: { $0.frame.contains(point) }) else { return }
        CGWarpMouseCursorPosition(point)
        self.selection?.move(to: point)
    }

    private func release() {
        guard let selection else { return }
        let mode = selection.mode
        guard !surfaces.isEmpty || mode.staysOnOneDisplay else { releasedEarly = true; return }
        releasedEarly = false
        let window = windows.first { $0.frame.contains(selection.pointer) }
        switch mode {
        case .color:
            if let color = surface?.color(at: selection.pointer) { choose?(.color(color), mode); return }
        case .measure:
            if let area = measured { choose?(.measured(pixels(area)), mode); return }
        case .window:
            if let window { choose?(.window(window), mode); return }
        case .area, .freeform, .extractor, .record, .scrolling:
            if let area = selection.area, area.width > 0, area.height > 0 {
                choose?(.area(area, lasso: mode == .freeform ? selection.path : []), mode)
                return
            }
            // A click without a drag takes the window under the pointer.
            if let window, let display = selection.display {
                choose?(mode == .area ? .window(window) : .area(window.frame.intersection(display.frame), lasso: []), mode)
                return
            }
        }
        self.selection?.reset()
        update()
    }

    // MARK: Drawing

    private var surface: CaptureSurface? { surfaces.first { $0.frame == selection?.display?.frame } }
    private var measured: CGRect? {
        guard let selection else { return nil }
        return selection.area ?? surface?.gap(at: selection.pointer)
    }

    private func update() {
        guard let selection else { return }
        let dragging = selection.isDragging
        if dragging { toolbar.hide() }
        else if let display = selection.display, toolbar.frame == .zero { toolbar.show(on: display, mode: selection.mode) }

        var highlight = StageHighlight.nothing
        var label: String?
        switch selection.mode {
        case .color: highlight = .undimmed
        case .measure:
            highlight = .undimmed
            if let area = measured { label = Self.describe(pixels(area)) }
        case .window:
            if let window = windows.first(where: { $0.frame.contains(selection.pointer) }) {
                guard let picture = pictures[window.id] else {
                    // Keep the last highlight for the few milliseconds this takes.
                    wantsWindow?(window)
                    setCursor()
                    return
                }
                highlight = .window(window.frame, picture)
            }
        case .freeform:
            if dragging { highlight = .lasso(selection.path) }
        case .area, .extractor, .record, .scrolling:
            if let area = selection.area {
                highlight = .area(area)
                label = Self.describe(pixels(area))
            }
        }
        for screen in screens {
            screen.stage.show(highlight)
            decorate(screen, selection, label)
        }
        setCursor()
    }

    private func pixels(_ area: CGRect) -> CGSize {
        if !surfaces.isEmpty, area.width > 0, area.height > 0 { return CaptureSurface.pixelSize(area, in: surfaces) }
        let scale = selection?.display?.scale ?? 1
        return CGSize(width: area.width * scale, height: area.height * scale)
    }

    static func describe(_ size: CGSize) -> String { "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))" }

    /// The label and the loupe, on the display that has the pointer.
    private func decorate(_ screen: Screen, _ selection: CaptureSelection, _ label: String?) {
        let isHere = screen.display == selection.display
        let point = CGPoint(x: selection.pointer.x - screen.display.frame.minX,
                            y: selection.pointer.y - screen.display.frame.minY)
        let bounds = CGRect(origin: .zero, size: screen.display.frame.size)
        let isPicking = selection.mode == .color, isMeasuring = selection.mode == .measure
        let overToolbar = toolbar.frame.contains(selection.pointer)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        screen.stage.measure(isMeasuring && isHere && !overToolbar ? measured : nil, at: selection.pointer)
        guard isHere, !overToolbar, let surface, isPicking || isMeasuring else {
            screen.loupe.isHidden = true
            screen.tag.isOnLight = false
            if isHere, let label, !overToolbar { screen.tag.show(label, near: point, in: bounds) } else { screen.tag.isHidden = true }
            return
        }
        let radius = CaptureLoupe.diameter / 2
        var center = point
        if isMeasuring {
            // Beside the pointer: what is being measured has to stay visible.
            center.x += point.x + radius * 2 + 30 < bounds.width ? radius + 22 : -radius - 22
            center.y += point.y + radius * 2 + 70 < bounds.height ? radius + 22 : -radius - 22
        }
        screen.loupe.isHidden = false
        screen.loupe.position = CGPoint(x: center.x, y: bounds.height - center.y)
        screen.loupe.show(surface, at: selection.pointer)
        let color = isPicking ? surface.color(at: selection.pointer) : nil
        // The screen is not dimmed here, so the label has to suit what is behind it.
        let place = CGPoint(x: screen.display.frame.minX + center.x, y: screen.display.frame.minY + center.y + radius + 20)
        screen.tag.isOnLight = surface.isLight(around: place, radius: 24)
        screen.tag.show(color?.hex ?? label ?? "", swatch: color?.color, below: center, distance: radius + 8, in: bounds)
    }

    fileprivate func setCursor() {
        guard isVisible, let selection else { return }
        if toolbar.frame.contains(selection.pointer) && !selection.isDragging { NSCursor.arrow.set() }
        else if selection.mode == .color { BackgroundCursor.none.set() }
        else if selection.isMoving { NSCursor.closedHand.set() }
        else if selection.mode == .window { NSCursor.arrow.set() }
        else { NSCursor.crosshair.set() }
    }
}

/// Takes the keyboard without activating the app, so the user's own window
/// keeps its place and its selection.
private final class StagePanel: FloatingPanel {
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Collects pointer and keyboard events and hands them to the overlay.
private final class CaptureInput: NSView {
    weak var overlay: CaptureOverlay?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .cursorUpdate], owner: self))
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(point) ? self : nil }
    override func mouseMoved(with event: NSEvent) { overlay?.pointer(event) }
    override func cursorUpdate(with event: NSEvent) { overlay?.setCursor() }
    override func mouseDown(with event: NSEvent) { overlay?.pointer(event) }
    override func mouseDragged(with event: NSEvent) { overlay?.pointer(event) }
    override func mouseUp(with event: NSEvent) { overlay?.pointer(event) }
    override func rightMouseDown(with event: NSEvent) { overlay?.pointer(event) }
    override func keyDown(with event: NSEvent) { overlay?.key(event) }
    override func keyUp(with event: NSEvent) { overlay?.key(event) }
    override func flagsChanged(with event: NSEvent) { overlay?.key(event) }
}

/// macOS lets only the active app change the pointer. We are never active.
enum BackgroundCursor {
    static let none = NSCursor(image: NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }, hotSpot: .zero)
    private static var done = false

    static func allow() {
        guard !done else { return }
        done = true
        typealias Connection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
        guard let connection = dlsym(everywhere, "CGSMainConnectionID"),
              let set = dlsym(everywhere, "CGSSetConnectionProperty") else { return }
        let id = unsafeBitCast(connection, to: Connection.self)()
        _ = unsafeBitCast(set, to: SetProperty.self)(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}
