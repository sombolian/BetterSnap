import AppKit
import SwiftUI

/// Snips that stay on top of everything. Drag to move, scroll or pinch to
/// resize, double-click to edit, right-click for the rest.
final class Pinboard {
    var makeMenu: ((Snip) -> NSMenu)?
    var open: ((Snip) -> Void)?
    private var pins: [PinnedSnip] = []
    var isEmpty: Bool { pins.isEmpty }

    func pin(_ snip: Snip) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? .main else { return }
        let pin = PinnedSnip(snip, on: screen, step: CGFloat(pins.count % 6) * 24)
        pin.closed = { [weak self, weak pin] in self?.pins.removeAll { $0 === pin } }
        pin.edit = { [weak self] in self?.open?(snip) }
        pin.makeMenu = { [weak self] in self?.makeMenu?(snip) ?? NSMenu() }
        pins.append(pin)
        pin.orderFrontRegardless()
    }

    func closeAll() { pins.forEach { $0.dismiss() } }
}

private final class PinnedSnip: FloatingPanel {
    var closed: (() -> Void)?
    var edit: (() -> Void)?
    var makeMenu: (() -> NSMenu)?
    private let full: CGSize

    init(_ snip: Snip, on screen: NSScreen, step: CGFloat) {
        full = snip.pointSize
        super.init(level: .floating)
        let area = screen.visibleFrame
        let factor = min(1, area.width * 0.45 / full.width, area.height * 0.5 / full.height)
        let size = CGSize(width: max(60, (full.width * factor).rounded()), height: max(40, (full.height * factor).rounded()))
        setFrame(NSRect(x: area.maxX - size.width - 28 - step, y: area.maxY - size.height - 28 - step,
                        width: size.width, height: size.height), display: false)
        // The picture is the whole window, so the window casts the shadow.
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let picture = PinPicture(frame: NSRect(origin: .zero, size: size))
        picture.wantsLayer = true
        picture.layer?.contents = snip.image
        picture.layer?.contentsGravity = .resizeAspect
        picture.layer?.minificationFilter = .trilinear
        picture.layer?.cornerRadius = 8
        picture.layer?.cornerCurve = .continuous
        picture.layer?.masksToBounds = true
        picture.autoresizingMask = [.width, .height]
        picture.setAccessibilityElement(true)
        picture.setAccessibilityRole(.image)
        picture.setAccessibilityLabel("Pinned snip")
        picture.toolTip = "Drag to move, scroll to resize, double-click to edit"
        contentView = picture
        invalidateShadow()
    }

    func dismiss() {
        closed?()
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; animator().alphaValue = 0 }) { self.close() }
    }

    /// Grows and shrinks around the pointer.
    func zoom(by factor: CGFloat) {
        guard let area = (screen ?? .main)?.visibleFrame else { return }
        let largest = min(area.width / full.width, area.height / full.height, 4), smallest = max(60 / full.width, 40 / full.height)
        let scale = min(max(frame.width / full.width * factor, min(smallest, largest)), largest)
        let size = CGSize(width: (full.width * scale).rounded(), height: (full.height * scale).rounded())
        let mouse = NSEvent.mouseLocation
        let x = min(max((mouse.x - frame.minX) / frame.width, 0), 1), y = min(max((mouse.y - frame.minY) / frame.height, 0), 1)
        setFrame(NSRect(x: frame.minX + (frame.width - size.width) * x, y: frame.minY + (frame.height - size.height) * y,
                        width: size.width, height: size.height), display: true)
        invalidateShadow()
    }

    fileprivate func menu() -> NSMenu {
        let menu = makeMenu?() ?? NSMenu()
        menu.addItem(.separator())
        let opacity = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        opacity.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
        let levels = NSMenu()
        for percent in [100, 75, 50, 25] {
            let item = ActionItem("\(percent)%") { [weak self] in self?.alphaValue = CGFloat(percent) / 100 }
            item.state = Int((alphaValue * 100).rounded()) == percent ? .on : .off
            levels.addItem(item)
        }
        opacity.submenu = levels
        menu.addItem(opacity)
        menu.addItem(ActionItem("Close", "xmark") { [weak self] in self?.dismiss() })
        return menu
    }
}

private final class PinPicture: NSView {
    private var pin: PinnedSnip? { window as? PinnedSnip }
    private var closeButton: NSView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }
    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { pin?.menu() }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { pin?.edit?() } else { pin?.performDrag(with: event) }
    }
    override func scrollWheel(with event: NSEvent) {
        pin?.zoom(by: 1 + event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.004 : 0.06))
    }
    override func magnify(with event: NSEvent) { pin?.zoom(by: 1 + event.magnification) }

    override func mouseEntered(with event: NSEvent) {
        if closeButton == nil {
            let button = FirstMouseHostingView(rootView: PinCloseButton { [weak self] in self?.pin?.dismiss() })
            let size = button.fittingSize
            button.frame = NSRect(x: 7, y: bounds.maxY - size.height - 7, width: size.width, height: size.height)
            button.autoresizingMask = [.maxXMargin, .minYMargin]
            addSubview(button)
            closeButton = button
        }
        closeButton?.isHidden = false
    }
    override func mouseExited(with event: NSEvent) { closeButton?.isHidden = true }
}

private struct PinCloseButton: View {
    var action: () -> Void
    var body: some View {
        Button(action: action) { RoundIcon(symbol: "xmark", diameter: 24) }
            .buttonStyle(.glassRound).help("Close").accessibilityLabel("Close pinned snip")
    }
}
