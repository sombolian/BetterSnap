import AppKit
import Combine
import SwiftUI

/// Everything under the toolbar: the canvas, a panel at the bottom while one is
/// open, and its preview.
final class EditorStage: NSView {
    static let margin: CGFloat = 24
    static let barHeight: CGFloat = 52

    private let model: EditorModel
    private var panel: NSView?
    private var watching: AnyCancellable?
    private let preview = PanelPreview()

    init(model: EditorModel) {
        self.model = model
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 560))
        model.viewport.autoresizingMask = [.width, .height]
        model.viewport.frame = bounds
        addSubview(model.viewport)
        model.showPreview = { [weak self] in self?.show($0) }
        watching = model.$panel.sink { [weak self] in self?.update($0) }
        registerForDraggedTypes([.fileURL])
        arrange()
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        // A touch darker than a white picture.
        NSColor.quaternarySystemFill.setFill()
        dirtyRect.fill(using: .sourceOver)
    }

    override func layout() {
        super.layout()
        arrange()
    }

    private var insets: NSEdgeInsets {
        let bottom = panel.map { $0.frame.height + Self.margin * 1.5 } ?? Self.margin
        return NSEdgeInsets(top: Self.barHeight + Self.margin * 0.5, left: Self.margin, bottom: bottom, right: Self.margin)
    }

    private func arrange() {
        if let panel {
            let size = panel.fittingSize
            panel.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: 20, width: size.width, height: size.height)
        }
        model.viewport.insets = insets
        preview.frame = bounds
        preview.insets = insets
    }

    private func update(_ next: EditorModel.Panel?) {
        if next == nil {
            panel?.removeFromSuperview()
            panel = nil
        } else if panel == nil {
            let host = FirstMouseHostingView(rootView: EditorPanelView(model: model))
            addSubview(host)
            panel = host
        }
        // The panel only knows its new size after this change has gone through.
        DispatchQueue.main.async { [weak self] in self?.arrange() }
    }

    private func show(_ image: CGImage?) {
        if let image {
            if preview.superview == nil { addSubview(preview, positioned: .above, relativeTo: model.viewport) }
            let base = model.canvas.state.size, space = model.change.padding * 2
            preview.show(image, size: model.panel == .combine ? model.pile.layout.size
                         : CGSize(width: base.width + space, height: base.height + space), scale: model.canvas.scale)
        } else { preview.clear() }
        model.viewport.isHidden = image != nil
        arrange()
    }

    // MARK: Dropping pictures

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // The picture itself dragged back in is no new picture.
        sender.draggingSource is CanvasView || pictures(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = pictures(sender)
        model.addFiles(urls)
        return !urls.isEmpty
    }

    private func pictures(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: ["public.image"]]) as? [URL] ?? []
    }
}

/// The result of an open panel, fitted into the same space as the canvas.
private final class PanelPreview: NSView {
    private let picture = CALayer()
    private var natural = CGSize.zero
    var insets = NSEdgeInsets() { didSet { place() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        picture.shadowOpacity = 0.28
        picture.shadowRadius = 7
        picture.shadowOffset = CGSize(width: 0, height: -1.5)
        layer?.addSublayer(picture)
    }

    required init?(coder: NSCoder) { nil }

    /// `image` may be smaller than the real result. `size` is the real one, in pixels.
    func show(_ image: CGImage, size: CGSize, scale: CGFloat) {
        natural = CGSize(width: size.width / scale, height: size.height / scale)
        still { picture.contents = image }
        place()
    }

    func clear() {
        picture.contents = nil
        removeFromSuperview()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }

    private func place() {
        let room = CGRect(x: insets.left, y: insets.bottom, width: bounds.width - insets.left - insets.right,
                          height: bounds.height - insets.top - insets.bottom)
        guard natural.width > 0, room.width > 0, room.height > 0 else { return }
        let fit = min(1, room.width / natural.width, room.height / natural.height)
        let size = CGSize(width: natural.width * fit, height: natural.height * fit)
        still {
            picture.frame = CGRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2,
                                   width: size.width, height: size.height)
        }
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
