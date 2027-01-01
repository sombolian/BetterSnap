import AppKit
import CoreImage

/// Turning, resizing, recolouring and framing whole pictures, in pixels.
struct ImageChange: Equatable {
    /// Quarter turns, clockwise.
    var turns = 0
    var flipX = false
    var flipY = false
    /// Nil keeps the size.
    var size: CGSize?
    var brightness = 0.0
    var contrast = 1.0
    var saturation = 1.0
    /// Space around the picture, filled with `backdrop` or left clear.
    var padding: CGFloat = 0
    var radius: CGFloat = 0
    var shadow = false
    var backdrop: NSColor?

    static let largest: CGFloat = 100_000_000

    func apply(to image: CGImage) -> CGImage? {
        guard let recolored = recolor(image) else { return nil }
        let inner = size ?? CGSize(width: image.width, height: image.height)
        let turned = turns.isMultiple(of: 2) ? inner : CGSize(width: inner.height, height: inner.width)
        let outer = CGSize(width: (turned.width + padding * 2).rounded(), height: (turned.height + padding * 2).rounded())
        guard outer.width >= 1, outer.height >= 1, outer.width * outer.height <= Self.largest,
              let context = CanvasPainter.context(outer, like: image) else { return nil }
        if let backdrop {
            context.setFillColor(backdrop.cgColor)
            context.fill(CGRect(origin: .zero, size: outer))
        }
        context.translateBy(x: outer.width / 2, y: outer.height / 2)
        context.rotate(by: -CGFloat(turns) * .pi / 2)
        context.scaleBy(x: flipX ? -1 : 1, y: flipY ? -1 : 1)
        let frame = CGRect(x: -inner.width / 2, y: -inner.height / 2, width: inner.width, height: inner.height)
        // Quarter turns copy pixels. Only a new size has to blend them.
        context.interpolationQuality = size == nil ? .none : .high
        guard radius > 0 || shadow else {
            context.draw(recolored, in: frame)
            return context.makeImage()
        }
        if shadow, padding > 0 {
            context.setShadow(offset: CGSize(width: 0, height: -padding * 0.12), blur: padding * 0.5,
                              color: CGColor(gray: 0, alpha: 0.4))
        }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        let corner = min(radius, min(inner.width, inner.height) / 2)
        context.addPath(CGPath(roundedRect: frame, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.clip()
        context.draw(recolored, in: frame)
        context.endTransparencyLayer()
        return context.makeImage()
    }

    private func recolor(_ image: CGImage) -> CGImage? {
        guard brightness != 0 || contrast != 1 || saturation != 1 else { return image }
        let input = CIImage(cgImage: image)
        let output = input.applyingFilter("CIColorControls", parameters: [
            kCIInputBrightnessKey: brightness, kCIInputContrastKey: contrast, kCIInputSaturationKey: saturation])
        return CIContext(options: [.cacheIntermediates: false])
            .createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: image.colorSpace)
    }
}
