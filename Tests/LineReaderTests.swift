import AppKit
import CoreText

// Reads invented lines, drawn here, the way the app does.
// The model is found through LINE_READER_MODEL or beside the sources.

@main
enum LineReaderTests {
    static let model = ProcessInfo.processInfo.environment["LINE_READER_MODEL"].map { URL(fileURLWithPath: $0) }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Assets/Resources/LineReader.model")
    static let reader = LineReader(model: model)!

    static func main() {
        refusesDamagedFiles()
        reader.warmUp()
        readsManyLanguages()
        readsMixedLines()
        readsSigns()
        readsAnyColours()
        findsThePlaces()
        readsLongLines()
        survivesEmptyPictures()
        neighboursDoNotMatter()
        print("Line reader tests passed")
    }

    struct Drawn {
        let image: CGImage
        /// The text from left to right, with the ink of each character that has some.
        let shown: String
        let places: [(character: Character, left: CGFloat, right: CGFloat)]
    }

    static func draw(_ text: String, _ size: CGFloat = 22, font name: String? = nil, ink: CGColor = .black, paper: CGColor = .white) -> Drawn {
        let font = name.flatMap { NSFont(name: $0, size: size) } ?? NSFont.systemFont(ofSize: size)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(cgColor: ink)!]))
        let box = CTLineGetImageBounds(line, nil), room = box.height / 4
        let context = CGContext(data: nil, width: Int(box.width + room * 2) + 1, height: Int(box.height + room * 2) + 1, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(paper)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        let origin = CGPoint(x: room - box.minX, y: room - box.minY)
        context.textPosition = origin
        CTLineDraw(line, context)
        var shown = "", places = [(character: Character, left: CGFloat, right: CGFloat)]()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run), all = CFRange(location: 0, length: 0)
            var glyphs = [CGGlyph](repeating: 0, count: count), at = [CGPoint](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count), rects = [CGRect](repeating: .zero, count: count)
            CTRunGetGlyphs(run, all, &glyphs); CTRunGetPositions(run, all, &at); CTRunGetStringIndices(run, all, &indices)
            CTFontGetBoundingRectsForGlyphs((CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont, .horizontal, glyphs, &rects, count)
            for i in 0..<count {
                let character = Character((text as NSString).substring(with: (text as NSString).rangeOfComposedCharacterSequence(at: indices[i])))
                places.append((character, origin.x + at[i].x + rects[i].minX, origin.x + at[i].x + rects[i].maxX))
            }
            let range = CTRunGetStringRange(run), part = (text as NSString).substring(with: NSRange(location: range.location, length: range.length))
            shown += CTRunGetStatus(run).contains(.rightToLeft) ? String(part.reversed()) : part
        }
        return Drawn(image: context.makeImage()!, shown: shown, places: places)
    }

    static func expect(_ texts: [String], _ size: CGFloat = 22, font: String? = nil, ink: CGColor = .black, paper: CGColor = .white, _ what: String) {
        let drawn = texts.map { draw($0, size, font: font, ink: ink, paper: paper) }
        for (line, answer) in zip(drawn, reader.read(drawn.map(\.image))) {
            precondition(answer.string == line.shown, "\(what), \(size) px: \(answer.string) instead of \(line.shown)")
        }
    }

    static func refusesDamagedFiles() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("LineReaderTests-\(getpid()).model")
        defer { try? FileManager.default.removeItem(at: file) }
        precondition(LineReader(model: file) == nil, "There is no file")
        let whole = try! Data(contentsOf: model, options: .alwaysMapped)
        for part in [whole.prefix(6), whole.prefix(5000), whole.prefix(whole.count / 2)] {
            try! Data(part).write(to: file)
            precondition(LineReader(model: file) == nil, "Took a file of \(part.count) bytes")
        }
    }

    static func readsManyLanguages() {
        for size in [13, 26] as [CGFloat] {
            expect(["הספינה יוצאת מחר בבוקר", "המפתח נמצא מתחת לעציץ", "Το πλοίο φεύγει αύριο το πρωί", "জাহাজ কাল সকালে ছাড়বে",
                    "கப்பல் நாளை காலை புறப்படும்", "பெட்டி வெளியே சென்றது", "کشتی فردا صبح حرکت می کند", "Корабль уходит завтра утром", "The ship leaves tomorrow morning",
                    "Das Schiff fährt morgen früh los", "Statek odpływa jutro rano", "เรือออกพรุ่งนี้เช้า"], size, "Languages")
        }
    }

    /// Read as a whole, about half of these lose words.
    static func readsMixedLines() {
        for (size, font) in [(13, nil), (22, nil), (32, nil), (18, "CourierNewPSMT"), (14, "TimesNewRomanPSMT"), (11, "Arial-BoldMT")] as [(CGFloat, String?)] {
            expect(["פתחו את Harbour ואז את Lantern", "היכנסו אל maps.pelican.example ובחרו Login", "افتح Settings ثم اختر Network", "לחץ על Settings ואז על Privacy", "כתבו אל crew@pier.example", "תבדוק את www.harbour.example"], size, font: font, "Mixed \(font ?? "")")
        }
    }

    static func readsSigns() {
        for size in [14, 24] as [CGFloat] {
            expect(["@@ -1,3 +1,4 @@", "Call (555) 014-7788", "50% [done] {ok}"], size, "Signs")
            expect(["Total 1 249,90 € TTC", "Итого 1 249,90 ₽"], size, "Money")
        }
    }

    static func readsAnyColours() {
        let texts = ["Show the harbour map", "המפה של הנמל הישן"]
        for (ink, paper) in [(0.95, 0.12), (0.55, 1), (0.5, 0.2), (0, 0.6)] as [(CGFloat, CGFloat)] {
            expect(texts, ink: CGColor(gray: ink, alpha: 1), paper: CGColor(gray: paper, alpha: 1), "Grey \(ink) on \(paper)")
        }
        expect(texts, ink: .white, paper: CGColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1), "White on blue")
        expect(texts, ink: CGColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1), "Red on white")
    }

    /// Selecting text needs to know where each character is.
    static func findsThePlaces() {
        for text in ["The ship leaves at 18:15", "הספינה יוצאת מחר בבוקר", "Корабль уходит завтра"] {
            for size in [13, 26, 52] as [CGFloat] {
                let line = draw(text, size, font: "ArialMT"), marks = reader.read([line.image])[0].marks
                precondition(marks.count == line.places.count, "\(marks.count) places for \(line.places.count) characters")
                for (mark, place) in zip(marks, line.places) where mark.character != " " {
                    let off = max(abs(mark.left - place.left), abs(mark.right - place.right))
                    precondition(off < size * 0.2 + 1, "\(mark.character) in \(text), \(size) px: \(mark.left) to \(mark.right), drawn from \(place.left) to \(place.right)")
                }
                precondition(zip(marks, marks.dropFirst()).allSatisfy { $0.left <= $0.right && $0.right <= $1.left + 0.01 }, "Out of order")
            }
        }
    }

    static func readsLongLines() {
        let text = (1...24).map { "Boat \($0 * 7) waits" }.joined(separator: ", ")
        expect([text], 13, "A long line")
        // One word without a gap, wider than the network can take.
        let line = draw(String(repeating: "harbour", count: 30), 22), answer = reader.read([line.image])[0]
        precondition(answer.marks.count > 200 && answer.marks.count <= 210, "A long word came back with \(answer.marks.count) of 210 letters: \(answer.string)")
    }

    static func survivesEmptyPictures() {
        precondition(reader.read([]).isEmpty)
        func blank(_ w: Int, _ h: Int) -> CGImage {
            let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            return context.makeImage()!
        }
        let line = draw("Harbour")
        let answers = reader.read([blank(300, 30), blank(1, 1), line.image, blank(4000, 3), blank(3, 4000)])
        precondition(answers.map(\.string) == ["", "", "Harbour", "", ""], "\(answers.map(\.string))")
        precondition(answers[0].confidence == 0 && answers[2].confidence > 0.8)
    }

    /// Lines share a row on the GPU and must not see each other.
    static func neighboursDoNotMatter() {
        let texts = ["Lantern", "הספינה יוצאת מחר", "Η βάρκα", "Old Salt 48", "Мост"], images = texts.map { draw($0).image }
        let together = reader.read(images + images.reversed() + images)
        for (index, image) in images.enumerated() {
            let alone = reader.read([image])[0], other = together[index]
            precondition(alone.string == other.string, "\(texts[index]) reads differently beside others")
            precondition(zip(alone.marks, other.marks).allSatisfy { abs($0.confidence - $1.confidence) < 0.02 && $0.left == $1.left })
        }
    }
}
