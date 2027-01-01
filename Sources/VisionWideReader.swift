import Carbon.HIToolbox
import Foundation
import NaturalLanguage

/// One character on a line, in the order seen from left to right.
struct SeenCharacter: Codable, Equatable {
    var text: String
    /// Where it stands, in picture pixels.
    var minX: Double
    var maxX: Double
    /// 0 to 1.
    var sure: Double
}

/// Fills in what Apple's reader cannot read: Hebrew, Greek, Persian, Bengali,
/// Tamil and other alphabets. A model for many languages reads those lines, and
/// for each line the reader that knows its alphabet wins. Nobody picks a language.
enum WideReader {
    /// Whether some text needed the model since the app was started.
    static var wasNeeded = false

    /// Somebody who types Hebrew or Greek most likely also snips it. Main thread
    /// only, like everything about keyboards.
    static let hasKeyboard: Bool = {
        let keyboard = [kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String] as CFDictionary
        let sources = TISCreateInputSourceList(keyboard, false)?.takeRetainedValue() as? [TISInputSource] ?? []
        return sources.contains { source in
            guard let languages = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else { return false }
            let first = (Unmanaged<CFArray>.fromOpaque(languages).takeUnretainedValue() as? [String])?.first ?? "en"
            return ["he", "yi", "el", "ar", "fa", "ur", "hi", "mr", "ne", "th", "bn", "ta", "te", "kn", "ml", "km", "my", "am", "tr"].contains { first.hasPrefix($0) }
        }
    }()

    /// Reads lines of a picture. Nil when it is not available. The first `probe`
    /// lines are read first, and the rest only if they turn out to need it.
    typealias Ask = (_ pixels: GrayPixels, _ lines: [CGRect], _ probe: Int) async -> [[SeenCharacter]]?

    /// In the helper: looks at a few lines first. If they hold nothing Apple's
    /// reader would miss, the rest are left alone.
    static func read(_ lines: [CGRect], probe: Int, with model: ([CGRect]) -> [[SeenCharacter]]?) -> [[SeenCharacter]]? {
        guard let first = model(Array(lines.prefix(probe))) else { return nil }
        let isNeeded = first.contains { line in
            let letters = line.filter { $0.sure > 0.5 }.flatMap { $0.text.unicodeScalars.compactMap(Alphabet.init) }
            return letters.filter { isForeign([$0]) }.count * 5 > letters.count
        }
        guard lines.count > probe else { return first }
        // All of them together, because the model tells letters that look alike
        // in two alphabets by what else is on the page.
        return isNeeded ? model(lines) : first + lines.dropFirst(probe).map { _ in [] }
    }

    /// Nil when nothing changes.
    static func improve(_ page: TextPage, _ lines: [FoundLine], _ pixels: GrayPixels, ask: Ask) async -> TextPage? {
        let doubtful = doubtful(page, lines)
        guard !doubtful.isEmpty else { return nil }
        // Long lines tell the alphabet best.
        var order = doubtful.sorted { ($0.looksWritten ? 1 : 0, $0.box.width) > ($1.looksWritten ? 1 : 0, $1.box.width) }
        // Apple's reader makes up something like "7x17" for a Hebrew word beside
        // an English one. So if there is Hebrew, the other lines are read too.
        if isForeign(page, lines) || lines.count <= 40 {
            order += lines.filter { line in mayBeText(line) && !doubtful.contains { $0.box == line.box } }
        }
        // Where most is missing, asking in two steps only takes longer.
        let isUnread = order.filter { $0.looksWritten && spoken(page, $0).isEmpty }.count * 2 > order.count
        guard let read = await ask(pixels, order.map(\.box), isUnread ? order.count : min(doubtful.count, 2)), read.count == order.count else { return nil }
        var won = [(line: FoundLine, seen: [SeenCharacter], text: TextLine)](), alphabets = Set<Alphabet>()
        let isChinese = hasChinese(page.string())
        let texts = zip(order, read).map { line, seen in textLine(withoutIcons(seen, in: line), in: line.box, around: nil, isStrict: isChinese) }
        // On a page in Hebrew, a price without a Hebrew letter belongs to it too.
        let isAllForeign = texts.filter { $0.map { isForeign($0.string) } == true }.count * 3 >= texts.count
        // A few letters of an alphabet that is nowhere else on the page are a smudge.
        let counts = texts.reduce(into: [Alphabet: Int]()) { counts, text in
            text?.string.unicodeScalars.compactMap(Alphabet.init).forEach { counts[$0, default: 0] += 1 }
        }
        func isSmudge(_ text: String) -> Bool {
            let own = Alphabet.all(in: text)
            return !own.isEmpty && own.allSatisfy { counts[$0]! < 5 } && counts.values.contains { $0 > 20 }
        }
        for ((line, seen), text) in zip(zip(order, read), texts) {
            guard let text, !isSmudge(text.string), wins(text, over: spoken(page, line)) || isAllForeign && !hasChinese(spoken(page, line)) else { continue }
            if line.looksWritten { alphabets.formUnion(Alphabet.all(in: text.string)) }
            else {
                // An icon can pass for a letter. Small words count when the page has more of their kind.
                let own = Alphabet.all(in: text.string)
                guard text.string.count > 1, sureness(seen) > 0.85, isAllForeign || !own.isEmpty, alphabets.isEmpty || own.isSubset(of: alphabets) else { continue }
            }
            won.append((line, seen, text))
        }
        guard !won.isEmpty else { return nil }
        // How the other lines run settles the ones that could be read both ways.
        if won.filter({ $0.text.rightToLeft }).count * 2 > won.count {
            for index in won.indices {
                if let text = textLine(withoutIcons(won[index].seen, in: won[index].line), in: won[index].line.box, around: true) { won[index].text = text }
            }
        }
        var result = page.hiding(won.map(\.line.box))
        result.lines += won.map(\.text)
        // A missing line in English goes where it belongs. Nothing else moves.
        result.isForeign = won.contains { isForeign($0.text.string) }
        if result.isForeign { result.arrange() } else { result.putInOrder() }
        return result
    }

    // MARK: A second look

    /// Whether the model does clearly better than Apple's reader in an alphabet
    /// both know: in small print, where it gets 98 lines of 100 right instead of
    /// 50 to 90, and in Turkish.
    static func deservesSecondLook(_ page: TextPage, _ lines: [FoundLine]) -> Bool {
        let said = page.string(), heights = lines.filter(\.looksWritten).map(\.box.height).sorted()
        guard !heights.isEmpty, !hasChinese(said), said.contains(where: \.isLetter) else { return false }
        return heights[heights.count * 3 / 4] <= 11.5 || NLLanguageRecognizer.dominantLanguage(for: said) == .turkish
    }

    /// Corrects lines where they stand. Paragraphs, tables and order stay as they are.
    static func refine(_ page: TextPage, _ lines: [FoundLine], _ pixels: GrayPixels, ask: Ask) async -> TextPage? {
        let order = lines.filter(mayBeText)
        guard !order.isEmpty, let read = await ask(pixels, order.map(\.box), order.count), read.count == order.count else { return nil }
        var result = page, isChanged = false
        for (index, old) in page.lines.enumerated() where !old.isCode {
            let room = old.box.insetBy(dx: -old.box.height * 0.4, dy: 0)
            var seen = [SeenCharacter]()
            for (line, characters) in zip(order, read) {
                let shared = min(line.box.maxY, old.box.maxY) - max(line.box.minY, old.box.minY)
                guard shared > min(line.box.height, old.box.height) * 0.5 else { continue }
                seen += characters.filter { one in
                    let middle = CGFloat(one.minX + one.maxX) / 2
                    return middle >= room.minX && middle <= room.maxX
                }
            }
            seen.sort { $0.minX < $1.minX }
            guard let text = textLine(seen, in: old.box, around: old.rightToLeft, isStrict: true), isCorrection(text.string, of: old.string) else { continue }
            result.lines[index] = text
            result.lines[index].wraps = old.wraps
            isChanged = true
        }
        return isChanged ? result : nil
    }

    /// Signs are what the model loses most easily, and "ff" in some fonts.
    static func isCorrection(_ new: String, of old: String) -> Bool {
        guard new != old, Alphabet.all(in: new) == Alphabet.all(in: old) else { return false }
        func letters(_ text: String) -> Int { text.filter { !$0.isWhitespace }.count }
        func joined(_ text: String) -> String {
            text.replacingOccurrences(of: "f+[il]?", with: "f", options: .regularExpression).replacingOccurrences(of: " ", with: "")
        }
        func signs(_ text: String) -> [Character: Int] {
            text.reduce(into: [:]) { counts, c in if c.isSymbol || "{}[]()*\\#@/_%&\"".contains(c) { counts[c, default: 0] += 1 } }
        }
        let had = signs(old), has = signs(new)
        return letters(new) * 10 >= letters(old) * 9 && joined(new) != joined(old) && had.allSatisfy { has[$0.key, default: 0] >= $0.value }
    }

    /// Lines Apple's reader left out or read only in part, and all of them if
    /// what it said makes no sense. None if they are only icons or bits of photos.
    static func doubtful(_ page: TextPage, _ lines: [FoundLine]) -> [FoundLine] {
        let all = Plausibility.isDoubtful(page.string())
        let result = lines.filter { line in
            guard mayBeText(line) else { return false }
            if all { return true }
            let parts = page.lines.flatMap { $0.words.map(\.box) }.filter { word in
                min(word.maxY, line.box.maxY) - max(word.minY, line.box.minY) > min(word.height, line.box.height) * 0.4
            }
            // Count what nothing was read from. A gap or a dot is no word.
            let missed = line.words.reduce(CGFloat(0)) { sum, word in
                let inside = parts.filter { $0.maxX > word.minX && $0.minX < word.maxX }.sorted { $0.minX < $1.minX }
                let covered = inside.reduce(0) { $0 + min($1.maxX, word.maxX) - max($1.minX, word.minX) }
                if covered < word.width * 0.3 { return word.width > line.box.height * 0.5 ? sum + word.width : sum }
                // Tight print is not split into words, so a stretch in it can be missing.
                var reach = word.minX, hole: CGFloat = 0
                for part in inside {
                    hole = max(hole, part.minX - reach)
                    reach = max(reach, part.maxX)
                }
                hole = max(hole, word.maxX - reach)
                return hole > line.box.height * 2 ? sum + hole : sum
            }
            return missed > max(line.box.height * 1.2, line.box.width * 0.15)
        }
        // A snip of a single short word is still a word.
        let isShortSnip = page.lines.isEmpty && lines.count < 4
        return all || isShortSnip || result.contains(where: \.looksWritten) ? result : []
    }

    private static func mayBeText(_ line: FoundLine) -> Bool {
        line.looksWritten || line.strokes > 1 && line.ground > 0.3 && line.box.width > line.box.height * 1.2
    }

    /// Whether so much is missing or odd that trying again with Apple's reader
    /// would only add more of it.
    static func isForeign(_ page: TextPage, _ lines: [FoundLine]) -> Bool {
        let doubtful = doubtful(page, lines)
        guard doubtful.contains(where: \.looksWritten) else { return false }
        // Numbers look alike in every language and say nothing.
        let worded = lines.filter { line in
            let said = spoken(page, line)
            return said.isEmpty || said.contains { $0.isLetter }
        }
        return doubtful.count * 4 >= worded.count
    }

    /// What Apple's reader said in this line.
    private static func spoken(_ page: TextPage, _ line: FoundLine) -> String {
        page.lines.flatMap { other in other.words.filter { word in
            word.box.midX > line.box.minX && word.box.midX < line.box.maxX
                && min(word.box.maxY, line.box.maxY) - max(word.box.minY, line.box.minY) > min(word.box.height, line.box.height) * 0.5
        }.map { other.text($0.range) } }.joined(separator: " ")
    }

    static func wins(_ line: TextLine, over apple: String) -> Bool {
        let alphabets = Alphabet.all(in: line.string)
        if hasChinese(apple) { return false }
        return isForeign(line.string) || apple.isEmpty && !alphabets.isEmpty && line.string.count > 1
    }

    private static func isForeign(_ alphabets: Set<Alphabet>) -> Bool {
        !alphabets.isDisjoint(with: Alphabet.betterInModel) || !alphabets.subtracting(Alphabet.apple).isEmpty
    }

    /// One sign that looks like a letter of another alphabet, such as "₺", does
    /// not make a line foreign.
    private static func isForeign(_ text: String) -> Bool {
        let letters = text.unicodeScalars.compactMap(Alphabet.init)
        return letters.filter { isForeign([$0]) }.count * 4 > letters.count
    }

    /// The model has never seen Chinese, Japanese or Korean, and guesses.
    private static func hasChinese(_ text: String) -> Bool {
        text.unicodeScalars.filter { [.chinese, .korean].contains(Alphabet($0)) }.count > 1
    }

    // MARK: From characters to a line

    /// An icon beside a label is read as "0" or ")". No such character is as wide
    /// as it is high. A bold "3" comes close.
    static func withoutIcons(_ seen: [SeenCharacter], in line: FoundLine) -> [SeenCharacter] {
        let shown = seen.filter { $0.text != " " }
        guard line.words.count > 1, shown.count > 2 else { return seen }
        func isIcon(_ one: SeenCharacter) -> Bool {
            // All ink beyond the letter next to it. A thin outline leaves only its sides.
            let isFirst = one == shown.first!, next = isFirst ? shown[1] : shown[shown.count - 2]
            let parts = line.words.filter { isFirst ? $0.maxX < next.minX + 2 : $0.minX > next.maxX - 2 }
            let others = line.words.filter { !parts.contains($0) }, ink = parts.reduce(CGRect.null) { $0.union($1) }
            guard !ink.isNull, !others.isEmpty, ink.height > line.box.height * 0.55 else { return false }
            let usual = others.map(\.height).sorted()[others.count / 2]
            guard ink.width > ink.height * 0.88 else { return ink.height > usual * 1.5 }
            if one.text.allSatisfy({ $0.isNumber || $0.isPunctuation || $0.isSymbol }) { return true }
            // "C" is a letter when it is as high as the words beside it.
            return ink.height > usual * 1.25
        }
        return [shown.first!, shown.last!].filter(isIcon).reduce(seen) { rest, icon in rest.filter { $0 != icon } }
    }

    private static func sureness(_ seen: [SeenCharacter]) -> Double {
        let shown = seen.filter { $0.text != " " }
        return shown.isEmpty ? 0 : shown.reduce(0) { $0 + $1.sure } / Double(shown.count)
    }

    static func textLine(_ seen: [SeenCharacter], in box: CGRect, around: Bool?, isStrict: Bool = false) -> TextLine? {
        // Marks belong to the letter before them and move together with it.
        var letters = [(character: Character, minX: CGFloat, maxX: CGFloat, sure: Double)]()
        for one in seen {
            let text = one.text.withPlainArabic
            if let last = letters.last, !text.isJoiner, !String(last.character).isJoiner, (String(last.character) + text).count == 1 {
                letters[letters.count - 1] = (Character(String(last.character) + text), last.minX, max(last.maxX, one.maxX), last.sure)
            } else { for character in text { letters.append((character, one.minX, one.maxX, one.sure)) } }
        }
        // Chinese, which it can't read, stays below 0.96. Real lines hardly do.
        guard sureness(seen) > (isStrict ? 0.96 : 0.8) else { return nil }
        let characters = letters.map(\.character), rightToLeft = ScreenOrder.readsRightToLeft(characters, around: around)
        let typed = ScreenOrder.typed(characters, rightToLeft: rightToLeft)
        var string = "", pieces = [(text: String, box: CGRect)](), word = "", place = CGRect.null
        func finish() {
            if !word.isEmpty { pieces.append((word, place)) }
            word = ""
            place = .null
        }
        for (index, character) in typed {
            if character.isWhitespace {
                finish()
                if !string.isEmpty, string.last != " " { string.append(" ") }
                continue
            }
            string.append(character)
            word.append(character)
            let letter = letters[index]
            place = place.union(CGRect(x: letter.minX, y: box.minY, width: max(1, letter.maxX - letter.minX), height: box.height))
        }
        finish()
        return TextLine(string.trimmingCharacters(in: .whitespaces), pieces: pieces, rightToLeft: rightToLeft)
    }
}

private extension String {
    /// Holds two letters together or apart without being seen.
    var isJoiner: Bool { self == "\u{200C}" || self == "\u{200D}" }

    /// The model knows Arabic letters by their shapes too. Typed text has one
    /// letter for all of its shapes.
    var withPlainArabic: String {
        unicodeScalars.contains { (0xFB1D...0xFDFF).contains($0.value) || (0xFE70...0xFEFC).contains($0.value) }
            ? precomposedStringWithCompatibilityMapping : self
    }
}
