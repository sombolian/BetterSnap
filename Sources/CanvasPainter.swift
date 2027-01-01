import Accelerate
import AppKit

/// Draws a picture with its marks. The canvas and the exported file share it,
/// so what is saved is what was seen. Selection handles are never drawn here.
final class CanvasPainter {
    private struct Patch {
        let mark: Mark
        let below: [Mark]
        let source: CGImage
        let image: CGImage?
    }
    private var patches = [UUID: Patch]()

    /// The context is flipped and measures picture pixels.
    func draw(_ state: CanvasState, in context: CGContext, dirty: CGRect? = nil, skipping hidden: UUID? = nil) {
        let dirty = (dirty ?? state.bounds).intersection(state.bounds)
        guard !dirty.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: dirty)
        let zoom = abs(context.ctm.a)
        // Copied one to one, or enlarged so far that the pixels are the point.
        Self.paint(state.source, in: state.bounds, context, smooth: abs(zoom - 1) > 0.001 && zoom < 3)

        let spotlights = state.marks.filter { $0.tool == .spotlight && $0.id != hidden }
        for (index, mark) in state.marks.enumerated() where mark.id != hidden {
            if mark.tool == .spotlight {
                if mark.id == spotlights[0].id { dim(around: spotlights, state.bounds, context) }
            } else if mark.drawnBounds.intersects(dirty) {
                if mark.tool == .hide { hide(mark, at: index, in: state, context) }
                else { mark.draw(in: context, number: mark.tool == .step ? state.number(of: mark) : 0) }
            }
        }
    }

    /// One flat picture in the colours of the original. No layer survives.
    func flatten(_ state: CanvasState) -> CGImage? {
        state.marks.isEmpty ? state.source : bitmap(state, state.bounds, through: state.marks.count)
    }

    /// `shrink` leaves out detail that is about to be averaged away.
    private func bitmap(_ state: CanvasState, _ region: CGRect, through count: Int, shrink: CGFloat = 1) -> CGImage? {
        let size = CGSize(width: (region.width / shrink).rounded(.up), height: (region.height / shrink).rounded(.up))
        guard let context = Self.context(size, like: state.source) else { return nil }
        context.scaleBy(x: size.width / region.width, y: size.height / region.height)
        context.translateBy(x: -region.minX, y: region.maxY)
        context.scaleBy(x: 1, y: -1)
        var part = state
        part.marks = Array(state.marks.prefix(count))
        draw(part, in: context, dirty: region)
        return context.makeImage()
    }

    static func context(_ size: CGSize, like image: CGImage? = nil) -> CGContext? {
        let space = image?.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return CGContext(data: nil, width: max(1, Int(size.width)), height: max(1, Int(size.height)),
                         bitsPerComponent: 8, bytesPerRow: 0, space: space,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func paint(_ image: CGImage, in rect: CGRect, _ context: CGContext, smooth: Bool) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = smooth ? .high : .none
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    private func dim(around lights: [Mark], _ bounds: CGRect, _ context: CGContext) {
        context.saveGState()
        // Clipping to the outside of each one leaves all of them lit.
        for light in lights {
            let radius = min(8 * light.scale, light.rect.width / 2, light.rect.height / 2)
            context.addRect(bounds)
            context.addPath(CGPath(roundedRect: light.rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip(using: .evenOdd)
        }
        context.setFillColor(gray: 0, alpha: 0.55)
        context.fill(bounds)
        context.restoreGState()
    }

    // MARK: Hiding

    private func hide(_ mark: Mark, at index: Int, in state: CanvasState, _ context: CGContext) {
        let area = mark.rect.integral.intersection(state.bounds)
        guard !area.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldAntialias(false)
        context.setBlendMode(.copy)
        let patch = mark.cover == .solid ? nil : patch(for: mark, at: index, in: state, area)
        guard let patch else {
            // Also when anything failed: a hidden thing must not show.
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(area)
            return
        }
        Self.paint(patch, in: area, context, smooth: mark.cover == .blur)
    }

    /// Made from the marks below too, so nothing covered earlier shows again.
    private func patch(for mark: Mark, at index: Int, in state: CanvasState, _ area: CGRect) -> CGImage? {
        let below = state.marks.prefix(index).filter { $0.tool == .spotlight || $0.drawnBounds.intersects(area) }
        if let old = patches[mark.id], old.mark == mark, old.source === state.source, old.below == below { return old.image }
        if patches.count > 200 { patches.removeAll() }
        let tile = max(6 * mark.scale, mark.size)
        // Tiles are at least 12 pixels. A quarter of that is plenty to average.
        let shrink = max(1, (tile / 4).rounded(.down))
        var image = bitmap(state, area, through: index, shrink: shrink).flatMap {
            Self.scramble($0, tile: tile / shrink, seed: mark.id)
        }
        if mark.cover == .blur {
            let size = CGSize(width: (area.width / shrink).rounded(.up), height: (area.height / shrink).rounded(.up))
            image = image.flatMap { Self.soften($0, to: size, tile: tile / shrink) }
        }
        patches[mark.id] = Patch(mark: mark, below: below, source: state.source, image: image)
        return image
    }

    /// Enlarges the tiles and blurs them into each other. Core Graphics alone
    /// would leave them blocky in a file though they look smooth on the screen.
    private static func soften(_ tiles: CGImage, to size: CGSize, tile: CGFloat) -> CGImage? {
        guard let large = context(size, like: tiles), let soft = context(size, like: tiles) else { return nil }
        large.interpolationQuality = .none
        large.draw(tiles, in: CGRect(origin: .zero, size: size))
        func buffer(_ context: CGContext) -> vImage_Buffer {
            vImage_Buffer(data: context.data, height: UInt(context.height), width: UInt(context.width), rowBytes: context.bytesPerRow)
        }
        var from = buffer(large), to = buffer(soft)
        let width = UInt32(max(1, tile * 1.3)) * 2 + 1
        guard vImageTentConvolve_ARGB8888(&from, &to, nil, 0, 0, width, width, nil, vImage_Flags(kvImageEdgeExtend)) == kvImageNoError
        else { return nil }
        return soft.makeImage()
    }

    /// Lost on purpose, and changed at every launch. Without it the shuffle
    /// below cannot be repeated by someone who has the file.
    private static let secret = UInt64.random(in: 1...UInt64.max)

    /// Averages large tiles, then swaps neighbours at random. A plain blur or
    /// mosaic can be undone by trying letters until they match. This can't:
    /// the tiles that would have to match are no longer where they were.
    static func scramble(_ image: CGImage, tile: CGFloat, seed: UUID) -> CGImage? {
        let columns = max(1, Int((CGFloat(image.width) / tile).rounded(.up)))
        let rows = max(1, Int((CGFloat(image.height) / tile).rounded(.up)))
        guard let small = context(CGSize(width: columns, height: rows), like: image),
              let out = context(CGSize(width: columns, height: rows), like: image) else { return nil }
        small.interpolationQuality = .high
        small.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        guard let from = small.data?.assumingMemoryBound(to: UInt32.self),
              let to = out.data?.assumingMemoryBound(to: UInt32.self) else { return nil }
        let stride = small.bytesPerRow / 4, outStride = out.bytesPerRow / 4
        let bytes = seed.uuid
        var random = secret ^ (UInt64(bytes.0) << 24 | UInt64(bytes.1) << 16 | UInt64(bytes.2) << 8 | UInt64(bytes.3))
        func next(_ range: ClosedRange<Int>) -> Int {
            random ^= random << 13; random ^= random >> 7; random ^= random << 17
            return range.lowerBound + Int(random % UInt64(range.count))
        }
        return withExtendedLifetime((small, out)) {
            for y in 0..<rows {
                for x in 0..<columns {
                    let sx = min(columns - 1, max(0, x + next(-2...2))), sy = min(rows - 1, max(0, y + next(-1...1)))
                    to[y * outStride + x] = from[sy * stride + sx]
                }
            }
            return out.makeImage()
        }
    }
}
