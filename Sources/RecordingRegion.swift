import CoreGraphics

/// The part of a display to film, and the size of the movie.
struct RecordingRegion: Equatable {
    /// Points from the display's top left corner, as ScreenCaptureKit wants them.
    let source: CGRect
    let width: Int
    let height: Int

    init?(area: CGRect, on display: CGRect, scale: CGFloat) {
        let area = area.standardized.intersection(display)
        guard !area.isNull, area.width >= 32, area.height >= 32 else { return nil }
        source = area.offsetBy(dx: -display.minX, dy: -display.minY)
        // H.264 plays everywhere and stops at 4096 × 2304. Even sides are required.
        let factor = min(scale, 4096 / max(area.width, area.height), 2304 / min(area.width, area.height))
        width = Int(area.width * factor / 2) * 2
        height = Int(area.height * factor / 2) * 2
    }

    func bitRate(at framesPerSecond: Int) -> Int {
        min(40_000_000, max(3_000_000, width * height * framesPerSecond / 14))
    }
}

/// Where a control bar goes: under the area, else above it, else inside it.
func controlOrigin(size: CGSize, beside area: CGRect, within limits: CGRect, gap: CGFloat = 12) -> CGPoint {
    let x = min(max(limits.minX, area.midX - size.width / 2), limits.maxX - size.width).rounded()
    if area.maxY + gap + size.height <= limits.maxY { return CGPoint(x: x, y: area.maxY + gap) }
    if area.minY - gap - size.height >= limits.minY { return CGPoint(x: x, y: area.minY - gap - size.height) }
    return CGPoint(x: x, y: min(area.maxY, limits.maxY) - gap - size.height)
}
