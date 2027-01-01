import AppKit

// Reading alphabets Apple's reader doesn't know. The model itself is replaced by
// answers written here, so this checks everything around it: which lines are
// asked for, who wins, the typed order, right-to-left pages, and selecting.

@main
enum AlphabetTests {
    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        VisionHelper.answerIfAsked()
        typedOrder()
        direction()
        charactersBecomeLines()
        nonsenseIsNoticed()
        await theBetterReaderWins()
        await smallPrintGetsASecondLook()
        rightToLeftPages()
        iconsAreNoLetters()
        findsLinesAndWords()
        findsLargeType()
        print("Alphabet tests passed")
    }

    // MARK: Order

    /// How macOS lays a typed line out, from left to right on the screen.
    static func shown(_ text: String, rightToLeft: Bool? = nil) -> [Character] {
        var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20), .ligature: 0]
        if let rightToLeft {
            let style = NSMutableParagraphStyle()
            style.baseWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
            attributes[.paragraphStyle] = style
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), typed = text as NSString
        var glyphs = [(x: CGFloat, index: Int, toLeft: Bool)]()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            var places = [CGPoint](repeating: .zero, count: count), indices = [CFIndex](repeating: 0, count: count)
            CTRunGetPositions(run, CFRange(), &places)
            CTRunGetStringIndices(run, CFRange(), &indices)
            for i in 0..<count { glyphs.append((places[i].x, indices[i], CTRunGetStatus(run).contains(.rightToLeft))) }
        }
        let mirrored = ["(": ")", ")": "(", "[": "]", "]": "["]
        var seen = Set<Int>(), result = [Character]()
        for glyph in glyphs.sorted(by: { $0.x < $1.x }) {
            let range = typed.rangeOfComposedCharacterSequence(at: glyph.index)
            guard seen.insert(range.location).inserted else { continue }
            let character = typed.substring(with: range)
            if glyph.toLeft, range.upperBound < typed.length {
                // One glyph for two letters, like the Arabic lam and alef.
                let next = typed.rangeOfComposedCharacterSequence(at: range.upperBound)
                if !glyphs.contains(where: { NSLocationInRange($0.index, next) }) { result += Array(typed.substring(with: next)) }
            }
            result += Array(glyph.toLeft ? mirrored[character] ?? character : character)
        }
        return result
    }

    static let sentences = [
        "הפגישה נדחתה ליום שלישי, בשעה עשר.", "התקנתי את Blender על המחשב החדש", "שילמנו ₪3,475.60 על התיקון", "נפגשים ב-27/09/2026 בשעה 18:15",
        "כתבו לנו אל help@lantern.example", "ד\"ר כץ מקבלת בקומה 5, חדר 512", "ההורדה הגיעה ל-64% מתוך 8.3 GB", "פתחו את Wi-Fi (בהגדרות) ואז בחרו \"חיבור\"",
        "הקובץ budget_v2.xlsx נמחק", "גרסה 2.1.0 של macOS 27 זמינה", "ראו https://pier.example/a?id=7 לפרטים",
        "دفعنا 3,475.60 دولار للإصلاح", "وصل التنزيل إلى 64% من 8.3 GB", "افتح Bluetooth ثم اختر الجهاز", "نلتقي في 27/09/2026 الساعة 18:15",
        "به help@lantern.example بنویسید", "دانلود به 64% از 8.3 GB رسید"]

    static func typedOrder() {
        for sentence in sentences {
            let seen = shown(sentence)
            precondition(ScreenOrder.readsRightToLeft(seen), "Runs to the left: \(sentence)")
            let typed = String(ScreenOrder.typed(seen, rightToLeft: true).map(\.character))
            precondition(typed == sentence, "Typed \(sentence), got \(typed)")
        }
        for sentence in ["Open הגדרות and press OK", "The word שלום means peace.", "Send it to דנה by 18:00", "File חשבונית.pdf was sent", "No Hebrew here, 5 (five) times"] {
            let seen = shown(sentence)
            precondition(!ScreenOrder.readsRightToLeft(seen), sentence)
            precondition(String(ScreenOrder.typed(seen, rightToLeft: false).map(\.character)) == sentence, sentence)
        }
    }

    static func direction() {
        // "Settings: הגדרות" can be either. The lines around it decide.
        let seen = shown("Settings הגדרות", rightToLeft: false)
        precondition(ScreenOrder.readsRightToLeft(seen, around: true) && !ScreenOrder.readsRightToLeft(seen, around: false))
        precondition(!ScreenOrder.readsRightToLeft(Array("12:30")) && !ScreenOrder.readsRightToLeft([]))
    }

    // MARK: Lines

    /// A line as the model reports it: characters from left to right, 10 wide.
    static func seen(_ text: String, x: Double, sure: Double = 0.99, rightToLeft: Bool? = nil) -> [SeenCharacter] {
        shown(text, rightToLeft: rightToLeft).enumerated().map { SeenCharacter(text: String($1), minX: x + Double($0) * 10, maxX: x + Double($0) * 10 + 10, sure: sure) }
    }

    static func charactersBecomeLines() {
        let box = CGRect(x: 100, y: 40, width: 400, height: 20)
        let line = WideReader.textLine(seen("שלחתי את report.pdf אתמול", x: 100), in: box, around: nil)!
        precondition(line.string == "שלחתי את report.pdf אתמול" && line.rightToLeft && line.words.count == 4)
        precondition(line.words[0].box.maxX == 350 && line.words[3].box.minX == 100, "The first word stands at the right")
        precondition(!line.words[2].rightToLeft && line.words[1].rightToLeft)
        // Persian words hold a joiner nobody sees. It stays between its letters.
        let joined = "می\u{200C}رود", reversed = Array(Array(joined.unicodeScalars).reversed())
        let persian = WideReader.textLine(reversed.enumerated().map { SeenCharacter(text: String($1), minX: Double($0) * 10, maxX: Double($0) * 10 + 10, sure: 1) }, in: box, around: nil)!
        precondition(Array(persian.string.unicodeScalars) == Array(joined.unicodeScalars), "The joiner moved")
        // Letters by shape become the letters one types.
        let shapes = WideReader.textLine([SeenCharacter(text: "\u{FEE1}", minX: 0, maxX: 10, sure: 1), SeenCharacter(text: "\u{FEE7}", minX: 10, maxX: 20, sure: 1)], in: box, around: nil)!
        precondition(shapes.string == "نم", shapes.string)
        // Marks stay with their letter.
        let tamil = WideReader.textLine("கோப்பு".unicodeScalars.enumerated().map { SeenCharacter(text: String($1), minX: Double($0) * 10, maxX: Double($0) * 10 + 10, sure: 1) }, in: box, around: nil)!
        precondition(tamil.string == "கோப்பு" && !tamil.rightToLeft)
        precondition(WideReader.textLine(seen("שלום", x: 0, sure: 0.3), in: box, around: nil) == nil, "A wild guess is no text")
        precondition(WideReader.textLine([], in: box, around: nil) == nil)
    }

    static func nonsenseIsNoticed() {
        for text in ["To TpÉvo KaluoTEpEi Éva TÉTapto\nMnopl va araEw aUTó To MEyElOS;", "Валан ті Валіто білла оти порта\nKantolos adnos to deç", "aa Sına Firefox a nin\nPrivacy by INI Settings bu Yn\nu report_final.pdf apn\nAndroid 15\nMeting i'nn DIa nIxn DU\nwww.harbour-example.co.il nx pIan\ncrew@pier.example bx in 'nnbu\nLinux b п N beta по", "دفعنا دولار", "पप्वेन पाज भावाता"] {
            precondition(Plausibility.isDoubtful(text), "Not noticed: \(text)")
        }
        for text in ["Show previews when the screen is locked", "Die Änderungen wurden gespeichert", "Настройки успешно сохранены на компьютере", "The iPhone 15 and the MacBook are on the table near the window",
                     "let items = values.filter { $0 != nil }\nfunc area(of size: CGSize) -> CGFloat { return result }", "設定を保存しました", "12:30", ""] {
            precondition(!Plausibility.isDoubtful(text), "Needlessly doubted: \(text)")
        }
    }

    // MARK: Two readers

    static func line(_ text: String, _ x: CGFloat, _ y: CGFloat) -> TextLine {
        var pieces = [(text: String, box: CGRect)](), at = x
        for word in text.split(separator: " ") {
            pieces.append((String(word), CGRect(x: at, y: y, width: CGFloat(word.count) * 10, height: 20)))
            at += CGFloat(word.count + 1) * 10
        }
        return TextLine(text, pieces: pieces)
    }

    static func found(_ x: CGFloat, _ y: CGFloat, _ letters: Int) -> FoundLine {
        let box = CGRect(x: x, y: y, width: CGFloat(letters) * 10, height: 20)
        return FoundLine(box: box, words: [box], onDark: false, strokes: letters, ground: 0.6)
    }

    static func theBetterReaderWins() async {
        let pixels = GrayPixels(PageBuffer(100)!, 10, 10)
        // Apple's reader has the English line and left the Hebrew one out.
        let english = ["The monthly report for the harbour office is ready", "Please read it before the meeting on Tuesday", "The numbers for March are still missing"]
        let page = TextPage(lines: english.enumerated().map { line($1, 20, 20 + CGFloat($0) * 40) })
        let read = english.enumerated().map { found(20, 20 + CGFloat($0) * 40, $1.count) }, lines = read + [found(200, 140, 19)]
        var asked = [[CGRect]]()
        let better = await WideReader.improve(page, lines, pixels) { _, boxes, probe in
            asked.append(Array(boxes.prefix(probe)))
            return WideReader.read(boxes, probe: probe) { $0.map { $0.minY > 130 ? seen("הרכבת לחיפה מתעכבת", x: 200) : seen("The monthly rep0rt", x: 20) } }
        } ?? page
        precondition(asked == [[lines[3].box]], "Only the line that was missing is asked for first, not \(asked)")
        precondition(better.string() == (english + ["הרכבת לחיפה מתעכבת"]).joined(separator: "\n"), better.string())
        // Nothing is asked when everything was read, and a page in English costs nothing.
        _ = await WideReader.improve(page, read, pixels) { _, _, _ in preconditionFailure("Asked without need") }
        // Greek that came back as odd Latin is replaced as a whole.
        let nonsense = TextPage(lines: [line("To TpÉvo KaluoTEpEi Éva", 20, 20), line("aUTó To MEyElOS araEw", 20, 60)])
        let greek = await WideReader.improve(nonsense, [found(20, 20, 23), found(20, 60, 21)], pixels) { _, boxes, probe in
            WideReader.read(boxes, probe: probe) { $0.map { $0.minY < 40 ? seen("Το τρένο καθυστερεί", x: 20) : seen("αυτό το μέγεθος", x: 20) } }
        }
        precondition(greek?.string() == "Το τρένο καθυστερεί\nαυτό το μέγεθος", greek?.string() ?? "unchanged")
        // Where both can read, Apple's reader keeps its lines. The probe then ends the work.
        var looked = 0
        let odd = TextPage(lines: [line("aBc dEf gHi", 20, 20), line("jKl mNo pQr", 20, 60), line("sTu vWx yZa", 20, 100)])
        let kept = await WideReader.improve(odd, (0..<3).map { found(20, 20 + CGFloat($0) * 40, 11) }, pixels) { _, boxes, probe in
            WideReader.read(boxes, probe: probe) { looked += $0.count; return $0.map { _ in seen("abc def ghi", x: 20) } }
        }
        precondition(kept == nil && looked == 2, "Two lines are enough to see that nothing is missing: \(looked)")
        // The model doesn't know Chinese and answers with something else.
        precondition(!WideReader.wins(line("ກຂຄ ງຈ", 0, 0), over: "设置已成功保存") && WideReader.wins(line("ກຂຄ ງຈ", 0, 0), over: ""))
        // Icons and photos never load it. A single short word does.
        let icon = FoundLine(box: CGRect(x: 20, y: 200, width: 40, height: 24), words: [CGRect(x: 20, y: 200, width: 40, height: 24)], onDark: false, strokes: 3, ground: 0.5)
        _ = await WideReader.improve(page, read + [icon], pixels) { _, _, _ in preconditionFailure("Asked for an icon") }
        let short = await WideReader.improve(TextPage(), [icon], pixels) { _, boxes, _ in boxes.map { _ in seen("כן", x: 20) } }
        precondition(short?.string() == "כן")
        // Beside Hebrew an icon is looked at too, but it is no Greek letter.
        let mixed = await WideReader.improve(page, lines + [icon], pixels) { _, boxes, _ in boxes.map { $0.minY == 200 ? seen("ΞΘ", x: 20) : $0.minY > 130 ? seen("הרכבת לחיפה מתעכבת", x: 200) : seen("The monthly rep0rt", x: 20) } }!
        precondition(!mixed.string().contains("Ξ") && mixed.string().contains("הרכבת"), mixed.string())
        // Without the model the page stays as it was.
        let same = await WideReader.improve(page, lines, pixels) { _, _, _ in nil }
        precondition(same == nil)
        // On a page in Hebrew the price is taken from the same reader.
        let prices = TextPage(lines: [line("N420.00", 20, 20)])
        let sheet = await WideReader.improve(prices, [found(20, 20, 7), found(200, 20, 12), found(20, 60, 19)], pixels) { _, boxes, _ in
            boxes.map { $0.minX > 100 ? seen("חשבונית מרץ", x: 200) : $0.minY < 40 ? seen("₪420.00", x: 20) : seen("הרכבת לחיפה מתעכבת", x: 20) }
        }
        precondition(sheet?.string().contains("₪420.00") == true && sheet?.string().contains("N4") == false, sheet?.string() ?? "unchanged")
        // Hebrew beside two English words, in print too tight to be split into words.
        let tight = FoundLine(box: CGRect(x: 20, y: 20, width: 300, height: 20), words: [CGRect(x: 20, y: 20, width: 300, height: 20)], onDark: false, strokes: 16, ground: 0.5)
        precondition(WideReader.doubtful(TextPage(lines: [line("Android 15", 20, 20)]), [tight]).count == 1)
        precondition(WideReader.doubtful(TextPage(lines: [line("Android 15 is here, try it now", 20, 20)]), [tight]).isEmpty)
        // A long line counts as read even where only a part of it is looked at.
        let long = TextPage(lines: [line("~/Library/Logs/*.log | grep -v today", 20, 20), line("SELECT * FROM orders WHERE id <= 42;", 20, 60)])
        let pieces = [found(20, 20, 22), found(250, 20, 13), found(20, 60, 36), found(20, 100, 17)]
        let code = await WideReader.improve(long, pieces, pixels) { _, boxes, _ in boxes.map { $0.minY > 90 ? seen("rgba(12, 200, 255)", x: 20) : seen("grep today", x: $0.minX) } }
        precondition(code?.string() == long.string() + "\nrgba(12, 200, 255)" && code?.isForeign == false, code?.string() ?? "unchanged")
        // Where most is unread, every line is sent, also those Apple's reader made something up for.
        let half = TextPage(lines: [line("Blender 7x17 10", 20, 20)])
        let all = await WideReader.improve(half, [found(20, 20, 24), found(20, 60, 19), found(20, 100, 19)], pixels) { _, boxes, probe in
            precondition(boxes.count == 3 && probe == 3, "\(boxes.count) lines, \(probe) first")
            return boxes.map { $0.minY < 40 ? seen("התקנתי את Blender", x: 20) : seen("הרכבת לחיפה מתעכבת", x: 20) }
        }
        precondition(all?.lines.first?.string == "התקנתי את Blender" && all?.lines.count == 3, all?.string() ?? "unchanged")
    }

    static func smallPrintGetsASecondLook() async {
        let pixels = GrayPixels(PageBuffer(100)!, 10, 10)
        func small(_ y: CGFloat, _ letters: Int) -> FoundLine {
            let box = CGRect(x: 20, y: y, width: CGFloat(letters) * 10, height: 10)
            return FoundLine(box: box, words: [box], onDark: false, strokes: letters, ground: 0.6)
        }
        var page = TextPage(lines: [line("The doctor asked mento come Dack soon", 20, 20), line("total = items[0]", 20, 60)])
        page.lines[0].wraps = true
        precondition(WideReader.deservesSecondLook(page, [small(20, 37), small(60, 16)]))
        precondition(!WideReader.deservesSecondLook(page, [found(20, 20, 37), found(20, 60, 16)]), "English of a normal size never loads the model")
        precondition(WideReader.deservesSecondLook(TextPage(lines: [line("Değişiklikler kaydedildi ve toplantı salı gününe ertelendi", 20, 20)]), [found(20, 20, 50)]))
        precondition(!WideReader.deservesSecondLook(TextPage(lines: [line("设置已成功保存", 20, 20)]), [small(20, 20)]))
        let better = await WideReader.refine(page, [small(20, 37), small(60, 16)], pixels) { _, boxes, _ in
            boxes.map { $0.minY < 40 ? seen("The doctor asked me to come back soon", x: 20) : seen("total items 0", x: 20) }
        }
        precondition(better?.lines[0].string == "The doctor asked me to come back soon" && better?.lines[0].wraps == true, better?.string() ?? "unchanged")
        precondition(better?.lines[1].string == "total = items[0]", "Signs in code are not lost")
        precondition(!WideReader.isCorrection("Bluetooth öfnen", of: "Bluetooth öffnen") && !WideReader.isCorrection("3.475,60 ره", of: "3.475,60 ₺"))
        precondition(WideReader.isCorrection("budget_v2.xlsx silindi", of: "budget_v2.xisx silindi"))
        // A few stray letters of another alphabet are no line.
        let page2 = TextPage(lines: [line("aBc dEf gHi", 20, 20), line("jKl mNo pQr", 20, 60)])
        let clean = await WideReader.improve(page2, [found(20, 20, 24), found(20, 60, 11)], pixels) { _, boxes, _ in
            boxes.map { $0.minY < 40 ? seen("הרכבת לחיפה מתעכבת ברבע שעה", x: 20) : seen("จจจ", x: 20) }
        }
        precondition(clean?.string().contains("จ") == false && clean?.string().contains("הרכבת") == true, clean?.string() ?? "unchanged")
    }

    // MARK: Pages

    static func hebrew(_ text: String, right: CGFloat, y: CGFloat, height: CGFloat = 20) -> TextLine {
        let box = CGRect(x: right - CGFloat(text.count) * 10, y: y, width: CGFloat(text.count) * 10, height: height)
        return WideReader.textLine(seen(text, x: box.minX), in: box, around: true)!
    }

    static func rightToLeftPages() {
        // Two columns. The right one comes first.
        var columns = TextPage(lines: [hebrew("טור שמאלי ראשון", right: 300, y: 20), hebrew("טור ימני ראשון", right: 700, y: 20),
                                       hebrew("טור שמאלי שני כאן", right: 300, y: 50), hebrew("טור ימני שני כאן", right: 700, y: 50)])
        for index in columns.lines.indices { columns.lines[index].wraps = false }
        columns.arrange()
        let text = columns.string().replacingOccurrences(of: "\t", with: "\n").replacingOccurrences(of: "\n", with: "|")
        precondition(text == "טור ימני ראשון|טור ימני שני כאן|טור שמאלי ראשון|טור שמאלי שני כאן" || columns.table != nil, text)
        // A table is read row by row, each from the right.
        let rows = [["לקוח", "מספר", "סכום"], ["אורן לוי", "1042", "₪420.00"], ["דנה פרץ", "1045", "₪96.90"]]
        var page = TextPage(lines: rows.enumerated().flatMap { r, row in row.enumerated().map { c, cell in hebrew(cell, right: 700 - CGFloat(c) * 200, y: 20 + CGFloat(r) * 50) } }.reversed())
        page.arrange()
        precondition(page.tableText == "לקוח\tמספר\tסכום\nאורן לוי\t1042\t₪420.00\nדנה פרץ\t1045\t₪96.90", page.tableText ?? "no table")
        precondition(page.string() == page.tableText)
        // Also with a heading above it and buttons below.
        page.lines += [hebrew("חשבוניות לחודש מרץ", right: 700, y: -40, height: 26), hebrew("שלח תזכורת", right: 700, y: 220), hebrew("שאלות? כתבו לנו אל billing@pier.example בכל שעה", right: 700, y: 280)]
        page.arrange()
        precondition(page.tableText?.hasPrefix("לקוח\tמספר\tסכום\nאורן לוי\t1042\t₪420.00") == true, page.tableText ?? "no table")
        precondition(page.lines.first?.string == "חשבוניות לחודש מרץ" && page.lines.last?.string.hasPrefix("שאלות") == true, page.string())
        // The time of a message stays with it, though all times stand on the left.
        var chat = TextPage(lines: [("מתי אתם מגיעים?", 700, 20), ("10:02", 200, 50), ("יוצאים עכשיו, נהיה אצלכם", 700, 180), ("11:03", 200, 210), ("מעולה, תודה", 700, 340), ("12:04", 200, 370)].map { hebrew($0.0, right: $0.1, y: $0.2) }.reversed())
        chat.arrange()
        precondition(chat.string() == "מתי אתם מגיעים?\n10:02\nיוצאים עכשיו, נהיה אצלכם\n11:03\nמעולה, תודה\n12:04", chat.string())
        // A paragraph goes on where the next word had no room.
        var paragraph = TextPage(lines: [hebrew("הגשם פסק והילדים יצאו", right: 700, y: 20), hebrew("לחצר לשחק עד הערב כולם", right: 700, y: 48), hebrew("ואז חזרו.", right: 700, y: 76), hebrew("פסקה חדשה.", right: 700, y: 180)])
        paragraph.arrange()
        precondition(paragraph.string() == "הגשם פסק והילדים יצאו לחצר לשחק עד הערב כולם ואז חזרו.\nפסקה חדשה.", paragraph.string())
        // Lines of their own stay apart, however alike they are in length.
        var list = TextPage(lines: [hebrew("הרכבת לחיפה מתעכבת ברבע", right: 700, y: 20), hebrew("שמנו את המזוודות", right: 700, y: 48), hebrew("מישהו השאיר אור דולק", right: 700, y: 76)])
        list.arrange()
        precondition(list.string().split(separator: "\n").count == 3, list.string())
        // Selecting starts at the right. Double-click takes a word.
        let first = paragraph.lines[0].box
        let start = paragraph.position(at: CGPoint(x: first.maxX + 3, y: first.midY)), end = paragraph.position(at: CGPoint(x: first.maxX - 80, y: first.midY))
        precondition(start.offset == 0 && paragraph.string(in: start..<end) == "הגשם פסק", paragraph.string(in: start..<end))
        precondition(paragraph.string(in: paragraph.word(at: CGPoint(x: first.maxX - 65, y: first.midY))) == "פסק")
        let rects = paragraph.rects(for: start..<end)
        precondition(rects.count == 1 && rects[0].maxX == first.maxX && abs(rects[0].width - 80) < 12, "\(rects)")
        // Addresses and phone numbers are found in Hebrew text too.
        let contact = TextPage(lines: [hebrew("כתבו אל dana@pier.example או 050-555-0123", right: 700, y: 20)])
        precondition(contact.rects(of: .email).count == 1 && contact.rects(of: .phone).count == 1)
        precondition(contact.hiding(contact.rects(of: .email)).string() == "כתבו אל או 050-555-0123")
    }

    static func iconsAreNoLetters() {
        // A square beside a label, read as a zero.
        let label = CGRect(x: 20, y: 10, width: 50, height: 18), icon = CGRect(x: 80, y: 10, width: 18, height: 18)
        let line = FoundLine(box: label.union(icon), words: [label, icon], onDark: false, strokes: 7, ground: 0.6)
        let text = seen("הגדרה", x: 20) + [SeenCharacter(text: " ", minX: 72, maxX: 78, sure: 1), SeenCharacter(text: "0", minX: 80, maxX: 98, sure: 1)]
        precondition(WideReader.textLine(WideReader.withoutIcons(text, in: line), in: line.box, around: true)!.string == "הגדרה")
        // A real number stays.
        let number = FoundLine(box: line.box, words: [label, CGRect(x: 80, y: 10, width: 9, height: 16)], onDark: false, strokes: 7, ground: 0.6)
        let counted = seen("הגדרה", x: 20) + [SeenCharacter(text: " ", minX: 72, maxX: 78, sure: 1), SeenCharacter(text: "5", minX: 80, maxX: 89, sure: 1)]
        precondition(WideReader.textLine(WideReader.withoutIcons(counted, in: number), in: line.box, around: true)!.string == "5 הגדרה")
        let bold = FoundLine(box: line.box, words: [label, CGRect(x: 80, y: 10, width: 14, height: 18)], onDark: false, strokes: 7, ground: 0.6)
        precondition(WideReader.withoutIcons(counted, in: bold) == counted, "A bold number is no icon")
    }

    /// Headings on a Retina screen are 40 to 100 pixels high.
    static func findsLargeType() {
        for size in [14, 37, 48, 64, 96] as [CGFloat] {
            for weight in [NSFont.Weight.regular, .bold] {
                let context = CanvasPainter.context(CGSize(width: 1200, height: 400))!
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: 1200, height: 400))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                ("שעות המעבורת" as NSString).draw(at: CGPoint(x: 60, y: 220), withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor.black])
                ("שורה רגילה בגודל רגיל" as NSString).draw(at: CGPoint(x: 60, y: 60), withAttributes: [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.black])
                NSGraphicsContext.restoreGraphicsState()
                let pixels = GrayPixels(context.makeImage()!)!, lines = pixels.lines(pixels.withLargeType(pixels.textBoxes()))
                precondition(lines.count == 2 && lines.allSatisfy(\.looksWritten), "\(size) px \(weight == .bold ? "bold" : ""): \(lines.map { "\($0.box) strokes \($0.strokes) ground \($0.ground)" })")
                precondition(lines[0].box.width > size * 5 && lines[0].box.height < size * 1.3, "\(size) px: \(lines[0].box)")
            }
        }
    }

    static func findsLinesAndWords() {
        let context = CanvasPainter.context(CGSize(width: 700, height: 300))!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 700, height: 300))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, text) in ["התקנתי את Blender על המחשב", "1044 1045 1046"].enumerated() {
            (text as NSString).draw(at: CGPoint(x: 60, y: 220 - index * 70), withAttributes: [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.black])
        }
        // A button: its outline must not become part of its text.
        NSBezierPath(roundedRect: NSRect(x: 60, y: 40, width: 200, height: 56), xRadius: 12, yRadius: 12).stroke()
        ("ביטול" as NSString).draw(at: CGPoint(x: 130, y: 52), withAttributes: [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        let pixels = GrayPixels(context.makeImage()!)!, lines = pixels.lines(pixels.textBoxes())
        precondition(lines.count == 3, "Found \(lines.count) lines: \(lines.map(\.box))")
        precondition(lines[0].words.count == 5 && lines[1].words.count == 3 && lines[2].words.count == 1, "\(lines.map(\.words.count))")
        precondition(lines[2].box.height < 34 && lines[2].box.width < 90, "The outline stuck to the text: \(lines[2].box)")
    }
}
