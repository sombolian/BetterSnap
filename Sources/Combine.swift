import CoreGraphics
import Foundation

/// Several pictures in a row or a column, joined into one.
struct PicturePile: Equatable {
    struct Item: Identifiable, Equatable {
        let id = UUID()
        let image: CGImage
        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    }

    var items = [Item]()
    var vertical = true
    /// Pixels between the pictures.
    var gap: CGFloat = 0
    /// Shrinks the larger ones, so all edges line up.
    var matches = true

    mutating func add(_ images: [CGImage]) {
        let wasEmpty = items.isEmpty
        items += images.map { Item(image: $0) }
        if wasEmpty {
            // Wide pictures read best stacked, tall ones side by side.
            let wide = items.filter { $0.image.width >= $0.image.height }.count
            vertical = wide * 2 >= items.count
        }
    }

    mutating func move(_ id: UUID, to index: Int) {
        guard let from = items.firstIndex(where: { $0.id == id }), items.indices.contains(index), from != index else { return }
        items.insert(items.remove(at: from), at: index)
    }

    var layout: (frames: [CGRect], size: CGSize) {
        let sizes = items.map { CGSize(width: $0.image.width, height: $0.image.height) }
        guard !sizes.isEmpty else { return ([], .zero) }
        let across = sizes.map { vertical ? $0.width : $0.height }
        let common = matches ? across.min()! : across.max()!
        var frames = [CGRect](), offset: CGFloat = 0
        for (size, side) in zip(sizes, across) {
            let scale = matches ? common / side : 1
            let w = (size.width * scale).rounded(), h = (size.height * scale).rounded()
            let slack = ((common - (vertical ? w : h)) / 2).rounded(.down)
            frames.append(vertical ? CGRect(x: slack, y: offset, width: w, height: h)
                                   : CGRect(x: offset, y: slack, width: w, height: h))
            offset += (vertical ? h : w) + gap
        }
        offset -= gap
        return (frames, vertical ? CGSize(width: common, height: offset) : CGSize(width: offset, height: common))
    }

    /// `limit` makes a quick small one for the preview.
    func render(limit: CGFloat? = nil) -> CGImage? {
        let (frames, size) = layout
        let scale = min(1, limit.map { $0 / max(size.width, size.height, 1) } ?? 1)
        guard size.width >= 1, size.height >= 1, size.width * size.height * scale * scale <= ImageChange.largest,
              let context = CanvasPainter.context(CGSize(width: size.width * scale, height: size.height * scale),
                                                  like: items[0].image) else { return nil }
        context.interpolationQuality = .high
        for (item, frame) in zip(items, frames) {
            context.draw(item.image, in: CGRect(x: frame.minX * scale, y: (size.height - frame.maxY) * scale,
                                                width: frame.width * scale, height: frame.height * scale))
        }
        return context.makeImage()
    }
}
