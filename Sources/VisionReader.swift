import AppKit
import Vision
import VisionKit

/// Reads the text in pictures, off the main thread, once per picture.
///
/// It goes through Live Text, whose model lives in a system service that is
/// always ready. The Vision framework reads just as well, but compiles its
/// model inside the app: the first call after every update took 25 seconds.
/// Vision stays as the fallback where Live Text is missing.
///
/// Main thread only, apart from the work it sends away.
final class TextReader {
    static let shared = TextReader()
    private init() {}

    /// Pictures are held weakly: a page lives as long as someone keeps its picture.
    private struct Entry {
        weak var image: CGImage?
        var page: TextPage?
        var task: Task<Void, Never>?
        var waiting: [(TextPage) -> Void] = []
        /// What is known so far, while a second look goes on.
        var early: TextPage?
        var waitingEarly: [(TextPage) -> Void] = []
    }
    private var entries = [ObjectIdentifier: Entry]()

    /// The page, if this picture has been read already.
    func cached(_ image: CGImage) -> TextPage? { entry(image)?.page }

    private func entry(_ image: CGImage) -> Entry? {
        // The address may belong to a new picture by now.
        entries[ObjectIdentifier(image)].flatMap { $0.image === image ? $0 : nil }
    }

    /// Starts reading if needed. Answers at once when the page is ready. `early`
    /// gets a page that is good already, if another look takes longer.
    func read(_ image: CGImage, early: @escaping (TextPage) -> Void, done: @escaping (TextPage) -> Void) {
        let key = ObjectIdentifier(image)
        if let known = entry(image) {
            if let page = known.page { done(page); return }
            entries[key]?.waiting.append(done)
            if let page = known.early { early(page) } else { entries[key]?.waitingEarly.append(early) }
            return
        }
        entries = entries.filter { $0.value.image != nil }
        let task = Task.detached(priority: .userInitiated) {
            let page = await Self.page(from: image) { page in
                DispatchQueue.main.async { Self.shared.finishEarly(image, page) }
            }
            guard !Task.isCancelled else { return }
            DispatchQueue.main.async { Self.shared.finish(image, page) }
        }
        entries[key] = Entry(image: image, task: task, waiting: [done], waitingEarly: [early])
    }

    func read(_ image: CGImage, done: @escaping (TextPage) -> Void = { _ in }) { read(image, early: { _ in }, done: done) }

    private func finishEarly(_ image: CGImage, _ page: TextPage) {
        guard let known = entry(image), known.page == nil else { return }
        entries[ObjectIdentifier(image)]?.early = page
        entries[ObjectIdentifier(image)]?.waitingEarly = []
        known.waitingEarly.forEach { $0(page) }
    }

    private func finish(_ image: CGImage, _ page: TextPage) {
        guard let known = entry(image) else { return }
        entries[ObjectIdentifier(image)] = Entry(image: image, page: page)
        known.waiting.forEach { $0(page) }
    }

    /// The picture is gone from the screen. Stops reading it.
    func cancel(_ image: CGImage) {
        guard let known = entry(image), known.page == nil else { return }
        known.task?.cancel()
        entries[ObjectIdentifier(image)] = nil
    }

    /// Wakes the service with a tiny invented picture.
    func prewarm() {
        guard let context = CGContext(data: nil, width: 240, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 60))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("Ready to read" as NSString).draw(at: CGPoint(x: 12, y: 12), withAttributes: [
            .font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return }
        Task.detached(priority: .utility) { _ = await Self.page(from: image) }
    }

    // MARK: Reading

    static func page(from image: CGImage, early: (TextPage) -> Void = { _ in }) async -> TextPage {
        guard let pixels = GrayPixels(image) else { return TextPage() }
        defer { VisionHelper.expectNothing() }
        async let codes = codes(in: pixels)
        let boxes = pixels.textBoxes()
        var page = await text(in: image, lines: boxes.count)
        let found = await codes
        if !found.isEmpty {
            // The pattern of a code sometimes reads as letters.
            page = page.hiding(found.map(\.box))
            page.lines += found
        }
        guard !Task.isCancelled else { return page }
        // The pattern of a code is no text.
        let lines = pixels.lines(pixels.withLargeType(boxes)).filter { line in !found.contains { $0.box.intersects(line.box) } }
        var isImproved = false
        func improve() async {
            guard let better = await WideReader.improve(page, lines, pixels, ask: wide) else { return }
            page = better
            isImproved = better.isForeign
        }
        let isForeign = WideReader.isForeign(page, lines)
        if isForeign { await improve() }
        guard !Task.isCancelled else { return page }
        page = await MissedLines.add(to: page, from: image, boxes: boxes) { await text(in: $0) }
        if !isImproved {
            page.putInOrder()
            page.readAcross()
        }
        page = await MissedNumbers.add(to: page, from: image, pixels: pixels) { await readStrip($0) }
        func finished(_ page: TextPage) -> TextPage {
            var page = page
            page.fit(to: pixels)
            for index in page.lines.indices { page.lines[index].onDark = pixels.isDark(page.lines[index].box.insetBy(dx: -2, dy: -2)) }
            return page
        }
        if !isForeign {
            let isRefinable = WideReader.deservesSecondLook(page, lines)
            if !page.isEmpty, !Plausibility.isDoubtful(page.string()), isRefinable || !WideReader.doubtful(page, lines).isEmpty { early(finished(page)) }
            await improve()
            if !isImproved, isRefinable, let better = await WideReader.refine(page, lines, pixels, ask: wide) { page = better }
        }
        guard !Task.isCancelled else { return page }
        if isImproved {
            page.arrange()
            WideReader.wasNeeded = true
        }
        return finished(page)
    }

    /// Reads the alphabets Apple's reader doesn't know. Tests put their own here.
    static var wide: WideReader.Ask = VisionHelper.lines

    private static let overlap = 120

    /// How many strips to read a picture in. The service drops lines without
    /// saying so when a picture is very large, much taller than wide, or holds
    /// hundreds of lines, and can come back empty.
    private static func strips(_ image: CGImage, lines: Int) -> Int {
        let area = image.width * image.height, tallest = max(1400, image.width * 4 / 5)
        return max(area > 6_200_000 ? area / 3_500_000 + 1 : 1, (image.height + tallest - 1) / tallest, lines / 220 + 1)
    }

    static func text(in image: CGImage, lines: Int = 0) async -> TextPage {
        let count = strips(image, lines: lines)
        let height = image.height / max(1, count) + 1
        guard count > 1, height > overlap * 2 else { return await readStrip(image) }
        let strips = await withTaskGroup(of: (Int, [TextLine]).self) { group in
            for index in 0..<count {
                group.addTask {
                    guard !Task.isCancelled else { return (index, []) }
                    let top = index * height
                    let first = max(0, top - overlap), last = min(image.height, top + height + overlap)
                    guard let part = image.cropping(to: CGRect(x: 0, y: first, width: image.width, height: last - first))
                    else { return (index, []) }
                    // A line belongs to the strip that holds its middle, so seams read once.
                    return (index, await readStrip(part).lines.map { $0.placed(at: CGPoint(x: 0, y: first)) }
                        .filter { Int($0.box.midY) >= top && Int($0.box.midY) < top + height })
                }
            }
            return await group.reduce(into: [Int: [TextLine]]()) { $0[$1.0] = $1.1 }
        }
        return TextPage(lines: joined((0..<count).map { strips[$0] ?? [] }))
    }

    /// Continues each column across the seams, instead of reading the top half
    /// of every column first.
    static func joined(_ strips: [[TextLine]]) -> [TextLine] {
        var blocks = [[TextLine]]()
        for strip in strips {
            var current: Int?
            for line in strip {
                func follows(_ block: [TextLine]) -> Bool {
                    guard let last = block.last else { return false }
                    let gap = line.box.minY - last.box.maxY, size = max(line.box.height, last.box.height)
                    return gap > -size * 0.5 && gap < size * 2.5
                        && line.box.minX < last.box.maxX && last.box.minX < line.box.maxX
                }
                if let index = current, follows(blocks[index]) { blocks[index].append(line) }
                else if let index = blocks.lastIndex(where: follows) { blocks[index].append(line); current = index }
                else { blocks.append([line]); current = blocks.count - 1 }
            }
        }
        return blocks.flatMap { $0 }
    }

    private static let analyzer = ImageAnalyzer()

    static func readStrip(_ original: CGImage) async -> TextPage {
        let image = lit(original)
        if ImageAnalyzer.isSupported,
           let analysis = try? await analyzer.analyze(image, orientation: .up, configuration: .init([.text])),
           let page = LiveText.page(from: analysis, size: CGSize(width: image.width, height: image.height)) {
            return page
        }
        return visionPage(image)
    }

    /// Readers are at their best with black on white. In dark windows they lost
    /// half of the short numbers.
    private static func lit(_ image: CGImage) -> CGImage {
        guard let glance = GrayPixels(image, scale: min(1, 64 / CGFloat(max(image.width, image.height)))) else { return image }
        guard (0..<glance.bytes.count).reduce(0, { $0 + Int(glance.bytes[$1]) }) < glance.bytes.count * 100,
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return image }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.draw(image, in: all)
        context.invert(all)
        return context.makeImage() ?? image
    }

    private static func codes(in pixels: GrayPixels) async -> [TextLine] {
        guard pixels.mayHoldCode() else { return [] }
        return await VisionHelper.codes(in: pixels).map { TextLine($0.text, pieces: [($0.text, $0.box)], isCode: true) }
    }

    private static func visionPage(_ image: CGImage) -> TextPage {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        var page = TextPage()
        for observation in request.results ?? [] {
            guard let best = observation.topCandidates(1).first else { continue }
            var pieces = [(text: String, box: CGRect)]()
            var from = best.string.startIndex
            while let start = best.string[from...].firstIndex(where: { !$0.isWhitespace }) {
                let end = best.string[start...].firstIndex(where: \.isWhitespace) ?? best.string.endIndex
                if let box = try? best.boundingBox(for: start..<end)?.boundingBox {
                    pieces.append((String(best.string[start..<end]), image.pixels(box)))
                }
                from = end
            }
            if pieces.isEmpty { pieces = [(best.string, image.pixels(observation.boundingBox))] }
            page.lines.append(TextLine(best.string, pieces: pieces, rightToLeft: best.string.isRightToLeft))
        }
        return page
    }
}

/// Word positions inside a Live Text result. The public type only hands out a
/// transcript, so this reads the lines the way Safari's own Live Text does.
private enum LiveText {
    static func page(from analysis: ImageAnalysis, size: CGSize) -> TextPage? {
        guard let inner = Mirror(reflecting: analysis).children.first?.value as? NSObject,
              let lines = inner.read("allLines") as? [NSObject] else { return nil }
        var found = [(string: String, pieces: [(text: String, box: CGRect)], wraps: Bool)]()
        for line in lines {
            guard let string = line.read("string") as? String, !string.isEmpty else { continue }
            let children = line.read("children") as? [NSObject] ?? []
            var pieces = children.compactMap { child -> (text: String, box: CGRect)? in
                guard let text = child.read("string") as? String, let box = box(child, size) else { return nil }
                return (text, box)
            }
            if pieces.isEmpty {
                guard let box = box(line, size) else { return nil }
                pieces = [(string, box)]
            }
            found.append((string, pieces, line.read("shouldWrap") as? Bool ?? false))
        }
        // The table is matched by its text, so it goes by the original strings.
        let original = found.map(\.string)
        if !found.contains(where: \.string.hasOwnCyrillic) {
            found = found.map { ($0.string.withLatinLookalikes, $0.pieces.map { ($0.text.withLatinLookalikes, $0.box) }, $0.wraps) }
        }
        var page = TextPage(lines: found.map {
            TextLine($0.string, pieces: $0.pieces, wraps: $0.wraps, rightToLeft: $0.string.isRightToLeft)
        })
        if let result = inner.read("imageAnalysisResult") as? NSObject,
           let text = result.read("attributedText") as? NSAttributedString {
            page.table = table(in: text, lines: original)
        }
        return page
    }

    private static func box(_ object: NSObject, _ size: CGSize) -> CGRect? {
        guard let quad = object.read("quad") as? NSObject,
              let box = (quad.read("boundingBox") as? NSValue)?.rectValue, !box.isEmpty else { return nil }
        return CGRect(x: box.minX * size.width, y: box.minY * size.height,
                      width: box.width * size.width, height: box.height * size.height)
    }

    /// Live Text marks table cells with the text system's own table blocks.
    private static func table(in text: NSAttributedString, lines: [String]) -> [[[Int]]]? {
        var cells = [(row: Int, column: Int, lines: [Int])]()
        var owner: NSTextTable?
        var cursor = 0
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, stop in
            let blocks = (value as? NSParagraphStyle)?.textBlocks ?? []
            guard let block = blocks.compactMap({ $0 as? NSTextTableBlock }).first else { return }
            if owner == nil { owner = block.table }
            guard block.table === owner else { stop.pointee = true; return }
            var rest = (text.string as NSString).substring(with: range)[...]
            var inside = [Int]()
            while let index = (cursor..<lines.count).first(where: { rest.contains(lines[$0]) }),
                  let found = rest.range(of: lines[index]) {
                inside.append(index)
                rest = rest[found.upperBound...]
                cursor = index + 1
            }
            cells.append((block.startingRow, block.startingColumn, inside))
        }
        let rows = (cells.map(\.row).max() ?? -1) + 1, columns = (cells.map(\.column).max() ?? -1) + 1
        guard rows > 1, columns > 1 else { return nil }
        var grid = Array(repeating: Array(repeating: [Int](), count: columns), count: rows)
        for cell in cells { grid[cell.row][cell.column] += cell.lines }
        return grid
    }
}

private extension NSObject {
    /// `value(forKey:)` raises when a private property is gone. This answers nil.
    func read(_ key: String) -> Any? {
        responds(to: NSSelectorFromString(key)) ? value(forKey: key) : nil
    }
}

extension CGImage {
    /// Vision counts from the bottom left, in fractions.
    func pixels(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX * CGFloat(width), y: (1 - box.maxY) * CGFloat(height),
               width: box.width * CGFloat(width), height: box.height * CGFloat(height))
    }
}
