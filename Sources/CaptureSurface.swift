import AppKit

/// One display as it looked at the moment of the snip. Coordinates are Quartz
/// points: the origin is the top left corner of the main display.
struct CaptureSurface {
    let frame: CGRect
    let image: CGImage

    var scale: CGFloat { CGFloat(image.width) / frame.width }
    private var pixels: CGRect { CGRect(x: 0, y: 0, width: image.width, height: image.height) }

    /// The pixel under a point.
    func pixel(at point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, floor((point.x - frame.minX) * scale)), pixels.width - 1),
                y: min(max(0, floor((point.y - frame.minY) * scale)), pixels.height - 1))
    }

    private func pixelRect(_ area: CGRect) -> CGRect {
        let part = area.intersection(frame)
        guard !part.isEmpty else { return .zero }
        return part.offsetBy(dx: -frame.minX, dy: -frame.minY)
            .applying(CGAffineTransform(scaleX: scale, y: scale)).integral.intersection(pixels)
    }

    // MARK: Cropping

    /// Copies the pixels, so that a small snip never keeps a whole desktop in
    /// memory. An area across displays is drawn at the sharper one's scale.
    static func crop(_ area: CGRect, from surfaces: [Self], lasso: [CGPoint] = []) -> (image: CGImage, scale: CGFloat)? {
        let parts = surfaces.filter { !$0.pixelRect(area).isEmpty }
        guard let first = parts.first, !area.isEmpty, lasso.isEmpty || lasso.count >= 3 else { return nil }
        let scale = parts.map(\.scale).max() ?? 1
        let single = parts.count == 1
        let target = single ? first.pixelRect(area)
            : CGRect(x: 0, y: 0, width: ceil(area.width * scale), height: ceil(area.height * scale))
        // Alpha only where there is something to see through: a lasso, or a gap between displays.
        let alpha: CGImageAlphaInfo = single && lasso.isEmpty ? .noneSkipFirst : .premultipliedFirst
        let space = single ? first.image.colorSpace : CGColorSpace(name: CGColorSpace.displayP3)
        guard let context = context(target.size, space: space, alpha: alpha) else { return nil }
        context.interpolationQuality = .none

        // From Quartz points to this bitmap, which counts up from the bottom.
        let origin = single ? CGPoint(x: first.frame.minX + target.minX / scale, y: first.frame.minY + target.minY / scale)
            : area.origin
        if !lasso.isEmpty {
            context.addLines(between: lasso.map {
                CGPoint(x: ($0.x - origin.x) * scale, y: target.height - ($0.y - origin.y) * scale)
            })
            context.closePath()
            context.clip()
        }
        for part in parts {
            let source = part.pixelRect(area)
            guard let piece = part.image.cropping(to: source) else { return nil }
            if single {
                context.draw(piece, in: CGRect(origin: .zero, size: target.size))
            } else {
                let shown = part.frame.intersection(area)
                context.draw(piece, in: CGRect(x: (shown.minX - area.minX) * scale, y: (area.maxY - shown.maxY) * scale,
                                               width: shown.width * scale, height: shown.height * scale).integral)
            }
        }
        return context.makeImage().map { ($0, scale) }
    }

    /// Size in pixels of what `crop` would return.
    static func pixelSize(_ area: CGRect, in surfaces: [Self]) -> CGSize {
        let parts = surfaces.filter { !$0.pixelRect(area).isEmpty }
        if parts.count == 1 { return parts[0].pixelRect(area).size }
        let scale = parts.map(\.scale).max() ?? 1
        return CGSize(width: ceil(area.width * scale), height: ceil(area.height * scale))
    }

    private static func context(_ size: CGSize, space: CGColorSpace?, alpha: CGImageAlphaInfo) -> CGContext? {
        guard size.width >= 1, size.height >= 1, size.width * size.height <= 200_000_000 else { return nil }
        let usable = space.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                         bytesPerRow: 0, space: usable,
                         bitmapInfo: alpha.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    /// The soft shadow macOS puts behind a window.
    static func withShadow(_ window: CGImage, scale: CGFloat) -> CGImage {
        let inset = ceil(40 * scale)
        let size = CGSize(width: CGFloat(window.width) + inset * 2, height: CGFloat(window.height) + inset * 2)
        guard let context = context(size, space: window.colorSpace, alpha: .premultipliedFirst) else { return window }
        context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 28 * scale, color: CGColor(gray: 0, alpha: 0.4))
        context.draw(window, in: CGRect(x: inset, y: inset, width: CGFloat(window.width), height: CGFloat(window.height)))
        return context.makeImage() ?? window
    }

    // MARK: Reading pixels

    /// sRGB bytes of a thin strip, whatever the display's own profile is.
    private func sample(_ rect: CGRect) -> [UInt8]? {
        let width = Int(rect.width), height = Int(rect.height)
        guard let strip = image.cropping(to: rect), let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let done = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: sRGB,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(strip, in: CGRect(origin: .zero, size: rect.size))
            return true
        }
        return done ? bytes : nil
    }

    func color(at point: CGPoint) -> PickedColor? {
        sample(CGRect(origin: pixel(at: point), size: CGSize(width: 1, height: 1)))
            .map { PickedColor(red: $0[0], green: $0[1], blue: $0[2]) }
    }

    /// Whether the picture is bright near a point, on average.
    func isLight(around point: CGPoint, radius: CGFloat) -> Bool {
        let area = pixelRect(CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
        guard let part = image.cropping(to: area),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        context.interpolationQuality = .low
        context.draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (context.data?.load(as: UInt8.self) ?? 0) > 128
    }

    /// The gap under the pointer: runs outward in four directions to the first
    /// clear change of colour.
    func gap(at point: CGPoint) -> CGRect? {
        let p = pixel(at: point)
        guard let row = sample(CGRect(x: 0, y: p.y, width: pixels.width, height: 1)),
              let column = sample(CGRect(x: p.x, y: 0, width: 1, height: pixels.height)) else { return nil }
        func run(_ line: [UInt8], from start: Int) -> Range<Int> {
            func alike(_ index: Int) -> Bool {
                (0..<3).allSatisfy { abs(Int(line[index * 4 + $0]) - Int(line[start * 4 + $0])) <= 14 }
            }
            var low = start, high = start + 1
            while low > 0, alike(low - 1) { low -= 1 }
            while high < line.count / 4, alike(high) { high += 1 }
            return low..<high
        }
        let across = run(row, from: Int(p.x)), down = run(column, from: Int(p.y))
        return CGRect(x: frame.minX + CGFloat(across.lowerBound) / scale, y: frame.minY + CGFloat(down.lowerBound) / scale,
                      width: CGFloat(across.count) / scale, height: CGFloat(down.count) / scale)
    }
}

struct PickedColor: Equatable {
    let red, green, blue: UInt8
    var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
    var color: NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }
}
