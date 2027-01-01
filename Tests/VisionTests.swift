import AppKit

// Reads invented pictures with the reader the app uses.

@main
enum VisionTests {
    static func main() async {
        VisionHelper.answerIfAsked()
        await readsSmallText()
        await readsLittleTextInLargePictures()
        await fitsTheLetters()
        await readsLongCaptures()
        await readsLoneNumbers()
        await readsCodes()
        await cutsOutASubject()
        await blurredTextStaysHidden()
        print("Vision tests passed")
    }

    static func picture(_ w: Int, _ h: Int, dark: Bool = false, _ draw: (CGContext) -> Void) -> CGImage {
        let context = CanvasPainter.context(CGSize(width: w, height: h))!
        context.setFillColor(gray: dark ? 0.12 : 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw(context)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    static func write(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, dark: Bool = false) {
        (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
            .font: NSFont.systemFont(ofSize: size), .foregroundColor: dark ? NSColor.white : .black])
    }

    static func readsSmallText() async {
        let lines = ["Show previews when the screen is locked", "Last checked: today at 09:41", "Require password after 5 minutes"]
        for (size, dark) in [(11.0, false), (22, false), (22, true)] {
            let page = await TextReader.page(from: picture(900, 260, dark: dark) { _ in
                for (i, line) in lines.enumerated() { write(line, 30, 20 + CGFloat(i) * 70, size, dark: dark) }
            })
            precondition(page.string() == lines.joined(separator: "\n"), "\(size) px, dark \(dark): \(page.string())")
            // The boxes lie where the words are.
            precondition(abs(page.lines[1].box.midY - (90 + size * 0.6)) < 8 && abs(page.lines[1].box.minX - 30) < 8)
        }
    }

    /// Readers lose all of this by themselves.
    static func readsLittleTextInLargePictures() async {
        let lines = (0..<8).map { "Row \($0): shipment \(4120 + $0 * 37) cleared the harbour" }
        let page = await TextReader.page(from: picture(2560, 1440) { _ in
            for (i, line) in lines.enumerated() { write(line, 1900, 1100 + CGFloat(i) * 22, 11) }
        })
        precondition(page.lines.map(\.string) == lines, page.string())
        precondition(abs(page.lines[0].box.minX - 1900) < 6 && abs(page.lines[0].box.midY - 1107) < 6, "The boxes moved: \(page.lines[0].box)")
    }

    /// Lines of one size get boxes of one height, with or without descenders.
    static func fitsTheLetters() async {
        let words = ["Crew", "Moorings", "14", "Jetty map", "403.00", "Old Salt"]
        for dark in [false, true] {
            let page = await TextReader.page(from: picture(500, 560, dark: dark) { _ in
                for (i, word) in words.enumerated() { write(word, 40, 30 + CGFloat(i) * 80, 26, dark: dark) }
            })
            precondition(page.lines.map(\.string) == words, page.string())
            let heights = page.lines.map(\.box.height), offsets = page.lines.enumerated().map { $1.box.minY - 30 - CGFloat($0) * 80 }
            precondition(heights.max()! - heights.min()! <= 3, "Uneven heights: \(heights)")
            precondition(offsets.max()! - offsets.min()! <= 2, "Off the baseline: \(offsets)")
            precondition(page.lines.allSatisfy { abs($0.box.minX - 42) < 4 && $0.onDark == dark })
        }
    }

    /// A tall, mostly empty picture came back with nothing at all.
    static func readsLongCaptures() async {
        let lines = (0..<150).map { "Row \($0): shipment \(4120 + $0 * 37) cleared" }
        let page = await TextReader.page(from: picture(1200, 9000) { _ in
            for (i, line) in lines.enumerated() { write(line, 40, 10 + CGFloat(i) * 59, 22) }
        })
        let missing = lines.filter { line in !page.lines.contains { $0.string == line } }
        precondition(missing.count <= 2, "Lost \(missing.count) of 150: \(missing.prefix(3))")
        precondition(page.lines.map(\.box.midY) == page.lines.map(\.box.midY).sorted(), "The strips are out of order")
    }

    static func readsLoneNumbers() async {
        let rows = [("Marlin", "7"), ("Kittiwake", "31"), ("Anemone", "4"), ("Old Salt", "8"), ("Petrel", "2")]
        for dark in [false, true] {
            let page = await TextReader.page(from: picture(700, 420, dark: dark) { _ in
                for (i, row) in rows.enumerated() {
                    write(row.0, 40, 30 + CGFloat(i) * 70, 26, dark: dark)
                    write(row.1, 420, 30 + CGFloat(i) * 70, 26, dark: dark)
                }
            })
            precondition(page.string() == rows.map { "\($0.0)\t\($0.1)" }.joined(separator: "\n"), "dark \(dark): \(page.string())")
        }
    }

    static func readsCodes() async {
        let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data("https://harbour.example/menu".utf8)])!
        let small = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        let code = CIContext().createCGImage(small, from: small.extent)!
        let image = picture(700, 360) { context in
            context.draw(code, in: CGRect(x: 40, y: 60, width: 200, height: 200))
            write("Scan for the menu", 320, 140, 28)
        }
        // Drawn upside down in a flipped context, which readers accept as well.
        precondition(GrayPixels(image)!.mayHoldCode())
        let page = await TextReader.page(from: image)
        precondition(page.lines.contains { $0.isCode && $0.string == "https://harbour.example/menu" }, page.string())
        precondition(page.string().hasPrefix("Scan for the menu"))
        let plain = picture(700, 360) { _ in for i in 0..<8 { write("No code in here, only words \(i)", 20, CGFloat(i) * 42, 24) } }
        precondition(!GrayPixels(plain)!.mayHoldCode())
        // Squares, checkboxes and grids are no codes, so no helper starts.
        let boxes = picture(900, 600) { _ in
            for i in 0..<60 { NSBezierPath(rect: NSRect(x: 20 + i % 10 * 85, y: 20 + i / 10 * 90, width: 40, height: 40)).stroke() }
            for i in 0..<5 { NSBezierPath(rect: NSRect(x: 60 + i * 170, y: 560, width: 24, height: 24)).fill() }
        }
        precondition(!GrayPixels(boxes)!.mayHoldCode())
    }

    static func cutsOutASubject() async {
        let photo = picture(900, 700) { _ in
            NSColor(white: 0.75, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 900, height: 700).fill()
            NSColor.brown.setFill()
            NSBezierPath(ovalIn: NSRect(x: 280, y: 180, width: 320, height: 360)).fill()
            NSColor.white.setFill()
            for x in [350, 470] { NSBezierPath(ovalIn: NSRect(x: x, y: 280, width: 60, height: 60)).fill() }
        }
        guard let cut = await VisionHelper.cutout(photo) else { preconditionFailure("No subject came back") }
        precondition(cut.width == 900 && cut.height == 700, "The size must stay")
        func alpha(_ x: Int, _ y: Int) -> UInt8 {
            let one = CanvasPainter.context(CGSize(width: 1, height: 1))!
            one.draw(cut.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return one.data!.load(fromByteOffset: 3, as: UInt8.self)
        }
        precondition(alpha(440, 450) > 200 && alpha(20, 20) < 20, "The background is still there")
    }

    static func blurredTextStaysHidden() async {
        let source = picture(900, 200) { _ in write("Account 5520 8841 7703", 40, 80, 36) }
        for cover in Cover.allCases {
            var hide = Mark(.hide, from: CGPoint(x: 30, y: 70), to: CGPoint(x: 620, y: 136), color: .black, size: 12, scale: 2)
            hide.cover = cover
            let page = await TextReader.page(from: CanvasPainter().flatten(CanvasState(source: source, marks: [hide]))!)
            precondition(!page.string().contains(where: \.isNumber), "\(cover) can still be read: \(page.string())")
        }
    }
}
