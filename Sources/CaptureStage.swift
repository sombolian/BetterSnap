import AppKit
import SwiftUI

/// What to show on one display while selecting.
enum StageHighlight {
    /// Everything dimmed.
    case nothing
    /// Nothing dimmed: picking a colour or measuring.
    case undimmed
    case area(CGRect)
    case lasso([CGPoint])
    /// A window lifted out of the dimmed screen, exactly as it will be captured.
    case window(CGRect, CGImage)
}

/// The frozen screen of one display. Only layers move while dragging, so the
/// GPU does all the work and nothing is redrawn.
final class CaptureStage: NSView {
    private static let dim = CGColor(gray: 0, alpha: 0.42)

    private let picture = CALayer()
    /// Four plain rectangles around the selection are cheaper than a mask.
    private let shades = (0..<4).map { _ in CALayer() }
    private let lassoShade = CAShapeLayer()
    private let lassoLine = CAShapeLayer()
    private let outline = CALayer()
    private let lifted = CALayer()
    private let ruler = CAShapeLayer()
    private let origin: CGPoint

    init(display: CaptureDisplay) {
        origin = display.frame.origin
        super.init(frame: CGRect(origin: .zero, size: display.frame.size))
        wantsLayer = true
        // AppKit resets the flip on a view's own layer, so a layer inside carries it.
        let root = CALayer()
        root.isGeometryFlipped = true
        root.frame = bounds
        layer?.addSublayer(root)
        for layer in [picture] + shades + [lifted, lassoShade, lassoLine, outline, ruler] {
            layer.contentsScale = display.scale
            root.addSublayer(layer)
        }
        picture.frame = bounds
        picture.contentsGravity = .resize
        shades.forEach { $0.backgroundColor = Self.dim }
        lassoShade.fillColor = Self.dim
        lassoShade.fillRule = .evenOdd
        lassoShade.frame = bounds
        lassoLine.fillColor = nil
        lassoLine.strokeColor = CGColor(gray: 1, alpha: 1)
        lassoLine.lineWidth = 1
        lassoLine.frame = bounds
        outline.borderColor = CGColor(gray: 1, alpha: 1)
        outline.borderWidth = 1
        lifted.contentsGravity = .resize
        // A thin light edge that follows the window's own corners.
        lifted.shadowColor = CGColor(gray: 1, alpha: 1)
        lifted.shadowOpacity = 1
        lifted.shadowRadius = 0.8
        lifted.shadowOffset = .zero
        ruler.frame = bounds
        ruler.fillColor = nil
        ruler.strokeColor = CGColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
        ruler.lineWidth = 1
        show(.nothing)
    }

    required init?(coder: NSCoder) { nil }

    func setPicture(_ image: CGImage?) {
        withoutAnimation { picture.contents = image }
    }

    func show(_ highlight: StageHighlight) {
        withoutAnimation {
            var hole: CGRect?, isDimmed = true, isLasso = false, window: CGImage?
            switch highlight {
            case .nothing: break
            case .undimmed: isDimmed = false
            case .area(let area): hole = local(area)
            case .lasso(let points):
                isLasso = true
                let line = CGMutablePath()
                line.addLines(between: points.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) })
                line.closeSubpath()
                let shade = CGMutablePath(rect: bounds, transform: nil)
                shade.addPath(line)
                lassoShade.path = shade
                lassoLine.path = line
            case .window(let frame, let image):
                window = image
                lifted.frame = local(frame)
            }
            lassoShade.isHidden = !isLasso
            lassoLine.isHidden = !isLasso
            lifted.isHidden = window == nil
            lifted.contents = window
            shades.forEach { $0.isHidden = !isDimmed || isLasso }
            outline.isHidden = hole == nil
            if let hole { outline.frame = hole.insetBy(dx: -1, dy: -1) }
            let inside = (hole ?? CGRect(x: 0, y: bounds.height, width: 0, height: 0)).intersection(bounds)
            let box = inside.isNull ? CGRect(x: 0, y: bounds.height, width: 0, height: 0) : inside
            shades[0].frame = CGRect(x: 0, y: 0, width: bounds.width, height: box.minY)
            shades[1].frame = CGRect(x: 0, y: box.maxY, width: bounds.width, height: bounds.height - box.maxY)
            shades[2].frame = CGRect(x: 0, y: box.minY, width: box.minX, height: box.height)
            shades[3].frame = CGRect(x: box.maxX, y: box.minY, width: bounds.width - box.maxX, height: box.height)
        }
    }

    /// Lines across a gap with end marks, or across a dragged area.
    func measure(_ area: CGRect?, at pointer: CGPoint) {
        ruler.isHidden = area == nil
        guard let area = area.map(local) else { return }
        let x = min(max(pointer.x - origin.x, area.minX), area.maxX), y = min(max(pointer.y - origin.y, area.minY), area.maxY)
        let lines = CGMutablePath()
        if area.width > 0 {
            lines.move(to: CGPoint(x: area.minX, y: y)); lines.addLine(to: CGPoint(x: area.maxX, y: y))
            for end in [area.minX, area.maxX] {
                lines.move(to: CGPoint(x: end, y: y - 5)); lines.addLine(to: CGPoint(x: end, y: y + 5))
            }
        }
        if area.height > 0 {
            lines.move(to: CGPoint(x: x, y: area.minY)); lines.addLine(to: CGPoint(x: x, y: area.maxY))
            for end in [area.minY, area.maxY] {
                lines.move(to: CGPoint(x: x - 5, y: end)); lines.addLine(to: CGPoint(x: x + 5, y: end))
            }
        }
        ruler.path = lines
    }

    private func local(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -origin.x, dy: -origin.y) }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

/// Magnifies the pixels around the pointer. Only for picking and measuring.
final class CaptureLoupe: CALayer {
    static let diameter: CGFloat = 121
    /// Odd, so one pixel sits exactly in the middle.
    private static let span: CGFloat = 11

    private let pixels = CALayer()
    private let grid = CAShapeLayer()
    private let center = CAShapeLayer()

    override init() {
        super.init()
        let size = Self.diameter, cell = size / Self.span
        bounds = CGRect(x: 0, y: 0, width: size, height: size)
        shadowOpacity = 0.35
        shadowRadius = 8
        shadowOffset = CGSize(width: 0, height: 3)
        shadowPath = CGPath(ellipseIn: bounds, transform: nil)

        pixels.frame = bounds
        pixels.cornerRadius = size / 2
        pixels.masksToBounds = true
        pixels.magnificationFilter = .nearest
        pixels.backgroundColor = CGColor(gray: 0, alpha: 1)
        addSublayer(pixels)

        let lines = CGMutablePath()
        for step in 1..<Int(Self.span) {
            let at = CGFloat(step) * cell
            lines.move(to: CGPoint(x: at, y: 0)); lines.addLine(to: CGPoint(x: at, y: size))
            lines.move(to: CGPoint(x: 0, y: at)); lines.addLine(to: CGPoint(x: size, y: at))
        }
        grid.path = lines
        grid.strokeColor = CGColor(gray: 0.5, alpha: 0.28)
        grid.lineWidth = 0.5
        pixels.addSublayer(grid)

        center.path = CGPath(rect: bounds.insetBy(dx: (size - cell) / 2, dy: (size - cell) / 2), transform: nil)
        center.fillColor = nil
        center.strokeColor = CGColor(gray: 1, alpha: 1)
        center.lineWidth = 1.5
        center.shadowOpacity = 0.8
        center.shadowRadius = 1
        center.shadowOffset = .zero
        pixels.addSublayer(center)

        let rim = CALayer()
        rim.frame = bounds
        rim.cornerRadius = size / 2
        rim.borderWidth = 3
        rim.borderColor = CGColor(gray: 1, alpha: 1)
        addSublayer(rim)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { nil }

    func show(_ surface: CaptureSurface, at point: CGPoint) {
        let width = CGFloat(surface.image.width), height = CGFloat(surface.image.height)
        let pixel = surface.pixel(at: point), half = (Self.span - 1) / 2
        if (pixels.contents as! CGImage?) !== surface.image { pixels.contents = surface.image }
        // Unit coordinates count from the bottom here.
        pixels.contentsRect = CGRect(x: (pixel.x - half) / width, y: (height - pixel.y - 1 - half) / height,
                                     width: Self.span / width, height: Self.span / height)
    }

    func clear() { pixels.contents = nil }
}

/// The small glass label next to the pointer: a size, a distance or a colour.
final class CaptureTag: NSHostingView<CaptureTag.Label> {
    final class Model: ObservableObject {
        @Published var text = ""
        @Published var swatch: NSColor?
    }

    struct Label: View {
        @ObservedObject var model: Model
        var body: some View {
            HStack(spacing: 7) {
                if let swatch = model.swatch {
                    Circle().fill(Color(nsColor: swatch)).frame(width: 12, height: 12)
                        .overlay { Circle().strokeBorder(.white.opacity(0.5)) }
                }
                Text(model.text).font(.system(size: 12, weight: .medium)).monospacedDigit().fixedSize()
            }
            .padding(.horizontal, 10).frame(height: 26)
            .glassBar()
            .padding(12) // room for the glass's own shadow
        }
    }

    private let model: Model

    init() {
        let model = Model()
        self.model = model
        super.init(rootView: Label(model: model))
        isHidden = true
    }
    required init(rootView: Label) { fatalError("Use init()") }
    required init?(coder: NSCoder) { nil }
    /// Never in the way of the pointer.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static let margin: CGFloat = 12

    var isOnLight = false {
        didSet { if isOnLight != oldValue { appearance = NSAppearance(named: isOnLight ? .aqua : .darkAqua) } }
    }

    /// Down and right of the pointer. `point` counts from the top left.
    func show(_ text: String, near point: CGPoint, in bounds: CGRect) {
        let size = fit(text, nil), gap: CGFloat = 14
        place(x: point.x + gap + size.width < bounds.width - 4 ? point.x + gap : point.x - gap - size.width,
              y: point.y + gap + size.height < bounds.height - 4 ? point.y + gap : point.y - gap - size.height, in: bounds)
    }

    /// Centred under the loupe.
    func show(_ text: String, swatch: NSColor?, below center: CGPoint, distance: CGFloat, in bounds: CGRect) {
        let size = fit(text, swatch)
        place(x: min(max(4, center.x - size.width / 2), bounds.width - size.width - 4),
              y: center.y + distance + size.height < bounds.height - 4
                  ? center.y + distance : center.y - distance - size.height, in: bounds)
    }

    private func fit(_ text: String, _ swatch: NSColor?) -> CGSize {
        if model.text != text { model.text = text }
        if model.swatch != swatch { model.swatch = swatch }
        let size = fittingSize
        setFrameSize(size)
        return CGSize(width: size.width - Self.margin * 2, height: size.height - Self.margin * 2)
    }

    private func place(x: CGFloat, y: CGFloat, in bounds: CGRect) {
        setFrameOrigin(CGPoint(x: (x - Self.margin).rounded(), y: (bounds.height - y - frame.height + Self.margin).rounded()))
        isHidden = false
    }
}
