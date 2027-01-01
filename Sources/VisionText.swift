import AppKit

// The text found in one picture, laid out so it can be selected like a document.
// Boxes are picture pixels with the origin at the top left. Offsets are UTF-16.

struct TextWord {
    let range: Range<Int>
    let box: CGRect
    let rightToLeft: Bool
    /// The x position before each character, then the one after the last.
    let stops: [(offset: Int, x: CGFloat)]

    init(_ text: String, at start: Int, box: CGRect) {
        range = start..<(start + text.utf16.count)
        self.box = box
        rightToLeft = text.isRightToLeft
        // Readers report boxes per word. Real letter widths place the caret
        // between letters far better than equal slices do.
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 40)]
        func width(_ s: Substring) -> CGFloat { (String(s) as NSString).size(withAttributes: attributes).width }
        let total = max(1, width(text[...]))
        var result = [(offset: Int, x: CGFloat)]()
        var index = text.startIndex
        while true {
            let share = width(text[..<index]) / total
            result.append((start + text[..<index].utf16.count,
                           rightToLeft ? box.maxX - box.width * share : box.minX + box.width * share))
            if index == text.endIndex { break }
            index = text.index(after: index)
        }
        stops = result
    }

    func x(at offset: Int) -> CGFloat {
        stops.last { $0.offset <= offset }?.x ?? stops[0].x
    }
}

struct TextLine {
    let string: String
    let words: [TextWord]
    let box: CGRect
    /// The sentence goes on in the next line, so copying joins them with a space.
    var wraps = false
    var rightToLeft = false
    /// A QR or bar code. Its text is the payload.
    var isCode = false
    /// Light letters on something dark.
    var onDark = false

    var length: Int { string.utf16.count }

    /// `pieces` are the words in reading order. They are looked up in `string`,
    /// which also holds the spacing between them.
    init(_ string: String, pieces: [(text: String, box: CGRect)], wraps: Bool = false,
         rightToLeft: Bool = false, isCode: Bool = false) {
        self.string = string
        self.wraps = wraps
        self.rightToLeft = rightToLeft
        self.isCode = isCode
        let whole = string as NSString
        var found = [TextWord]()
        var cursor = 0
        for piece in pieces where !piece.text.isEmpty {
            let range = whole.range(of: piece.text, options: .literal,
                                    range: NSRange(location: cursor, length: whole.length - cursor))
            guard range.location != NSNotFound else { continue }
            found.append(TextWord(piece.text, at: range.location, box: piece.box))
            cursor = range.upperBound
        }
        words = found
        box = found.reduce(CGRect.null) { $0.union($1.box) }
    }

    func text(_ range: Range<Int>) -> String {
        (string as NSString).substring(with: NSRange(range.clamped(to: 0..<length)))
    }
}

struct TextPosition: Comparable {
    var line: Int
    var offset: Int
    static func < (a: Self, b: Self) -> Bool { (a.line, a.offset) < (b.line, b.offset) }
}

struct TextPage {
    enum Unit { case character, word, line }
    enum Sensitive: CaseIterable { case email, phone }

    var lines: [TextLine] = []
    /// Holds lines only the model for many languages could read.
    var isForeign = false
    /// Rows of cells. Each cell lists the lines inside it.
    var table: [[[Int]]]?

    var isEmpty: Bool { lines.isEmpty }
    var start: TextPosition { TextPosition(line: 0, offset: 0) }
    var end: TextPosition { TextPosition(line: max(0, lines.count - 1), offset: lines.last?.length ?? 0) }
    var all: Range<TextPosition> { start..<end }

    // MARK: Copying

    func string(in range: Range<TextPosition>? = nil) -> String {
        guard !lines.isEmpty else { return "" }
        let range = range ?? all
        var result = ""
        for index in range.lowerBound.line...range.upperBound.line where lines.indices.contains(index) {
            let line = lines[index]
            let from = index == range.lowerBound.line ? range.lowerBound.offset : 0
            let to = index == range.upperBound.line ? range.upperBound.offset : line.length
            result += line.text(from..<max(from, to))
            if index < range.upperBound.line {
                result += line.wraps ? joiner(after: index) : shareRow(index, index + 1) ? "\t" : "\n"
            }
        }
        return result
    }

    /// Cells of a table, or a label and its value: beside each other, not below.
    private func shareRow(_ a: Int, _ b: Int) -> Bool {
        guard lines.indices.contains(a), lines.indices.contains(b), !lines[a].isCode, !lines[b].isCode else { return false }
        let a = lines[a].box, b = lines[b].box
        let shared = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        return shared > min(a.height, b.height) * 0.6 && (a.maxX <= b.minX || b.maxX <= a.minX)
    }

    /// Top and bottom of the row a line is in, so highlights in a row line up.
    private func rowBox(_ index: Int) -> CGRect {
        var box = lines[index].box, first = index, last = index
        while shareRow(first - 1, first) { first -= 1; box = box.union(lines[first].box) }
        while shareRow(last, last + 1) { last += 1; box = box.union(lines[last].box) }
        return CGRect(x: lines[index].box.minX, y: box.minY, width: lines[index].box.width, height: box.height)
    }

    /// Chinese and Japanese run on without a space.
    private func joiner(after index: Int) -> String {
        guard let last = lines[index].string.unicodeScalars.last, last.value >= 0x2E80, last.value < 0xFF00,
              !(0xAC00...0xD7AF).contains(last.value) else { return " " }
        return ""
    }

    /// Tab-separated, which spreadsheets split into cells when pasted.
    var tableText: String? {
        table?.map { row in
            row.map { cell in
                cell.map { lines[$0].string }.joined(separator: " ").replacingOccurrences(of: "\t", with: " ")
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    // MARK: Pointing

    /// True where the pointer is an I-beam: on a line or just around it.
    func isText(at point: CGPoint) -> Bool {
        lines.contains { $0.box.insetBy(dx: -$0.box.height * 0.5, dy: -$0.box.height * 0.25).contains(point) }
    }

    /// The caret nearest to `point`, the way a document answers a click in its margins.
    func position(at point: CGPoint) -> TextPosition {
        var best = (index: 0, distance: CGFloat.infinity)
        for (index, line) in lines.enumerated() {
            let dx = max(line.box.minX - point.x, 0, point.x - line.box.maxX)
            let dy = max(line.box.minY - point.y, 0, point.y - line.box.maxY)
            // Being on the right row matters more than being close to its end.
            let distance = dx * dx + 9 * dy * dy
            if distance < best.distance { best = (index, distance) }
        }
        guard lines.indices.contains(best.index) else { return start }
        let line = lines[best.index]
        // Well above or below all text means its very start or end, not the nearest letter.
        if point.y < line.box.minY - line.box.height * 0.6 { return TextPosition(line: best.index, offset: 0) }
        if point.y > line.box.maxY + line.box.height * 0.6 {
            return TextPosition(line: best.index, offset: line.length)
        }
        return TextPosition(line: best.index, offset: offset(in: line, x: point.x))
    }

    private func offset(in line: TextLine, x: CGFloat) -> Int {
        guard !line.isCode else { return x < line.box.midX ? 0 : line.length }
        var best = (offset: 0, distance: CGFloat.infinity)
        for word in line.words {
            for stop in word.stops {
                let distance = abs(stop.x - x)
                if distance < best.distance { best = (stop.offset, distance) }
            }
        }
        return best.offset
    }

    /// The word or line that holds `position`.
    func unit(_ unit: Unit, at position: TextPosition) -> Range<TextPosition> {
        guard lines.indices.contains(position.line) else { return start..<start }
        let line = lines[position.line]
        func range(_ from: Int, _ to: Int) -> Range<TextPosition> {
            TextPosition(line: position.line, offset: from)..<TextPosition(line: position.line, offset: max(from, to))
        }
        switch unit {
        case .character: return position..<position
        case .line: return range(0, line.length)
        case .word:
            guard !line.isCode, line.length > 0 else { return range(0, line.length) }
            let index = min(position.offset, line.length - 1)
            let found = NSAttributedString(string: line.string).doubleClick(at: index)
            return range(found.location, found.upperBound)
        }
    }

    /// The word under `point`, not the one whose edge is nearest.
    func word(at point: CGPoint) -> Range<TextPosition> {
        for (index, line) in lines.enumerated()
        where line.box.insetBy(dx: 0, dy: -line.box.height * 0.25).contains(point) {
            guard let word = line.words.first(where: { $0.box.minX <= point.x && point.x <= $0.box.maxX })
            else { continue }
            let under = word.stops.lastIndex { word.rightToLeft ? $0.x >= point.x : $0.x <= point.x } ?? 0
            let offset = word.stops[min(under, max(0, word.stops.count - 2))].offset
            return unit(.word, at: TextPosition(line: index, offset: offset))
        }
        return unit(.word, at: position(at: point))
    }

    /// What to highlight, one run of touching words at a time.
    func rects(for range: Range<TextPosition>) -> [CGRect] {
        guard !range.isEmpty else { return [] }
        var result = [CGRect]()
        for index in range.lowerBound.line...range.upperBound.line where lines.indices.contains(index) {
            let line = lines[index]
            let from = index == range.lowerBound.line ? range.lowerBound.offset : 0
            let to = index == range.upperBound.line ? range.upperBound.offset : line.length
            result += rects(in: index, from..<max(from, to))
        }
        return result
    }

    private func rects(in index: Int, _ range: Range<Int>) -> [CGRect] {
        let line = lines[index], row = rowBox(index)
        var pieces = [CGRect]()
        for word in line.words where word.range.overlaps(range) {
            let a = word.x(at: max(range.lowerBound, word.range.lowerBound))
            let b = word.x(at: min(range.upperBound, word.range.upperBound))
            pieces.append(CGRect(x: min(a, b), y: row.minY, width: abs(b - a), height: row.height))
        }
        // Left to right on the screen, so text in two directions merges correctly.
        pieces.sort { $0.minX < $1.minX }
        return pieces.reduce(into: []) { merged, piece in
            if let last = merged.last, piece.minX - last.maxX < line.box.height * 1.2 {
                merged[merged.count - 1] = last.union(piece)
            } else { merged.append(piece) }
        }
    }

    // MARK: Order

    /// Readers list tables after everything around them, so a line under a
    /// table came before it. Here a line always follows what stands above it.
    /// Apart from that the order stays, which keeps columns together.
    mutating func putInOrder() {
        let boxes = lines.map(\.box)
        func isAbove(_ a: CGRect, _ b: CGRect) -> Bool {
            a.maxY <= b.midY && min(a.maxX, b.maxX) - max(a.minX, b.minX) > min(a.width, b.width) * 0.2
        }
        var waiting = boxes.map { box in boxes.reduce(0) { $0 + (isAbove($1, box) ? 1 : 0) } }
        var order = [Int](), placed = [Bool](repeating: false, count: lines.count)
        while order.count < lines.count {
            guard let next = lines.indices.first(where: { !placed[$0] && waiting[$0] == 0 }) else { return }
            placed[next] = true
            order.append(next)
            for index in lines.indices where !placed[index] && isAbove(boxes[next], boxes[index]) { waiting[index] -= 1 }
        }
        guard order != Array(lines.indices) else { return }
        var places = [Int: Int]()
        for (new, old) in order.enumerated() { places[old] = new }
        lines = order.map { lines[$0] }
        table = table?.map { row in row.map { cell in cell.compactMap { places[$0] } } }
    }

    // MARK: Hiding

    /// The page without words that `rects` cover. Redacted text must not stay copyable.
    func hiding(_ rects: [CGRect]) -> TextPage {
        guard !rects.isEmpty else { return self }
        var kept = [TextLine]()
        var renumbered = [Int: Int]()
        for (index, line) in lines.enumerated() {
            let visible = line.words.filter { word in
                !rects.contains { rect in
                    let shared = rect.intersection(word.box)
                    return !shared.isNull && shared.width * shared.height > word.box.width * word.box.height * 0.15
                }
            }
            guard !visible.isEmpty else { continue }
            renumbered[index] = kept.count
            if visible.count == line.words.count { kept.append(line); continue }
            let pieces = visible.map { (text: line.text($0.range), box: $0.box) }
            var rest = TextLine(pieces.map(\.text).joined(separator: " "), pieces: pieces, wraps: line.wraps,
                                rightToLeft: line.rightToLeft, isCode: line.isCode)
            rest.onDark = line.onDark
            kept.append(rest)
        }
        var page = self
        page.lines = kept
        page.table = table?.map { row in row.map { cell in cell.compactMap { renumbered[$0] } } }
        return page
    }

    // MARK: Emails and phone numbers

    /// Whole words are covered, never part of one.
    func rects(of kind: Sensitive) -> [CGRect] {
        var result = [CGRect]()
        for paragraph in paragraphs() {
            for match in Self.matches(kind, in: paragraph.string) {
                for piece in paragraph.pieces where piece.range.overlaps(match) {
                    let line = lines[piece.line]
                    let start = piece.range.lowerBound
                    let words = line.words.filter {
                        $0.range.lowerBound + start < match.upperBound && $0.range.upperBound + start > match.lowerBound
                    }
                    guard let first = words.map(\.range.lowerBound).min(),
                          let last = words.map(\.range.upperBound).max() else { continue }
                    result += rects(in: piece.line, first..<last).map(Self.cover)
                }
            }
        }
        return result
    }

    /// A little larger than the text, without touching the words beside it.
    static func cover(_ rect: CGRect) -> CGRect {
        rect.insetBy(dx: -1, dy: -max(2, (rect.height * 0.12).rounded(.up))).integral
    }

    /// Lines that wrap are searched as one, so an address split in two is found.
    private func paragraphs() -> [(string: String, pieces: [(line: Int, range: Range<Int>)])] {
        var result = [(string: String, pieces: [(line: Int, range: Range<Int>)])]()
        var open = false
        for (index, line) in lines.enumerated() {
            if open { result[result.count - 1].string += " " } else { result.append(("", [])) }
            let start = result[result.count - 1].string.utf16.count
            result[result.count - 1].string += line.string
            result[result.count - 1].pieces.append((index, start..<(start + line.length)))
            open = line.wraps
        }
        return result
    }

    private static let email = try! NSRegularExpression(
        pattern: #"[\p{L}\d._%+'\-]+\s?@\s?[\p{L}\d\-]+(?:\s?\.\s?[\p{L}\d\-]+)*\s?\.\s?\p{L}{2,}"#)
    private static let number = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\d.,:/\-+])\+?(?:\(\d{1,4}\)|\d{1,8})(?:[ .\-–]{1,2}(?:\(\d{1,4}\)|\d{2,8}))*(?![\p{L}\d]|[.,:/\-]\d)"#)
    private static let date = try! NSRegularExpression(pattern: #"\b(?:(?:19|20)\d\d[ .\-–](?:0?[1-9]|1[0-2])[ .\-–](?:0?[1-9]|[12]\d|3[01])"#
        + #"|(?:0?[1-9]|[12]\d|3[01])[ .\-–](?:0?[1-9]|[12]\d|3[01])[ .\-–](?:19|20)\d\d)\b"#)
    private static let phones = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue)
    private static let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func matches(_ kind: Sensitive, in string: String) -> [Range<Int>] {
        let whole = NSRange(location: 0, length: string.utf16.count)
        func isOtherNumber(_ text: String) -> Bool {
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count == 4, parts.allSatisfy({ Int($0).map { $0 < 256 } == true }) { return true } // a network address
            return !text.hasPrefix("+") && date.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
        }
        switch kind {
        case .email:
            guard string.contains("@") else { return [] }
            return email.matches(in: string, range: whole).map { $0.range.lowerBound..<$0.range.upperBound }
        case .phone:
            // Apple's detector knows national formats. The pattern adds what it
            // leaves out, and is strict so prices and dates survive.
            let known = (phones?.matches(in: string, range: whole) ?? []).filter {
                !isOtherNumber((string as NSString).substring(with: $0.range))
            }.map { $0.range.lowerBound..<$0.range.upperBound }
            let others = number.matches(in: string, range: whole).filter { match in
                let text = (string as NSString).substring(with: match.range)
                let digits = text.filter(\.isNumber).count
                let separators = Set(text.filter { " .-–".contains($0) })
                return (7...15).contains(digits) && (text.hasPrefix("+") || !separators.isEmpty)
                    && !(separators.contains(".") && separators.count > 1)
                    && (text.hasPrefix("+") || text.hasPrefix("0") || text.contains("(") || digits >= 9
                        || separators == ["-"])
                    && !isOtherNumber(text)
            }.map { $0.range.lowerBound..<$0.range.upperBound }
            // The detector may see only part of a number, without its country code.
            return (known + others).sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { merged, next in
                if let last = merged.last, next.lowerBound < last.upperBound {
                    merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, next.upperBound)
                } else { merged.append(next) }
            }
        }
    }

    /// The web or mail address at `point`, if there is one.
    func link(at point: CGPoint) -> URL? {
        for line in lines where line.box.insetBy(dx: 0, dy: -line.box.height * 0.25).contains(point) {
            guard let word = line.words.first(where: { $0.box.minX <= point.x && point.x <= $0.box.maxX })
            else { continue }
            let found = Self.links?.matches(in: line.string, range: NSRange(location: 0, length: line.length)) ?? []
            return found.first {
                $0.range.lowerBound < word.range.upperBound && word.range.lowerBound < $0.range.upperBound
            }?.url
        }
        return nil
    }
}

extension String {
    private static let lookalikes: [Character: Character] = [
        "А": "A", "В": "B", "Е": "E", "К": "K", "М": "M", "Н": "H", "О": "O", "Р": "P", "С": "C", "Т": "T", "Х": "X",
        "У": "Y", "І": "I", "З": "3", "а": "a", "е": "e", "о": "o", "р": "p", "с": "c", "у": "y", "х": "x", "і": "i"]

    private static func isCyrillic(_ c: Character) -> Bool { c.unicodeScalars.contains { (0x400...0x4FF).contains($0.value) } }

    /// Cyrillic letters that no Latin letter resembles.
    var hasOwnCyrillic: Bool { contains { Self.isCyrillic($0) && Self.lookalikes[$0] == nil } }

    /// "B03" is sometimes read as the Cyrillic "ВОЗ", which looks the same and
    /// then can't be searched for. Keeps the length.
    var withLatinLookalikes: String {
        guard contains(where: Self.isCyrillic) else { return self }
        var letters = map { Self.lookalikes[$0] ?? $0 }
        for i in letters.indices where letters[i] == "O" {
            if (i > 0 && letters[i - 1].isNumber) || (i + 1 < letters.count && letters[i + 1].isNumber) { letters[i] = "0" }
        }
        return String(letters)
    }

    /// Decided by the first letter that has a direction, like the system does.
    var isRightToLeft: Bool {
        for scalar in unicodeScalars where scalar.properties.isAlphabetic {
            return (0x590...0x8FF).contains(scalar.value) || (0xFB1D...0xFDFF).contains(scalar.value)
                || (0xFE70...0xFEFC).contains(scalar.value)
        }
        return false
    }
}
