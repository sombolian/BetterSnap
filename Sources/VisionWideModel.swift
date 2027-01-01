import CoreGraphics
import Foundation

/// The model for many languages, 54 MB on disk. It is loaded only in the helper
/// copy, never in the app itself, and goes when the copy ends.
enum WideModel {
    private static let file = Bundle.main.url(forResource: "LineReader", withExtension: "model")
    static var isInstalled: Bool { file != nil }

    private static let reader = file.flatMap { LineReader(model: $0) }

    /// Returns early and goes on loading in the background.
    static func load() { _ = reader }

    static func warmUp() { reader?.warmUp() }

    /// Characters per line, from left to right. Nil when the model can't be used.
    static func read(_ pixels: GrayPixels, _ lines: [CGRect]) -> [[SeenCharacter]]? {
        guard let reader, let page = pixels.bytes.image(pixels.width, pixels.height) else { return nil }
        let whole = CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height)
        let areas = lines.map { $0.insetBy(dx: -$0.height * 0.25, dy: -$0.height * 0.25).integral.intersection(whole) }
        var pictures = [CGImage]()
        for area in areas {
            guard !area.isEmpty, let picture = page.cropping(to: area) else { return nil }
            pictures.append(picture)
        }
        return zip(reader.read(pictures), areas).map { text, area in
            text.marks.map {
                SeenCharacter(text: String($0.character), minX: area.minX + $0.left, maxX: area.minX + $0.right, sure: Double($0.confidence))
            }
        }
    }
}
