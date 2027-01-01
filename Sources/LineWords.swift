import CoreGraphics
import Foundation

/// Decides word by word which reading of a line to believe.
struct WordChoice {
    typealias Seen = LineReader.Seen

    private struct Choice {
        var seen = ArraySlice<Seen>()
        var score = -Float.infinity
    }

    let words: [Range<Int>]
    private let letters: [Range<Int>]
    private var choices: [Choice]
    /// Readings of several words at once.
    private var contexts = [[Seen]]()
    /// The script of the line beside Latin, as far as it was read with certainty.
    private var script: Int?
    /// Some word was left out or read with doubt, so all are worth another look:
    /// a line that went wrong in one place is often wrong in others.
    private(set) var isDoubtful = false

    /// Where the words are, and where in them there is ink.
    init(_ words: [Range<Int>], letters: [Range<Int>]) {
        self.words = words
        self.letters = letters
        choices = words.map { _ in Choice() }
    }

    /// `inContext`: more than one word was read at once. Then "l" is told from
    /// "I" by what stands around it, so of two equals this one is better.
    mutating func offer(_ seen: [Seen], in range: Range<Int>, inContext: Bool) {
        if inContext { contexts.append(seen) }
        for (index, word) in words.enumerated() where word.lowerBound < range.upperBound && range.lowerBound < word.upperBound {
            let part = Self.part(seen, word), score = score(part, word) + (inContext ? 0.05 : 0)
            if score > choices[index].score { choices[index] = Choice(seen: part, score: score) }
        }
    }

    /// Call when the line has been read as a whole.
    mutating func findDoubts() -> Bool {
        var count = [Int: Int]()
        for mark in contexts.joined() where mark.chance >= 0.9 { if let script = mark.character.script { count[script, default: 0] += 1 } }
        script = count.max { $0.value < $1.value }?.key
        isDoubtful = !doubts.isEmpty
        return isDoubtful
    }

    /// The words without a convincing reading so far.
    var doubts: [Range<Int>] { zip(words, choices).filter { isDoubtful($1.seen, $0) }.map(\.0) }

    /// Two words that stand very close count as one here. This is where to part them.
    func halves(of word: Range<Int>) -> (left: Range<Int>, right: Range<Int>, isApart: Bool)? {
        guard let index = words.firstIndex(of: word), !choices[index].seen.contains(where: \.character.hasParts) else { return nil }
        let inside = letters.filter { $0.lowerBound >= word.lowerBound && $0.upperBound <= word.upperBound }
        let gaps = zip(inside, inside.dropFirst()).map { $1.lowerBound - $0.upperBound }
        guard let widest = gaps.indices.max(by: { gaps[$0] < gaps[$1] }), gaps[widest] >= 5 else { return nil }
        let isApart = gaps[widest] >= 7 && gaps[widest] * 2 >= gaps.sorted()[gaps.count / 2] * 3
        return (word.lowerBound..<inside[widest].upperBound, inside[widest + 1].lowerBound..<word.upperBound, isApart)
    }

    /// Neighbours that run the same way, more than one but not all of them.
    /// Together they are read better than one by one.
    var runs: [Range<Int>] {
        var runs = [(words: Range<Int>, way: Int)]()
        for (index, choice) in choices.enumerated() {
            let way = choice.seen.reduce(0) { $0 + ($1.character.isLetter ? ($1.character.runsLeft ? 1 : -1) : 0) }.signum()
            if let last = runs.last, way == 0 || last.way == 0 || way == last.way {
                runs[runs.count - 1] = (last.words.lowerBound..<(index + 1), last.way == 0 ? way : last.way)
            } else { runs.append((index..<(index + 1), way)) }
        }
        return runs.map(\.words).filter { $0.count > 1 && $0.count < words.count }.map { words[$0.lowerBound].lowerBound..<words[$0.upperBound - 1].upperBound }
    }

    /// The line put together from the best reading of each word.
    var result: [Seen] {
        if !isDoubtful, contexts.count == 1 { return once(contexts[0]) }
        var result = [Seen](), last: Range<Int>?
        for (word, choice) in zip(words, choices) where !choice.seen.isEmpty {
            if let last, isApart(last, word) { result.append(Seen(character: " ", x: max(result.last!.x, word.lowerBound - 4), chance: min(result.last!.chance, choice.seen.first!.chance))) }
            result += choice.seen
            last = word
        }
        return once(result)
    }

    /// "@" is so wide that it is sometimes noticed twice. Two of them, as in a
    /// diff, are at least 50 pixels apart.
    private func once(_ seen: [Seen]) -> [Seen] {
        seen.enumerated().filter { index, mark in
            index == 0 || mark.character != "@" || seen[index - 1].character != "@" || mark.x - seen[index - 1].x >= 40
        }.map(\.element)
    }

    /// In a typewriter font letters stand as far apart as words. The network
    /// knows better, where it is sure.
    private func isApart(_ left: Range<Int>, _ right: Range<Int>) -> Bool {
        if left.upperBound == right.lowerBound { return false }
        for seen in contexts {
            guard let before = Self.part(seen, left).last, let after = Self.part(seen, right).first, min(before.chance, after.chance) >= 0.9 else { continue }
            return seen.contains { $0.character == " " && $0.x >= before.x && $0.x <= after.x }
        }
        return true
    }

    // MARK: Judging

    private static func part(_ seen: [Seen], _ word: Range<Int>) -> ArraySlice<Seen> {
        var part = seen[...]
        while let first = part.first, first.x < word.lowerBound - 8 || first.character == " " { part.removeFirst() }
        while let last = part.last, last.x >= word.upperBound + 4 || last.character == " " { part.removeLast() }
        return part
    }

    /// From the left edge to the first character, between characters, and from
    /// the last one to the right edge. In 1500 lines read without a fault these
    /// were at most 36, 60 and 46.
    private static func gaps(_ seen: ArraySlice<Seen>, _ word: Range<Int>) -> (before: Int, between: [Int], after: Int) {
        (seen.first!.x - word.lowerBound, zip(seen, seen.dropFirst()).map { $1.x - $0.x }, word.upperBound - seen.last!.x)
    }

    private func isDoubtful(_ seen: ArraySlice<Seen>, _ word: Range<Int>) -> Bool {
        guard !seen.isEmpty, seen.allSatisfy({ $0.chance >= 0.6 }), unread(seen, word) == 0 else { return true }
        let gaps = Self.gaps(seen, word)
        return gaps.before > 40 || gaps.after > 50 || gaps.between.contains { $0 > 65 }
    }

    private func score(_ seen: ArraySlice<Seen>, _ word: Range<Int>) -> Float {
        guard !seen.isEmpty else { return -99 }
        let gaps = Self.gaps(seen, word)
        let wide = max(0, gaps.before - 20) + max(0, gaps.after - 50) + gaps.between.reduce(0) { $0 + max(0, $1 - 60) }
        let chance = seen.reduce(0) { $0 + log(max($1.chance, 0.001)) } / Float(seen.count)
        // Nonsense often comes in the letters of a third script.
        let isForeign = script != nil && seen.contains { $0.character.script.map { $0 != script } ?? false }
        // The gaps say that this is one word.
        return chance - (isForeign ? 1 : 0) - Float(wide) / 20 - Float(unread(seen, word)) / 2 - (seen.contains { $0.character == " " } ? 0.5 : 0)
    }

    /// Letters that stand free and were not noticed. Parts of a letter, such as
    /// the second stroke of "ы", are narrower.
    private func unread(_ seen: ArraySlice<Seen>, _ word: Range<Int>) -> Int {
        seen.contains(where: \.character.hasParts) ? 0 : letters.filter { ink in
            ink.count >= 10 && ink.lowerBound >= word.lowerBound && ink.upperBound <= word.upperBound
                && !seen.contains { $0.x >= ink.lowerBound - 8 && $0.x < ink.upperBound + 2 }
        }.count
    }
}

extension LineText {
    /// The network says where it noticed a character. How far it goes is told by
    /// the ink. `ink` and `seen` count in pixels of the scaled picture.
    init(_ seen: [LineReader.Seen], ink: [Float], scale: CGFloat) {
        let letters = seen.indices.filter { seen[$0].character != " " }
        var edges = [Int: Range<Int>](), start = 0
        for (index, letter) in letters.enumerated() {
            if index == 0 { start = 0 }
            var end = ink.count
            if index + 1 < letters.count {
                // Letters are noticed about 5 pixels after they begin. The thinnest
                // place near there parts them.
                let next = seen[letters[index + 1]].x - 5, from = min(max(start, seen[letter].x + 1), ink.count - 1)
                func cost(_ x: Int) -> Float { ink[x] + Float(abs(x - next)) * 0.03 }
                end = (from...min(max(from, next + 8), ink.count - 1)).min { cost($0) < cost($1) }!
            }
            end = max(end, start)
            let inked = (start..<end).filter { ink[$0] > 0.25 }
            edges[letter] = inked.isEmpty ? start..<end : inked.first!..<(inked.last! + 1)
            start = end
        }
        marks = seen.indices.map { index in
            let range: Range<Int>
            if let edge = edges[index] { range = edge } else {
                // A space fills what is left between two letters.
                let before = letters.last { $0 < index }.map { edges[$0]!.upperBound } ?? 0
                let after = letters.first { $0 > index }.map { edges[$0]!.lowerBound } ?? ink.count
                range = before..<max(before, after)
            }
            return Mark(character: seen[index].character, left: CGFloat(range.lowerBound) / scale, right: CGFloat(range.upperBound) / scale, confidence: seen[index].chance)
        }
    }
}

extension Character {
    /// Which script a letter or digit belongs to, nil for Latin and all that is common.
    fileprivate var script: Int? {
        let value = Int(unicodeScalars.first!.value)
        switch value {
        case 0x370..<0x400, 0x1F00..<0x2000: return 1
        case 0x400..<0x530: return 2
        case 0x590..<0x600, 0xFB1D..<0xFB50: return 3
        case 0x600..<0x8FF, 0xFB50..<0xFDFF, 0xFE70..<0xFEFD: return 4
        // India and south-east Asia, one script in each block of 128.
        case 0x900..<0x1100: return value / 128
        case 0x1200..<0x1400: return 5
        case 0x1780..<0x1800: return 6
        default: return nil
        }
    }

    /// Letters that consist of several signs standing side by side.
    fileprivate var hasParts: Bool { script.map { $0 == 6 || $0 > 17 } ?? false }
    fileprivate var runsLeft: Bool { script == 3 || script == 4 }
}
