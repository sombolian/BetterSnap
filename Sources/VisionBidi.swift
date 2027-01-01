/// Puts letters seen from left to right on the screen back into the order they
/// were typed in. Hebrew, Arabic and Persian run to the left, while Latin words
/// and numbers among them still run to the right.
enum ScreenOrder {
    private enum Kind { case left, right, digit, joins, clings, other }

    private static func kind(_ c: Character) -> Kind {
        if c.isWhitespace { return .other }
        // Digits run to the right in every script. In numbers they carry their
        // points and dashes along, and a currency or percent sign beside them.
        if c.unicodeScalars.first!.properties.numericType != nil, c.isNumber { return .digit }
        if ".,:/-\u{00A0}".contains(c) { return .joins }
        if "$%€£¥₪₹₽₺₩฿৳°#‰".contains(c) { return .clings }
        if String(c).isRightToLeft { return .right }
        return c.isLetter ? .left : .other
    }

    /// "8.3 GB" in a Hebrew sentence is shown as "GB 8.3", exactly like
    /// "iPhone 15" typed the other way round. Only the word can tell.
    private static let units: Set<String> = [
        "B", "KB", "MB", "GB", "TB", "kB", "Mbps", "Gbps", "Hz", "kHz", "MHz", "GHz", "px", "pt", "dpi", "fps", "mm", "cm", "m", "km", "ml",
        "L", "l", "mg", "g", "kg", "W", "kW", "kWh", "V", "A", "mAh", "MP", "x", "AM", "PM", "am", "pm", "USD", "EUR", "GBP", "ILS", "NIS", "AED",
        "SAR", "EGP", "sec", "min", "ms", "h"]

    /// Whether a line reads from right to left. `around` is what the lines near it do.
    static func readsRightToLeft(_ seen: [Character], around: Bool? = nil) -> Bool {
        let letters = seen.map(kind).filter { $0 == .left || $0 == .right }
        guard let first = letters.first, letters.contains(.right) else { return false }
        // Starting with Hebrew at its right end, it can only be a Hebrew line.
        if first == .right { return true }
        // Between two Latin words it is most likely an English sentence.
        let right = letters.filter { $0 == .right }.count
        if letters.last == .left { return around == true && right * 2 > letters.count }
        // A full stop stands where the sentence ends.
        let ends: Set<Character> = [".", "?", "!", ":", "؟", ",", "،"]
        if let end = seen.last(where: { !$0.isWhitespace }), ends.contains(end) { return false }
        if let end = seen.first(where: { !$0.isWhitespace }), ends.contains(end) { return true }
        return around ?? (right * 3 >= letters.count)
    }

    private static let mirrored: [Character: Character] = [
        "(": ")", ")": "(", "[": "]", "]": "[", "{": "}", "}": "{", "<": ">", ">": "<", "«": "»", "»": "«"]

    /// The places of `seen` in typing order, and the characters as typed.
    static func typed(_ seen: [Character], rightToLeft: Bool) -> [(place: Int, character: Character)] {
        let kinds = seen.map(kind), runs = runs(kinds, seen)
        var result = [(place: Int, character: Character)]()
        func forward(_ run: Range<Int>) { result += run.map { ($0, seen[$0]) } }
        func backward(_ range: Range<Int>) {
            // Numbers and Latin words inside keep their own direction.
            var index = range.upperBound - 1
            while index >= range.lowerBound {
                if let run = runs.first(where: { $0.contains(index) }), run.lowerBound >= range.lowerBound {
                    forward(run)
                    index = run.lowerBound - 1
                } else {
                    result.append((index, mirrored[seen[index]] ?? seen[index]))
                    index -= 1
                }
            }
        }
        if rightToLeft {
            backward(0..<seen.count)
            return result
        }
        var index = 0
        while index < seen.count {
            guard kinds[index] == .right else { result.append((index, seen[index])); index += 1; continue }
            // From the first to the last Hebrew letter before the next Latin one.
            let end = (index..<seen.count).first { kinds[$0] == .left } ?? seen.count
            let last = (index..<end).last { kinds[$0] == .right }!
            backward(index..<(last + 1))
            index = last + 1
        }
        return result
    }

    /// After Arabic letters, signs and dashes beside a number stay behind it.
    private static func followsArabic(_ place: Int, _ kinds: [Kind], _ seen: [Character]) -> Bool {
        guard let before = (place..<kinds.count).first(where: { kinds[$0] == .right || kinds[$0] == .left }), kinds[before] == .right else { return false }
        return seen[before].unicodeScalars.contains { (0x600...0x8FF).contains($0.value) || (0xFB50...0xFEFC).contains($0.value) }
    }

    /// Stretches that run to the right inside a line that runs to the left.
    private static func runs(_ kinds: [Kind], _ seen: [Character]) -> [Range<Int>] {
        var numbers = [Range<Int>](), index = 0
        while index < kinds.count {
            guard kinds[index] == .digit else { index += 1; continue }
            var end = index + 1
            let isArabic = followsArabic(index, kinds, seen)
            while end < kinds.count {
                if kinds[end] == .digit { end += 1 }
                else if kinds[end] == .joins, !(isArabic && seen[end] == "-"), end + 1 < kinds.count, kinds[end + 1] == .digit { end += 2 }
                else { break }
            }
            var start = index
            if !isArabic {
                while start > 0, kinds[start - 1] == .clings { start -= 1 }
                while end < kinds.count, kinds[end] == .clings { end += 1 }
            }
            numbers.append(start..<end)
            index = end
        }
        // A Latin word pulls in all that follows it up to the last Latin word or number.
        var result = [Range<Int>]()
        index = 0
        while index < kinds.count {
            if kinds[index] == .left {
                let stop = (index..<kinds.count).first { kinds[$0] == .right } ?? kinds.count
                var end = (index..<stop).last { kinds[$0] == .left }! + 1
                if !units.contains(String(seen[index..<end])), let number = numbers.last(where: { $0.lowerBound >= index && $0.upperBound <= stop }) {
                    end = max(end, number.upperBound)
                }
                // A number right before it belongs to it as well: "3D", "2_report".
                var start = index
                if let number = numbers.last(where: { $0.upperBound <= index }), !(number.upperBound..<index).contains(where: { seen[$0].isWhitespace }) {
                    start = number.lowerBound
                }
                result.removeAll { $0.lowerBound >= start }
                result.append(start..<end)
                index = end
            } else if let number = numbers.first(where: { $0.lowerBound == index }) {
                result.append(number)
                index = number.upperBound
            } else { index += 1 }
        }
        return result
    }
}
