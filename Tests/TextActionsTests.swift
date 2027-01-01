import AppKit

// Selecting text in a picture has to feel like a document. The page is built by
// hand here, so this checks the selecting and not the reading.

@main
enum TextActionsTests {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        VisionHelper.answerIfAsked()
        selectionFollowsReadingOrder()
        clicksPickWordsAndLines()
        marginsAnswer()
        rightToLeft()
        rowsAndTables()
        hiddenTextIsGone()
        sensitiveThings()
        highlight()
        lookalikes()
        stripsKeepColumns()
        view()
        print("Text actions tests passed")
    }

    /// Words 10 wide per letter, 20 high, at a given origin.
    static func line(_ text: String, _ x: CGFloat, _ y: CGFloat, wraps: Bool = false) -> TextLine {
        var pieces = [(text: String, box: CGRect)](), at = x
        for word in text.split(separator: " ") {
            pieces.append((String(word), CGRect(x: at, y: y, width: CGFloat(word.count) * 10, height: 20)))
            at += CGFloat(word.count + 1) * 10
        }
        return TextLine(text, pieces: pieces, wraps: wraps, rightToLeft: text.isRightToLeft)
    }

    static let page = TextPage(lines: [
        line("The harbour opens", 20, 20, wraps: true), line("at seven sharp", 20, 50),
        line("Bring your papers", 400, 20), line("and a coat", 400, 50)])

    static func select(_ page: TextPage, _ a: CGPoint, _ b: CGPoint) -> String {
        let p = page.position(at: a), q = page.position(at: b)
        return page.string(in: min(p, q)..<max(p, q))
    }

    static func selectionFollowsReadingOrder() {
        precondition(select(page, CGPoint(x: 20, y: 30), CGPoint(x: 200, y: 60)) == "The harbour opens at seven sharp",
                     "A wrapped line goes on with a space")
        // Backwards gives the same text.
        precondition(select(page, CGPoint(x: 200, y: 60), CGPoint(x: 20, y: 30)) == "The harbour opens at seven sharp")
        precondition(select(page, CGPoint(x: 60, y: 60), CGPoint(x: 620, y: 30)) == "even sharp\nBring your papers" ||
                     select(page, CGPoint(x: 60, y: 60), CGPoint(x: 620, y: 30)).hasSuffix("sharp\nBring your papers"),
                     "Columns are read one after the other")
        precondition(page.string() == "The harbour opens at seven sharp\nBring your papers\nand a coat")
        let japanese = TextPage(lines: [line("会議は午後", 20, 20, wraps: true), line("三時です", 20, 50)])
        precondition(japanese.string() == "会議は午後三時です", "No space inside a Japanese sentence")
    }

    static func clicksPickWordsAndLines() {
        let word = page.word(at: CGPoint(x: 100, y: 30))
        precondition(page.string(in: word) == "harbour")
        precondition(page.string(in: page.word(at: CGPoint(x: 61, y: 31))) == "harbour", "The word under the pointer, not the nearest edge")
        precondition(page.string(in: page.unit(.line, at: word.lowerBound)) == "The harbour opens")
        let address = TextPage(lines: [line("mail crew@pier.example now", 20, 20)])
        precondition(address.link(at: CGPoint(x: 120, y: 30))?.absoluteString == "mailto:crew@pier.example")
        precondition(address.link(at: CGPoint(x: 30, y: 30)) == nil)
    }

    static func marginsAnswer() {
        precondition(page.position(at: CGPoint(x: 200, y: 58)) == TextPosition(line: 1, offset: 14), "Right of a line is its end")
        precondition(page.position(at: CGPoint(x: 0, y: 0)) == TextPosition(line: 0, offset: 0))
        precondition(page.position(at: CGPoint(x: 25, y: 300)) == TextPosition(line: 1, offset: 14), "Below the text is the end")
        precondition(page.isText(at: CGPoint(x: 40, y: 30)) && !page.isText(at: CGPoint(x: 320, y: 30)))
        precondition(TextPage().string().isEmpty && TextPage().rects(for: TextPage().all).isEmpty)
    }

    static func rightToLeft() {
        // Three words from right to left, as a reader reports them.
        let text = "مرحبا بكم هنا"
        let pieces: [(text: String, box: CGRect)] = [
            ("مرحبا", CGRect(x: 200, y: 10, width: 60, height: 20)), ("بكم", CGRect(x: 150, y: 10, width: 40, height: 20)),
            ("هنا", CGRect(x: 100, y: 10, width: 40, height: 20))]
        let page = TextPage(lines: [TextLine(text, pieces: pieces, rightToLeft: true)])
        precondition(page.position(at: CGPoint(x: 260, y: 20)).offset == 0, "It starts at the right")
        precondition(page.position(at: CGPoint(x: 100, y: 20)).offset == text.utf16.count)
        precondition(select(page, CGPoint(x: 262, y: 20), CGPoint(x: 150, y: 20)) == "مرحبا بكم")
        let first = page.rects(for: TextPosition(line: 0, offset: 0)..<TextPosition(line: 0, offset: 5))
        precondition(first == [CGRect(x: 200, y: 10, width: 60, height: 20)], "The highlight covers the first word, on the right")
    }

    static func rowsAndTables() {
        var page = TextPage(lines: [line("Boat", 20, 20), line("Days", 200, 20), line("Marlin", 20, 60), line("Kittiwake", 20, 100), line("31", 200, 100)])
        page.table = [[[0], [1]], [[2], []], [[3], [4]]]
        precondition(page.string() == "Boat\tDays\nMarlin\nKittiwake\t31", "Cells of a row stay in one row")
        // Title, then the line under the table, then the table: as readers report it.
        var mixed = TextPage(lines: [line("Ferry times", 20, 20), line("Questions? Write to the harbour", 20, 200),
                                     line("Pier", 20, 60), line("7:30", 280, 60), line("Mill", 20, 100), line("8:15", 280, 100)])
        mixed.table = [[[2], [3]], [[4], [5]]]
        mixed.putInOrder()
        precondition(mixed.string() == "Ferry times\nPier\t7:30\nMill\t8:15\nQuestions? Write to the harbour", mixed.string())
        precondition(mixed.tableText == "Pier\t7:30\nMill\t8:15")
        var columns = page
        columns.putInOrder()
        precondition(columns.string() == page.string(), "Columns must stay as they are")
        // Labels and their numbers, reported one column after the other.
        var list = TextPage(lines: [line("Marlin", 20, 20), line("Petrel", 20, 60), line("Gannet", 20, 100), line("7", 300, 20), line("31", 300, 100)])
        list.readAcross()
        precondition(list.string() == "Marlin\t7\nPetrel\nGannet\t31", list.string())
        // Two columns of words stay columns.
        var links = TextPage(lines: [line("About", 20, 20), line("Press", 20, 60), line("Help", 300, 20), line("Terms", 300, 60)])
        links.readAcross()
        precondition(links.lines.map(\.string) == ["About", "Press", "Help", "Terms"])
        // A number found later lands in its row and its cell.
        page.insert(line("8", 200, 60))
        precondition(page.string() == "Boat\tDays\nMarlin\t8\nKittiwake\t31")
        precondition(page.tableText == "Boat\tDays\nMarlin\t8\nKittiwake\t31")
    }

    static func hiddenTextIsGone() {
        let hidden = page.hiding([CGRect(x: 55, y: 18, width: 80, height: 24), CGRect(x: 390, y: 40, width: 200, height: 40)])
        precondition(hidden.string() == "The opens at seven sharp\nBring your papers", "Redacted text can still be copied")
        var table = TextPage(lines: [line("Name", 20, 20), line("Code", 200, 20), line("Ada", 20, 60), line("4411", 200, 60)])
        table.table = [[[0], [1]], [[2], [3]]]
        precondition(table.hiding([CGRect(x: 190, y: 50, width: 80, height: 40)]).tableText == "Name\tCode\nAda\t")
    }

    static func sensitiveThings() {
        func found(_ kind: TextPage.Sensitive, _ text: String) -> [String] {
            TextPage.matches(kind, in: text).map { (text as NSString).substring(with: NSRange($0)) }
        }
        for mail in ["orders@harbour-office.example", "ada.l+work@mail.pier.example", "x_y@a-b.co.uk"] {
            precondition(found(.email, "Write to \(mail), please") == [mail], mail)
        }
        precondition(found(.email, "meet @ noon, 5 @ 3.50").isEmpty)
        for phone in ["+1 (555) 010-0199", "+44 20 7946 0958", "050-555-0123", "(02) 5550 1234", "555.010.0199", "+972 50 555 0123"] {
            precondition(found(.phone, "Call \(phone) today").joined().filter(\.isNumber) == phone.filter(\.isNumber), "Missed \(phone)")
        }
        for harmless in ["on 2026-03-14 at 09:41", "Total 1,284.50 and 12.50 each", "Version 14.2.1 (23C71)", "Berth A12, 31 days", "192.168.10.24", "403.00 234.00 182.00"] {
            precondition(found(.phone, harmless).isEmpty, "\(harmless) is no phone number: \(found(.phone, harmless))")
        }
        // An address broken over two lines is covered on both.
        let split = TextPage(lines: [line("write to ada@pier", 20, 20, wraps: true), line(".example today", 20, 50)])
        precondition(split.rects(of: .email).count == 2)
    }

    static func highlight() {
        func shapes(_ lines: [TextLine]) -> [TextHighlight.Paragraph] { TextHighlight.paragraphs(lines.map { ($0.box, $0.onDark) }) }
        // Three lines of one paragraph, and a second column beside them.
        let text = [line("The harbour opens", 20, 20), line("at seven sharp every", 20, 46), line("day", 20, 72), line("Bring your papers", 500, 20)]
        let found = shapes(text)
        precondition(found.map(\.rows.count).sorted() == [1, 3], "Lines that touch make one shape: \(found.map(\.rows.count))")
        precondition(shapes([line("One", 20, 20), line("Two", 20, 120)]).count == 2, "Far lines stay apart")
        precondition(shapes([line("Cell", 20, 20), line("next", 66, 20)]).count == 1, "Neighbours in a row that touch are one shape")
        // Every letter lies inside, with even room around it.
        let page = TextPage(lines: text), all = TextHighlight(page).onLight
        for line in text { for word in line.words {
            let box = word.box.insetBy(dx: -2, dy: -2)
            for p in [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.midX, y: box.midY)] { precondition(all.contains(p), "Text outside its highlight") }
        } }
        precondition(!all.contains(CGPoint(x: 300, y: 80)) && !all.contains(CGPoint(x: 420, y: 30)), "Nothing else is highlighted")
        // What is redacted loses its highlight.
        let hidden = TextHighlight(page.hiding([text[3].box])).onLight
        precondition(!hidden.contains(CGPoint(x: 540, y: 30)) && hidden.contains(CGPoint(x: 40, y: 30)))
        precondition(TextHighlight(TextPage()).isEmpty)
    }

    static func lookalikes() {
        precondition("ВОЗ".withLatinLookalikes == "B03" && "А12".withLatinLookalikes == "A12" && "Marlin".withLatinLookalikes == "Marlin")
        precondition("Привет".hasOwnCyrillic && !"ВОЗ".hasOwnCyrillic)
    }

    static func stripsKeepColumns() {
        let top = [line("a1", 20, 20), line("a2", 20, 50), line("b1", 400, 20), line("b2", 400, 50)]
        let bottom = [line("a3", 20, 80), line("a4", 20, 110), line("b3", 400, 80)]
        precondition(TextReader.joined([top, bottom]).map(\.string) == ["a1", "a2", "a3", "a4", "b1", "b2", "b3"])
    }

    /// The same through real events.
    static func view() {
        let view = TextActionsView(frame: CGRect(x: 0, y: 0, width: 700, height: 200))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.page = page
        var copied = [String]()
        view.copyText = { copied.append($0) }
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.mouseEvent(with: type, location: view.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: flags, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
            switch type {
            case .leftMouseDown: view.mouseDown(with: event)
            case .leftMouseDragged: view.mouseDragged(with: event)
            default: view.mouseUp(with: event)
            }
        }
        send(.leftMouseDown, 20, 30); send(.leftMouseDragged, 100, 40); send(.leftMouseDragged, 160, 60); send(.leftMouseUp, 160, 60)
        precondition(view.selectedText == "The harbour opens at seven sharp", view.selectedText)
        send(.leftMouseDown, 100, 30, clicks: 2)
        precondition(view.selectedText == "harbour")
        send(.leftMouseDragged, 70, 60)
        precondition(view.selectedText == "harbour opens at seven", "A double-click drag goes by words: \(view.selectedText)")
        send(.leftMouseUp, 70, 60)
        send(.leftMouseDown, 100, 60, clicks: 3); send(.leftMouseUp, 100, 60)
        precondition(view.selectedText == "at seven sharp")
        send(.leftMouseDown, 20, 30, flags: .shift); send(.leftMouseUp, 20, 30)
        precondition(view.selectedText == "The harbour opens at seven sharp", "Shift extends")
        view.selectAll(nil)
        view.copy(nil)
        precondition(copied == [page.string()])
        precondition(view.clearSelection() && !view.clearSelection())
    }
}
