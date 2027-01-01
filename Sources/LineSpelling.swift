/// Many letters look the same in several alphabets: "y" and "у", "o" and "ο",
/// "ي" and "ی". What stands around them tells which was meant.
enum LineSpelling {
    typealias Seen = LineReader.Seen

    static func agree(_ lines: inout [[Seen]]) {
        for index in lines.indices {
            lines[index] = lines[index].flatMap(split)
            // A misread "€" must not count as a letter of some alphabet.
            currency(&lines[index])
            oneAlphabet(&lines[index])
        }
        persian(&lines)
    }

    /// "ﬁ" is one shape, but nobody types it as one character.
    private static func split(_ seen: Seen) -> [Seen] {
        let parts: [Character: String] = ["ﬀ": "ff", "ﬁ": "fi", "ﬂ": "fl", "ﬃ": "ffi", "ﬄ": "ffl"]
        guard let letters = parts[seen.character] else { return [seen] }
        return letters.enumerated().map { Seen(character: $1, x: seen.x + $0 * 8, chance: seen.chance) }
    }

    // MARK: Latin, Cyrillic, Greek

    private enum Script { case latin, cyrillic, greek }

    private static let alike: [Character: [Script: Character]] = {
        var result = [Character: [Script: Character]]()
        // Latin, Cyrillic, Greek; a dot where there is none.
        for row in ["AАΑ", "BВΒ", "EЕΕ", "Z.Ζ", "HНΗ", "IІΙ", "KКΚ", "MМΜ", "N.Ν", "OОΟ", "PРΡ", "TТΤ", "XХΧ", "YУΥ", "CС.", "SЅ.", "JЈ.",
                    "aаα", "eе.", "oоο", "pрρ", "cс.", "yу.", "xхχ", "iіι", "jј.", "sѕ.", "v.ν", "u.υ", "tтτ", "kкκ"] {
            let letters = zip([Script.latin, .cyrillic, .greek], row).filter { $0.1 != "." }
            for (_, letter) in letters { result[letter] = Dictionary(uniqueKeysWithValues: letters.map { ($0.0, $0.1) }) }
        }
        return result
    }()

    private static func script(_ c: Character) -> Script? {
        guard c.isLetter, let value = c.unicodeScalars.first?.value else { return nil }
        switch value {
        case ..<0x250, 0x1E00..<0x1F00: return .latin
        case 0x400..<0x530: return .cyrillic
        case 0x370..<0x400, 0x1F00..<0x2000: return .greek
        default: return nil
        }
    }

    /// The script of most letters that exist in one alphabet only.
    private static func telling(_ letters: ArraySlice<Seen>) -> Script? {
        var count = [Script: Int]()
        for letter in letters where alike[letter.character] == nil { if let script = script(letter.character) { count[script, default: 0] += 1 } }
        return count.max { $0.value < $1.value }?.key
    }

    private static func words(_ line: [Seen]) -> [Range<Int>] {
        line.indices.split { line[$0].character == " " }.map { $0.first!..<($0.last! + 1) }
    }

    private static func oneAlphabet(_ line: inout [Seen]) {
        let whole = telling(line[...])
        for word in words(line) {
            guard let wanted = telling(line[word]) ?? whole else { continue }
            let foreign = word.filter { script(line[$0].character).map { $0 != wanted } ?? false }
            // Names such as "ΔT" mix on purpose, but then not all can be exchanged.
            guard foreign.allSatisfy({ alike[line[$0].character]?[wanted] != nil }) else { continue }
            for index in foreign { line[index] = line[index].spelled(alike[line[index].character]![wanted]!) }
        }
    }

    // MARK: Money

    /// The network confuses "€" with letters and has neither "₽" nor "₺". A
    /// letter alone behind an amount with cents is a currency.
    private static func currency(_ line: inout [Seen]) {
        let words = words(line), isRussian = telling(line[...]) == .cyrillic
        for (amount, sign) in zip(words, words.dropFirst()).reversed() where sign.count <= 2 && amount.count > 3 {
            let digits = line[amount].map(\.character), first = line[sign.lowerBound]
            guard ".,".contains(digits[digits.count - 3]), digits.suffix(2).allSatisfy(\.isNumber), digits.allSatisfy({ $0.isNumber || ".,".contains($0) }) else { continue }
            if line[sign].allSatisfy({ "€EeЕеΕεЄєC६၉".contains($0.character) }) {
                // Noticed twice, it is still one.
                line.replaceSubrange(sign, with: [first.spelled("€")])
            } else if sign.count == 1, isRussian && "PРpр".contains(first.character) {
                line[sign.lowerBound] = first.spelled("₽")
            } else if sign.count == 1, first.character == "Ł" {
                line[sign.lowerBound] = first.spelled("₺")
            }
        }
    }

    // MARK: Arabic and Persian

    private static func persian(_ lines: inout [[Seen]]) {
        func count(_ line: [Seen], _ letters: String) -> Int { line.reduce(0) { $0 + (letters.contains($1.character) ? 1 : 0) } }
        let votes = lines.map { (persian: count($0, "یکگچپژ"), arabic: count($0, "يكةىأإ")) }
        let isPersianPage = votes.filter { $0.persian > $0.arabic }.count > 2 * votes.filter { $0.arabic > $0.persian }.count
        for (index, vote) in votes.enumerated() where vote.arabic > 0 {
            // A few words on their own follow the lines around them.
            let isPersian = vote.persian > 0 ? vote.persian >= vote.arabic : isPersianPage && count(lines[index], "ةأإ") == 0
            let other: [Character: Character] = isPersian ? ["ي": "ی", "ك": "ک", "ى": "ی"] : ["ی": "ي", "ک": "ك"]
            for (place, letter) in lines[index].enumerated() { if let new = other[letter.character] { lines[index][place] = letter.spelled(new) } }
        }
    }
}

extension LineReader.Seen {
    fileprivate func spelled(_ character: Character) -> Self { Self(character: character, x: x, chance: chance) }
}
