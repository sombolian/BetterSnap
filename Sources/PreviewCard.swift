import AppKit
import SwiftUI

/// The small picture that slides in at the bottom right after a snip. Click to
/// edit, drag it into another app, point at it to keep it.
final class PreviewCard {
    enum Content {
        case snip(Snip)
        case movie(URL, CGImage)
        var image: CGImage {
            switch self { case .snip(let snip): snip.image; case .movie(_, let frame): frame }
        }
    }

    private static let stay: TimeInterval = 6
    private static let margin: CGFloat = 28
    private static let padding: CGFloat = 7

    var open: ((Content) -> Void)?
    var makeMenu: ((Content) -> NSMenu)?

    private let panel = FloatingPanel()
    private let picture = CardPicture()
    private let model = CardModel()
    private var content: Content?
    private var timer: Timer?
    private var isBusy = false { didSet { restartTimer(short: true) } }

    init() {
        let host = FirstMouseHostingView(rootView: CardView(model: model, picture: picture) { [weak self] in self?.dismiss() })
        panel.contentView = host
        picture.clicked = { [weak self] in
            guard let self, let content else { return }
            dismiss(animated: false)
            open?(content)
        }
        picture.menuForContent = { [weak self] in self?.content.flatMap { self?.makeMenu?($0) } }
        picture.writer = { [weak self] in
            switch self?.content {
            case .snip(let snip): SnipDrag.writer(for: snip)
            case .movie(let url, _): url as NSURL
            case nil: nil
            }
        }
        picture.dragging = { [weak self] active, dropped in
            self?.isBusy = active
            if dropped { self?.dismiss() }
        }
        picture.swiped = { [weak self] in self?.dismiss() }
        model.hoverChanged = { [weak self] hovering in self?.isBusy = hovering }
    }

    func show(_ content: Content, on screen: NSScreen?) {
        timer?.invalidate()
        guard let screen = screen ?? .main else { return }
        self.content = content
        let thumbnail = Thumbnail.points(Thumbnail.make(content.image))
        let size = Self.cardSize(for: CGSize(width: content.image.width, height: content.image.height))
        picture.show(thumbnail)
        model.isMovie = if case .movie = content { true } else { false }
        model.isHovering = false
        model.size = size
        let full = CGSize(width: size.width + 2 * (Self.padding + Self.margin), height: size.height + 2 * (Self.padding + Self.margin))
        let area = screen.visibleFrame
        // The margin holds the glass's shadow. The card itself sits 16 points from the corner.
        let end = NSRect(x: area.maxX - full.width + Self.margin - 16, y: area.minY - Self.margin + 16, width: full.width, height: full.height)
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.setFrame(still ? end : end.offsetBy(dx: 48, dy: 0), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(end, display: true)
        }
        restartTimer(short: false)
    }

    func dismiss(animated: Bool = true) {
        timer?.invalidate()
        timer = nil
        guard content != nil else { return }
        content = nil
        let still = !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = animated ? 0.16 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            if !still { panel.animator().setFrameOrigin(NSPoint(x: panel.frame.minX + 40, y: panel.frame.minY)) }
        }, completionHandler: { [weak self] in
            // A new snip may have arrived during the animation.
            guard let self, self.content == nil else { return }
            self.panel.orderOut(nil)
            self.picture.show(nil)
        })
    }

    private func restartTimer(short: Bool) {
        timer?.invalidate()
        timer = nil
        guard content != nil, !isBusy else { return }
        timer = Timer.scheduledTimer(withTimeInterval: short ? 2.5 : Self.stay, repeats: false) { [weak self] _ in
            self?.dismiss()
        }
    }

    /// The picture's own shape, within limits that keep a thin strip clickable.
    static func cardSize(for pixels: CGSize) -> CGSize {
        let factor = min(220 / pixels.width, 150 / pixels.height, 1)
        return CGSize(width: max(96, (pixels.width * factor).rounded()), height: max(56, (pixels.height * factor).rounded()))
    }
}

private final class CardModel: ObservableObject {
    @Published var size = CGSize(width: 200, height: 130)
    @Published var isMovie = false
    @Published var isHovering = false { didSet { if oldValue != isHovering { hoverChanged?(isHovering) } } }
    var hoverChanged: ((Bool) -> Void)?
}

private struct CardView: View {
    @ObservedObject var model: CardModel
    let picture: CardPicture
    var close: () -> Void

    var body: some View {
        CardPictureHost(view: picture)
            .frame(width: model.size.width, height: model.size.height)
            .overlay {
                if model.isMovie {
                    Image(systemName: "play.fill").font(.system(size: 17)).frame(width: 42, height: 42)
                        .glassIsland(in: Circle()).allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .padding(7)
            .glassSlab(cornerRadius: 18)
            .overlay(alignment: .topLeading) {
                Button(action: close) { RoundIcon(symbol: "xmark", diameter: 24) }
                    .buttonStyle(.glassRound).help("Close").accessibilityLabel("Close preview")
                    .offset(x: -7, y: -7)
                    .opacity(model.isHovering ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: model.isHovering)
            }
            .contentShape(Rectangle())
            .onHover { model.isHovering = $0 }
            .padding(28)
    }
}

private struct CardPictureHost: NSViewRepresentable {
    let view: CardPicture
    func makeNSView(context: Context) -> CardPicture { view }
    func updateNSView(_ view: CardPicture, context: Context) {}
}

/// The picture itself: click, drag, swipe and right-click.
private final class CardPicture: NSView, NSDraggingSource {
    var clicked: (() -> Void)?
    var writer: (() -> NSPasteboardWriting?)?
    var dragging: ((_ active: Bool, _ dropped: Bool) -> Void)?
    var swiped: (() -> Void)?
    var menuForContent: (() -> NSMenu?)?
    private var image: NSImage?
    private var pressed: NSPoint?
    private var swipe: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Last snip")
        setAccessibilityHelp("Opens the editor. Drag to use it in another app.")
    }
    required init?(coder: NSCoder) { nil }

    func show(_ image: NSImage?) {
        self.image = image
        layer?.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        layer?.contentsScale = 2
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { clicked?(); return true }
    override func menu(for event: NSEvent) -> NSMenu? { menuForContent?() }
    override func mouseDown(with event: NSEvent) { pressed = event.locationInWindow }
    override func mouseUp(with event: NSEvent) {
        guard pressed != nil else { return }
        pressed = nil
        if bounds.contains(convert(event.locationInWindow, from: nil)) { clicked?() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressed, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3,
              let content = writer?() else { return }
        pressed = nil
        let item = NSDraggingItem(pasteboardWriter: content)
        item.setDraggingFrame(bounds, contents: image)
        dragging?(true, false)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    /// Two fingers to the right put it away, like Apple's own thumbnail.
    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began { swipe = 0 }
        swipe += event.scrollingDeltaX
        if swipe > 40 { swipe = 0; swiped?() }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        dragging?(false, !operation.isEmpty)
    }
}
