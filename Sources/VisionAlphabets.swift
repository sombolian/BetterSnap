import NaturalLanguage
import VisionKit

/// Which alphabet a letter belongs to, and which of them Apple's reader knows.
enum Alphabet: Hashable {
    case latin, cyrillic, greek, hebrew, arabic, devanagari, thai, chinese, korean
    /// Any other, by the block of 128 its letters start in.
    case other(UInt32)

    init?(_ letter: Unicode.Scalar) {
        guard letter.properties.isAlphabetic || letter.properties.generalCategory == .nonspacingMark else { return nil }
        switch letter.value {
        case 0x41...0x24F, 0x1E00...0x1EFF: self = .latin
        case 0x300...0x36F: return nil
        case 0x370...0x3FF, 0x1F00...0x1FFF: self = .greek
        case 0x400...0x52F: self = .cyrillic
        case 0x590...0x5FF, 0xFB1D...0xFB4F: self = .hebrew
        case 0x600...0x6FF, 0x750...0x77F, 0x8A0...0x8FF, 0xFB50...0xFDFF, 0xFE70...0xFEFC: self = .arabic
        case 0x900...0x97F: self = .devanagari
        case 0xE00...0xE7F: self = .thai
        case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: self = .korean
        case 0x3040...0x30FF, 0x3400...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: self = .chinese
        default: self = letter.value < 0x590 ? .latin : .other(letter.value / 128)
        }
    }

    static func all(in text: String) -> Set<Alphabet> { Set(text.unicodeScalars.compactMap(Alphabet.init)) }

    /// Apple's reader knows these, but makes three to ten times as many mistakes.
    static let betterInModel: Set<Alphabet> = [.arabic, .devanagari, .thai]

    /// Asked once. A later macOS may know more languages, and then uses them.
    static let apple: Set<Alphabet> = {
        var known: Set<Alphabet> = [.latin]
        let samples: [(String, Alphabet)] = [
            ("ru", .cyrillic), ("uk", .cyrillic), ("el", .greek), ("he", .hebrew), ("ar", .arabic), ("hi", .devanagari), ("mr", .devanagari),
            ("th", .thai), ("zh", .chinese), ("yue", .chinese), ("ja", .chinese), ("ko", .korean), ("bn", .other(0x980 / 128)),
            ("ta", .other(0xB80 / 128)), ("te", .other(0xC00 / 128)), ("kn", .other(0xC80 / 128)), ("ml", .other(0xD00 / 128)),
            ("km", .other(0x1780 / 128)), ("my", .other(0x1000 / 128)), ("am", .other(0x1200 / 128))]
        for language in ImageAnalyzer.supportedTextRecognitionLanguages {
            let code = language.prefix { $0 != "-" && $0 != "_" }
            known.formUnion(samples.filter { $0.0 == code }.map(\.1))
        }
        return known
    }()
}

/// Whether what Apple's reader said can be true. It has no way to say "I don't
/// know this alphabet": Greek comes back as odd Latin, Bengali as Hindi.
enum Plausibility {
    static func isDoubtful(_ text: String) -> Bool {
        let alphabets = Alphabet.all(in: text)
        // Persian and Urdu are read as Arabic, Bengali and others as Hindi.
        if !alphabets.isDisjoint(with: Alphabet.betterInModel) { return true }
        guard !alphabets.isEmpty, alphabets.isSubset(of: [.latin, .cyrillic]) else { return false }
        let words = text.split { $0.isWhitespace }
        if alphabets.count > 1, words.contains(where: { Alphabet.all(in: String($0)).count > 1 }) { return true }
        let long = words.filter { $0.count > 2 }
        let odd = long.filter { isOdd($0) }.count
        if odd * 4 > long.count { return true }
        // A few English names in Russian are common. Half and half is not, but
        // Greek comes back like that.
        let main = alphabets.filter { alphabet in
            long.filter { Alphabet.all(in: String($0)).contains(alphabet) }.count * 4 > long.count
        }
        if main.count > 1, long.count > 3 { return true }
        guard long.count > 1 else { return false }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return (recognizer.languageHypotheses(withMaximum: 1).values.first ?? 0) < (odd * 8 > long.count ? 0.97 : 0.8)
    }

    /// "KaluoTEpEi" and "pu0ulosic" are no words. Addresses and file names may look like that.
    private static func isOdd(_ word: Substring) -> Bool {
        if word.contains(where: { "@_/.".contains($0) }) { return false }
        let letters = Array(word)
        for i in 1..<letters.count {
            if letters[i].isUppercase, letters[i - 1].isLowercase { return true }
            if i + 1 < letters.count, letters[i].isNumber, letters[i - 1].isLowercase, letters[i + 1].isLowercase { return true }
        }
        return false
    }
}
