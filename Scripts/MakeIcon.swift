// BetterSnap · Run from the repository root with swift Scripts/MakeIcon.swift Assets/AppIcon.png
import AppKit

let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                             bytesPerRow: 0, bitsPerPixel: 0)!
let graphics = NSGraphicsContext(bitmapImageRep: canvas)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics
let context = graphics.cgContext

func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func glow(_ center: CGPoint, _ radius: CGFloat, _ color: NSColor) {
    NSGradient(colors: [color, color.withAlphaComponent(0)])!
        .draw(fromCenter: center, radius: 0, toCenter: center, radius: radius, options: [])
}

func edge(_ path: NSBezierPath, width: CGFloat, color: NSColor) {
    path.lineWidth = width
    path.lineJoinStyle = .round
    path.lineCapStyle = .round
    color.setStroke()
    path.stroke()
}

func lifted(_ draw: () -> Void) {
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: rgb(0x10093A, 0.32).cgColor)
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    draw()
    context.endTransparencyLayer()
    context.restoreGState()
}

// Match the Lid family grid and rounded corners.
func tile(_ colors: [Int], light: Int) {
    let square = CGRect(x: 100, y: 100, width: 824, height: 824)
    let outline = NSBezierPath(roundedRect: square, xRadius: 185, yRadius: 185)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -11), blur: 20, color: rgb(0x08112D, 0.26).cgColor)
    rgb(colors[0]).setFill()
    outline.fill()
    context.restoreGState()
    outline.addClip()
    NSGradient(colors: colors.map { rgb($0) })!.draw(in: outline, angle: 270)
    glow(CGPoint(x: 160, y: 210), 580, rgb(light, 0.43))
    glow(CGPoint(x: 800, y: 785), 640, rgb(0xA3AFFF, 0.14))
    edge(outline, width: 7, color: rgb(0xFFFFFF, 0.12))
}

tile([0x1E0B4E, 0x4A1FA8, 0x8A3FF0, 0xE07BFF], light: 0xFFB3F5)
let sun = CGRect(x: 552, y: 519, width: 126, height: 126)
glow(CGPoint(x: sun.midX, y: sun.midY), 235, rgb(0xFFE990, 0.53))
NSGradient(colors: [rgb(0xFFF18C), rgb(0xFFC32E)])!.draw(in: NSBezierPath(ovalIn: sun), angle: 270)

// Open framing corners keep the subject visible.
lifted {
    for x in [-1.0, 1.0] {
        for y in [-1.0, 1.0] {
            context.saveGState()
            context.translateBy(x: 512, y: 512)
            context.scaleBy(x: x, y: y)
            let corner = NSBezierPath()
            corner.move(to: CGPoint(x: 127, y: 232))
            corner.line(to: CGPoint(x: 205, y: 232))
            corner.curve(to: CGPoint(x: 266, y: 171), controlPoint1: CGPoint(x: 246, y: 232),
                         controlPoint2: CGPoint(x: 266, y: 212))
            corner.line(to: CGPoint(x: 266, y: 93))
            edge(corner, width: 45, color: .white)
            context.restoreGState()
        }
    }

    let foothill = NSBezierPath()
    foothill.move(to: CGPoint(x: 474, y: 359))
    foothill.line(to: CGPoint(x: 570, y: 476))
    foothill.curve(to: CGPoint(x: 615, y: 476), controlPoint1: CGPoint(x: 583, y: 492),
                   controlPoint2: CGPoint(x: 602, y: 492))
    foothill.line(to: CGPoint(x: 686, y: 395))
    foothill.curve(to: CGPoint(x: 668, y: 359), controlPoint1: CGPoint(x: 699, y: 378),
                   controlPoint2: CGPoint(x: 690, y: 359))
    foothill.close()
    NSGradient(colors: [rgb(0xFDFFFF, 0.86), rgb(0xF5E9FF, 0.48)])!.draw(in: foothill, angle: 270)

    let peak = NSBezierPath()
    peak.move(to: CGPoint(x: 357, y: 359))
    peak.curve(to: CGPoint(x: 338, y: 395), controlPoint1: CGPoint(x: 335, y: 359),
               controlPoint2: CGPoint(x: 326, y: 375))
    peak.line(to: CGPoint(x: 428, y: 552))
    peak.curve(to: CGPoint(x: 484, y: 552), controlPoint1: CGPoint(x: 442, y: 576),
               controlPoint2: CGPoint(x: 469, y: 576))
    peak.line(to: CGPoint(x: 606, y: 359))
    peak.close()
    NSGradient(colors: [.white, rgb(0xFFF4EF)])!.draw(in: peak, angle: 270)
}

NSGraphicsContext.restoreGraphicsState()
let output = CommandLine.arguments.dropFirst().first ?? "Assets/AppIcon.png"
try canvas.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output), options: .atomic)
