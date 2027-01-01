import AppKit
import UniformTypeIdentifiers

/// One thing done to the whole picture. Undo keeps these instead of pictures:
/// a full screen is 24 MB, a step is a few bytes and quick to do again.
enum PictureStep: Equatable {
    case crop(CGRect)
    /// Marks that became part of the picture before it was turned or resized.
    case burn([Mark])
    case change(ImageChange)
    /// A result that is slow to repeat, as PNG data.
    case packed(Data)

    func apply(to image: CGImage) -> CGImage? {
        switch self {
        case .crop(let rect): return image.cropping(to: rect)
        case .burn(let marks): return CanvasPainter().flatten(CanvasState(source: image, marks: marks))
        case .change(let change): return change.apply(to: image)
        case .packed(let data):
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
    }

    static func pack(_ image: CGImage) -> Self? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, nil)
        return CGImageDestinationFinalize(out) ? .packed(data as Data) : nil
    }
}

struct CanvasState: Equatable {
    var source: CGImage
    var marks: [Mark] = []

    var size: CGSize { CGSize(width: source.width, height: source.height) }
    var bounds: CGRect { CGRect(origin: .zero, size: size) }

    static func == (a: Self, b: Self) -> Bool { a.source === b.source && a.marks == b.marks }

    /// Steps are numbered by their order, so deleting one renumbers the rest.
    func number(of mark: Mark) -> Int {
        var number = 0
        for other in marks where other.tool == .step {
            number += 1
            if other.id == mark.id { return number }
        }
        return number + 1
    }
}

/// The picture with its marks, and how to get back to every earlier version.
final class CanvasHistory {
    private struct Version {
        let steps: [PictureStep]
        let marks: [Mark]
        let revision: Int
    }

    private(set) var state: CanvasState
    /// Changes with every edit, and changes back when it is undone.
    private(set) var revision = 0
    /// Called after anything visible changed, with what it looked like before.
    var changed: ((CanvasState) -> Void)?

    private let original: CGImage
    private var steps = [PictureStep]()
    private var past = [Version]()
    private var future = [Version]()
    private var before: [Mark]?
    private var lastRevision = 0

    init(_ source: CGImage) {
        original = source
        state = CanvasState(source: source)
    }

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    /// Between `begin` and `commit`.
    var isLive: Bool { before != nil }

    // MARK: Marks

    /// Starts a drag. Everything until `commit` becomes one step.
    func begin() { if before == nil { before = state.marks } }

    func update(_ edit: (inout [Mark]) -> Void) {
        let old = state
        edit(&state.marks)
        if old.marks != state.marks { changed?(old) }
    }

    func commit() {
        guard let before else { return }
        self.before = nil
        guard before != state.marks else { return }
        record(before)
        changed?(state)
    }

    func cancel() {
        guard let before else { return }
        self.before = nil
        update { $0 = before }
    }

    func edit(_ change: (inout [Mark]) -> Void) {
        commit()
        begin()
        update(change)
        commit()
    }

    // MARK: The picture

    /// Does `added` to the picture. Pass `result` when it is already computed.
    @discardableResult func apply(_ added: [PictureStep], marks: [Mark], result: CGImage? = nil) -> Bool {
        commit()
        guard let source = result ?? Self.replay(added, on: state.source) else { return false }
        let old = state
        record(old.marks)
        steps += added
        state = CanvasState(source: source, marks: marks)
        changed?(old)
        return true
    }

    /// Cuts to `rect`. Marks stay editable.
    func crop(to rect: CGRect) {
        let rect = rect.integral.intersection(state.bounds)
        guard rect.width >= 1, rect.height >= 1, rect != state.bounds else { return }
        apply([.crop(rect)], marks: state.marks.map {
            var mark = $0
            mark.move(by: CGSize(width: -rect.minX, height: -rect.minY))
            return mark
        })
    }

    private static func replay(_ steps: [PictureStep], on image: CGImage) -> CGImage? {
        steps.reduce(image) { image, step in image.flatMap(step.apply) }
    }

    // MARK: Undo

    private func record(_ marks: [Mark]) {
        past.append(Version(steps: steps, marks: marks, revision: revision))
        if past.count > 200 { past.removeFirst() }
        future.removeAll()
        lastRevision += 1
        revision = lastRevision
    }

    func undo() {
        cancel()
        guard let version = past.popLast() else { return }
        future.append(current)
        restore(version)
    }

    func redo() {
        cancel()
        guard let version = future.popLast() else { return }
        past.append(current)
        restore(version)
    }

    private var current: Version { Version(steps: steps, marks: state.marks, revision: revision) }

    private func restore(_ version: Version) {
        let old = state
        if version.steps != steps {
            let goesOn = version.steps.starts(with: steps)
            let source = goesOn ? Self.replay(Array(version.steps.dropFirst(steps.count)), on: state.source)
                : Self.replay(version.steps, on: original)
            state.source = source ?? state.source
        }
        steps = version.steps
        state.marks = version.marks
        revision = version.revision
        changed?(old)
    }
}
