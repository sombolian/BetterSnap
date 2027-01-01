import CoreGraphics
import Foundation

/// What a picture of one line of text says.
struct LineText: Equatable {
    struct Mark: Equatable {
        let character: Character
        /// From where to where it goes in the picture, in its pixels.
        let left: CGFloat, right: CGFloat
        /// 0 to 1.
        let confidence: Float
    }

    /// From left to right as drawn, spaces included. Hebrew and Arabic are
    /// therefore back to front, and a bracket looks the way it is drawn.
    let marks: [Mark]

    var string: String { String(marks.map(\.character)) }
    /// How sure the reader is on average, 0 when there is nothing to read.
    var confidence: Float {
        let letters = marks.filter { $0.character != " " }
        return letters.isEmpty ? 0 : letters.reduce(0) { $0 + $1.confidence } / Float(letters.count)
    }
}

/// Reads pictures of single lines in all scripts but Chinese, Japanese and
/// Korean. Loading takes 90 MB of weights to the GPU, so it belongs in a
/// process that ends when the page is read. Not for several threads at once.
final class LineReader {
    /// A piece of a line that is read by itself.
    struct Strip {
        let line: Int
        let range: Range<Int>
        /// White added on both sides.
        var margin = 12
        var steps: Int { (range.count + margin * 2 + LineNetwork.step - 1) / LineNetwork.step }
    }

    /// A character where the network noticed it, close to its left edge.
    struct Seen {
        let character: Character
        let x: Int
        let chance: Float
    }

    private let network: LineNetwork
    private let characters: [Character]

    /// Nil when the file is missing or damaged, or this Mac has no GPU.
    init?(model url: URL) {
        guard let model = LineModel(url), let network = LineNetwork(model) else { return nil }
        self.network = network
        characters = model.characters
    }

    /// Everything that only happens the first time, such as macOS compiling for
    /// this GPU: about 5 seconds after the app was installed or updated, a fifth
    /// of a second in each new process. Reading works without it, just later.
    func warmUp() {
        for size in LineNetwork.sizes { if let strip = network.strip(size) { _ = network.run(strip) } }
    }

    /// One answer for each picture. Each holds one line with a little room
    /// around it, about a quarter of its height, in any colours.
    func read(_ lines: [CGImage]) -> [LineText] {
        var pictures = [LinePicture?](repeating: nil, count: lines.count)
        pictures.withUnsafeMutableBufferPointer { all in
            let all = UncheckedBox(all)
            DispatchQueue.concurrentPerform(iterations: lines.count) { index in
                autoreleasepool { all.value[index] = LinePicture(lines[index]) }
            }
        }
        var readings = pictures.map { WordChoice($0?.words ?? [], letters: $0?.letters ?? []) }
        // Everything at once, only very long lines in parts.
        offer(pictures.enumerated().flatMap { line, picture in parts(of: picture).map { Strip(line: line, range: $0, margin: 0) } }, inContext: true)
        // Now and then the network skips words, mostly where Hebrew and English
        // meet. Alone it reads the same words without a fault.
        let doubtful = readings.indices.filter { readings[$0].findDoubts() }
        offer(doubtful.flatMap { line in readings[line].words.map { Strip(line: line, range: $0) } }, inContext: false)
        offer(doubtful.flatMap { line in readings[line].runs.map { Strip(line: line, range: $0) } }, inContext: true)
        // What still makes no sense often does with more white around it, or in
        // two halves.
        let doubts = doubtful.flatMap { line in readings[line].doubts.map { (line: line, word: $0, halves: readings[line].halves(of: $0)) } }
        offer(doubts.map { Strip(line: $0.line, range: $0.word, margin: 56) }, inContext: false)
        let pairs = doubts.filter { $0.halves != nil && $0.word.count <= LinePicture.longest }
        let halves = recognize(pairs.flatMap { [Strip(line: $0.line, range: $0.halves!.left), Strip(line: $0.line, range: $0.halves!.right)] }, pictures)
        for (index, pair) in pairs.enumerated() {
            let left = halves[index * 2], right = halves[index * 2 + 1]
            guard let last = left.last, let first = right.first else { continue }
            let space = pair.halves!.isApart ? [Seen(character: " ", x: (last.x + first.x) / 2, chance: min(last.chance, first.chance))] : []
            readings[pair.line].offer(left + space + right, in: pair.word, inContext: false)
        }
        func offer(_ all: [Strip], inContext: Bool) {
            let strips = all.filter { $0.range.count <= LinePicture.longest }
            for (strip, seen) in zip(strips, recognize(strips, pictures)) { readings[strip.line].offer(seen, in: strip.range, inContext: inContext) }
        }
        var seen = readings.map(\.result)
        LineSpelling.agree(&seen)
        return zip(pictures, seen).map { picture, seen in picture.map { LineText(seen, ink: $0.ink, scale: $0.scale) } ?? LineText(marks: []) }
    }

    // MARK: Strips

    /// The whole line, or as many words at a time as the network can take.
    private func parts(of picture: LinePicture?) -> [Range<Int>] {
        guard let picture else { return [] }
        guard picture.width > LinePicture.longest else { return [0..<picture.width] }
        var result = [Range<Int>]()
        for word in picture.words {
            if let last = result.last, word.upperBound - last.lowerBound <= LinePicture.longest { result[result.count - 1] = last.lowerBound..<word.upperBound } else { result.append(word) }
        }
        return result
    }

    func recognize(_ strips: [Strip], _ pictures: [LinePicture?]) -> [[Seen]] {
        var result = [[Seen]](repeating: [], count: strips.count)
        let step = LineNetwork.step, small = LineNetwork.sizes[0], large = LineNetwork.sizes[1]
        // Long ones first, each into the first strip of the network with room.
        var rows = [[(strip: Int, at: Int)]](), used = [Int]()
        for index in strips.indices.sorted(by: { strips[$0].steps > strips[$1].steps }) {
            let needed = strips[index].steps
            if let row = used.firstIndex(where: { $0 + LineNetwork.gap + needed <= large }) {
                rows[row].append((index, used[row] + LineNetwork.gap))
                used[row] += LineNetwork.gap + needed
            } else {
                rows.append([(index, 0)])
                used.append(needed)
            }
        }
        for (row, used) in zip(rows, used) {
            guard let target = network.strip(used <= small ? small : large) else { continue }
            for (index, at) in row {
                let strip = strips[index], picture = pictures[strip.line]!
                picture.pixels.withUnsafeBufferPointer { pixels in
                    for y in 0..<LineNetwork.height {
                        let line = target.pixels + y * target.steps * step + at * step
                        for x in 0..<(strip.steps * step) { line[x] = 1 }
                        memcpy(line + strip.margin, pixels.baseAddress! + y * picture.width + strip.range.lowerBound, strip.range.count * 4)
                    }
                }
                for k in at..<(at + strip.steps) { target.lines[k] = Int32(index + 1) }
            }
            guard let output = network.run(target) else { continue }
            for (index, at) in row {
                let strip = strips[index], first = strip.range.lowerBound - strip.margin
                var last: Int32 = 0
                for k in 0..<strip.steps {
                    let found = output.classes[at + k], chance = output.chances[at + k]
                    defer { last = found }
                    guard found > 0 else { continue }
                    if found == last, let same = result[index].last {
                        // The same character for longer.
                        result[index][result[index].count - 1] = Seen(character: same.character, x: same.x, chance: max(same.chance, chance))
                    } else {
                        result[index].append(Seen(character: characters[Int(found) - 1], x: first + k * step + step / 2, chance: chance))
                    }
                }
            }
        }
        return result
    }
}

struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
