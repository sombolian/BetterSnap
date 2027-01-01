import CoreGraphics
import Foundation

@main
struct ScrollTests {
    enum Page { case photo, article, blank, table }

    private static func screen(start: Int, width: Int = 450, height: Int = 332,
                               header: Int = 0, footer: Int = 0, page: Page = .photo,
                               animated: Bool = false, seed: Int = 0, bar: Int? = nil) -> CGImage {
        var rgba = Data(count: width * height * 4)
        rgba.withUnsafeMutableBytes { (storage: UnsafeMutableRawBufferPointer) in
            let buffer = storage.bindMemory(to: UInt8.self)
            for y in 0..<height {
                let line = y + start
                for x in 0..<width {
                    let color: (Int, Int, Int)
                    if let bar, (width - 12..<width - 4).contains(x), (bar..<bar + 60).contains(y) {
                        color = (120, 120, 125)
                    } else if y < header {
                        color = (130, 20, 25 + (x % 88))
                    } else if y >= height - footer {
                        color = (18, 44, 110 + ((height - y) % 120))
                    } else if animated && (width - 50..<width - 18).contains(x) {
                        color = (start % 250, line % 250, 11)
                    } else {
                        switch page {
                        case .photo:
                            var n = UInt64(line * width + x + seed)
                            n = (n ^ (n >> 12)) &* 0xd6e8feb86659fd93
                            n = (n ^ (n >> 27)) &* 0xa24baed4963ee407
                            color = (Int(n & 255), Int((n >> 8) & 255), Int((n >> 16) & 255))
                        case .blank:
                            color = (250, 250, 250)
                        case .article:
                            let row = line / 25
                            let rightMargin = 72 + ((row * 47) % 95)
                            let isText = x > 55 && x < width - rightMargin && line % 25 < 12
                            let ink = isText && (x * 113 + row * 13 + line % 5) % 97 > 40
                            color = ink ? (11, 34, 55) : (246, 245, 240)
                        case .table:
                            color = line % 40 < 11 ? (50, 12, 145) : (250, 249, 255)
                        }
                    }
                    let i = (y * width + x) * 4
                    buffer[i] = UInt8(color.0)
                    buffer[i + 1] = UInt8(color.1)
                    buffer[i + 2] = UInt8(color.2)
                    buffer[i + 3] = 255
                }
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue |
                                                   CGBitmapInfo.byteOrder32Big.rawValue),
                       provider: CGDataProvider(data: rgba as CFData)!, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }

    private static func verify(_ actual: ScrollStitcher.Step, _ expected: ScrollStitcher.Step,
                               _ description: String) {
        precondition(actual == expected, "\(description). Expected \(expected), got \(actual).")
    }

    static func main() {
        for page in [Page.photo, .article] {
            let stitcher = ScrollStitcher()
            let positions = [0, 115, 241, 322, 325]
            for (index, position) in positions.enumerated() {
                let frame = screen(start: position, header: 38, footer: 28, page: page)
                verify(stitcher.append(frame), index == 0 ? .first : .added(position - positions[index - 1]), "\(page), y \(position)")
                verify(stitcher.append(frame), .duplicate, "stationary screen")
            }
            let expected = screen(start: 0, height: 332 + 325, header: 38, footer: 28, page: page)
            let result = stitcher.image()!
            precondition(result.height == expected.height && result.width == expected.width)
            precondition(result.dataProvider!.data! as Data == expected.dataProvider!.data! as Data,
                         "the entire stitched image must match, including sticky bars")
            precondition(stitcher.count == positions.count)
        }

        // A scroll bar slides along the right edge. None of it may remain, apart
        // from the very top, which only the first view shows.
        let withBar = ScrollStitcher(scale: 1)
        for position in stride(from: 0, through: 900, by: 150) {
            _ = withBar.append(screen(start: position, page: .article, bar: 20 + position / 6))
        }
        verify(withBar.append(screen(start: 900, page: .article)), .duplicate, "the bar has faded")
        let clean = screen(start: 0, height: 332 + 900, page: .article).dataProvider!.data! as Data
        let joined = withBar.image()!.dataProvider!.data! as Data
        precondition(joined.count == clean.count)
        let wrong = (150..<332 + 900).filter { row in
            let line = row * 450 * 4..<(row + 1) * 450 * 4
            return joined[line] != clean[line]
        }
        precondition(wrong.isEmpty, "scroll bar left in rows \(wrong.prefix(5))")

        let partial = ScrollStitcher()
        precondition(partial.image() == nil)
        verify(partial.append(screen(start: 0, height: 20)), .invalid, "undersized region")
        verify(partial.append(screen(start: 0)), .first, "first frame")
        verify(partial.append(screen(start: 25, width: 456)), .invalid, "resized region")
        verify(partial.append(screen(start: 25, seed: 735_735)), .noMatch, "unrelated content")
        verify(partial.append(screen(start: 310)), .noMatch, "insufficient overlap")
        verify(partial.append(screen(start: 130)), .added(130), "resume after mismatch")
        precondition(partial.count == 2 && partial.height == 462)
        let flat = ScrollStitcher()
        verify(flat.append(screen(start: 0, page: .blank)), .first, "blank start")
        verify(flat.append(screen(start: 10, page: .blank)), .duplicate, "blank must not grow")
        let moving = ScrollStitcher()
        verify(moving.append(screen(start: 0, animated: true)), .first, "animation")
        verify(moving.append(screen(start: 112, animated: true)), .added(112), "ignore animated sidebar")
        let table = ScrollStitcher()
        verify(table.append(screen(start: 0, page: .table)), .first, "table")
        verify(table.append(screen(start: 91, page: .table), suggestedDistance: 91),
               .added(91), "repeating table with wheel estimate")

        for limited in [ScrollStitcher(pixelLimit: 450 * 370), ScrollStitcher(heightLimit: 370)] {
            verify(limited.append(screen(start: 0)), .first, "limited")
            verify(limited.append(screen(start: 45)), .limit, "size guard")
            precondition(limited.height == 332 && limited.count == 1)
        }
        print("Scroll tests passed")
    }
}
