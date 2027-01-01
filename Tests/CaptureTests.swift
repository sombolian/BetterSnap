import AppKit

/// Selecting and cropping on an invented desktop: a Retina display with an
/// ordinary one to its left. Nothing here looks at the real screen.
@main
struct CaptureTests {
    static let plainDisplay = CaptureDisplay(id: 2, frame: CGRect(x: -20, y: -4, width: 20, height: 12), scale: 1)
    static let retinaDisplay = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 40, height: 30), scale: 2)

    static func surface(_ display: CaptureDisplay, _ color: (Int, Int) -> UInt32) -> CaptureSurface {
        let width = Int(display.frame.width * display.scale), height = Int(display.frame.height * display.scale)
        var bytes: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                let c = color(x, y)
                bytes += [UInt8(c & 255), UInt8(c >> 8 & 255), UInt8(c >> 16 & 255), 255]
            }
        }
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
                            intent: .defaultIntent)!
        return CaptureSurface(frame: display.frame, image: image)
    }

    /// Red, green, blue and alpha of one pixel in sRGB, counted from the top left.
    static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .none
        context.draw(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<4).map { Int(bytes[$0]) }
    }

    static func close(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 2 } }

    static func main() {
        cropping()
        selecting()
        reading()
        shortcuts()
        print("Capture tests passed")
    }

    static func cropping() {
        // Every pixel's colour says where it is.
        let retina = surface(retinaDisplay) { UInt32($0 * 3) << 16 | UInt32($1 * 4) << 8 | 7 }
        let plain = surface(plainDisplay) { _, _ in 0xD0_20_40 }
        let area = CGRect(x: 10.5, y: 5, width: 8, height: 6.5)
        let (image, scale) = CaptureSurface.crop(area, from: [plain, retina])!
        precondition(scale == 2 && image.width == 16 && image.height == 13, "native pixels")
        precondition(close(pixel(image, 0, 0), [63, 40, 7, 255]), "\(pixel(image, 0, 0)) the first pixel is the one under the corner")
        precondition(close(pixel(image, 15, 12), [108, 88, 7, 255]), "and the last one under the other corner")
        precondition(image.alphaInfo == .noneSkipFirst, "a screen has no transparency")
        precondition(CaptureSurface.pixelSize(area, in: [plain, retina]) == CGSize(width: 16, height: 13))

        // Across both displays, at the sharper scale. The gap between them stays clear.
        let wide = CaptureSurface.crop(CGRect(x: -10, y: -4, width: 20, height: 10), from: [plain, retina])!
        precondition(wide.scale == 2 && wide.image.width == 40 && wide.image.height == 20)
        precondition(close(pixel(wide.image, 2, 2), [0xD0, 0x20, 0x40, 255]))
        precondition(pixel(wide.image, 30, 2)[3] == 0, "above the main display there is nothing")
        precondition(close(pixel(wide.image, 20, 8), [0, 0, 7, 255]))

        // Freeform keeps the shape's own size and clears what is outside.
        let triangle = [CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 10), CGPoint(x: 10, y: 20)]
        let shape = CaptureSurface.crop(CGRect(x: 10, y: 10, width: 10, height: 10), from: [retina], lasso: triangle)!
        precondition(shape.image.width == 20 && pixel(shape.image, 2, 2)[3] == 255 && pixel(shape.image, 18, 18)[3] == 0)
        precondition(CaptureSurface.crop(CGRect(x: 100, y: 100, width: 5, height: 5), from: [retina]) == nil)
    }

    static func selecting() {
        var selection = CaptureSelection(mode: .area, displays: [retinaDisplay, plainDisplay], pointer: .zero)
        selection.press(at: CGPoint(x: 10, y: 10))
        selection.move(to: CGPoint(x: 12, y: 11))
        precondition(selection.area == nil, "a small wobble is still a click")
        selection.move(to: CGPoint(x: 22.3, y: 17.9))
        precondition(selection.area == CGRect(x: 10, y: 10, width: 12.5, height: 8), "edges sit on whole pixels")
        selection.move(to: CGPoint(x: 11, y: 11))
        precondition(selection.area == CGRect(x: 10, y: 10, width: 1, height: 1), "once dragging, small is fine")

        selection.move(to: CGPoint(x: 20, y: 16))
        selection.isMoving = true
        selection.move(to: CGPoint(x: 25, y: 18))
        precondition(selection.area == CGRect(x: 15, y: 12, width: 10, height: 6), "Space moves it whole")
        selection.isMoving = false
        selection.isConstrained = true
        precondition(selection.area == CGRect(x: 15, y: 12, width: 10, height: 10), "Shift makes a square")
        selection.move(to: CGPoint(x: 39, y: 13))
        precondition(selection.area!.maxY <= retinaDisplay.frame.maxY && selection.area!.width == selection.area!.height)

        // An area may cross displays. A movie may not.
        selection.isConstrained = false
        selection.press(at: CGPoint(x: 5, y: 2))
        selection.move(to: CGPoint(x: -10, y: 6))
        precondition(selection.area == CGRect(x: -10, y: 2, width: 15, height: 4))
        selection.mode = .record
        precondition(selection.area == nil, "a new mode starts over")
        selection.press(at: CGPoint(x: 5, y: 2))
        selection.move(to: CGPoint(x: -10, y: 60))
        precondition(selection.area == CGRect(x: 0, y: 2, width: 5, height: 28))

        selection.mode = .freeform
        selection.press(at: CGPoint(x: 5, y: 5))
        for point in [CGPoint(x: 15, y: 8), CGPoint(x: 9, y: 20)] { selection.move(to: point) }
        precondition(selection.path.count == 3 && selection.area == CGRect(x: 5, y: 5, width: 10, height: 15))
        selection.mode = .measure
        selection.press(at: CGPoint(x: 5, y: 5))
        selection.isConstrained = true
        selection.move(to: CGPoint(x: 25, y: 8))
        precondition(selection.area == CGRect(x: 5, y: 5, width: 20, height: 0), "Shift measures a straight line")
    }

    static func reading() {
        // A light panel from 20 to 60 across and 10 to 40 down, in pixels.
        let screen = surface(retinaDisplay) { x, y in (20..<60).contains(x) && (10..<40).contains(y) ? 0xF0F0F0 : 0x1E90FF }
        precondition(screen.color(at: CGPoint(x: 1, y: 1))?.hex == "#1E90FF")
        precondition(screen.color(at: CGPoint(x: 10, y: 5))?.hex == "#F0F0F0")
        precondition(screen.color(at: CGPoint(x: 500, y: 500)) != nil, "the edge of the screen still has a colour")
        precondition(screen.gap(at: CGPoint(x: 15, y: 10)) == CGRect(x: 10, y: 5, width: 20, height: 15))
        precondition(screen.isLight(around: CGPoint(x: 20, y: 12), radius: 3))
        precondition(!surface(retinaDisplay) { _, _ in 0x202020 }.isLight(around: CGPoint(x: 20, y: 12), radius: 3))
    }

    static func shortcuts() {
        precondition(SnapShortcut.snip.label.hasPrefix("⌥⇧") && SnapShortcut.snip.label.count == 3)
        precondition(SnapShortcut(105, []).label == "F13")
        precondition(!SnapShortcut(1, [.command]).matches(SnapShortcut(1, [.command, .shift])))
    }
}
