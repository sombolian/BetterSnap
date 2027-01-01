import AppKit
import ImageIO
import UniformTypeIdentifiers

extension SnapFormat {
    var type: UTType { self == .jpeg ? .jpeg : .png }
}

/// Names, encodes and writes pictures.
enum SnipExport {
    static func name(for date: Date, prefix: String = "Snip") -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return prefix + " " + format.string(from: date)
    }

    /// Carries the display's colour profile and its density, so a Retina snip
    /// pastes at the size it had on screen.
    ///
    /// Written to a file that is deleted at once and only stays mapped. Growing
    /// the same bytes in memory left about 15 MB of holes in the app for good.
    static func encode(_ image: CGImage, scale: CGFloat, as format: SnapFormat) -> Data? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("BetterSnap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        guard let writer = CGImageDestinationCreateWithURL(file as CFURL, format.type.identifier as CFString, 1, nil) else { return nil }
        let picture = format == .jpeg ? flattened(image) : image
        CGImageDestinationAddImage(writer, picture, [
            kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale,
            kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(writer) ? try? Data(contentsOf: file, options: .alwaysMapped) : nil
    }

    /// JPEG has no transparency. Clear parts become white, not black.
    private static func flattened(_ image: CGImage) -> CGImage {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(all)
        context.draw(image, in: all)
        return context.makeImage() ?? image
    }

    /// Never replaces an existing file.
    static func write(_ data: Data, named name: String, ext: String, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for number in 1...999 {
            let url = folder.appendingPathComponent(number == 1 ? name : "\(name) \(number)").appendingPathExtension(ext)
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Decoded into a bitmap of its own. The one ImageIO makes would come from
    /// malloc, which keeps such large blocks after they are freed.
    static func load(_ url: URL) -> (image: CGImage, scale: CGFloat)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let file = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let density = facts?[kCGImagePropertyDPIWidth] as? CGFloat ?? 72
        let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(file.alphaInfo)
        let context = CGContext(data: nil, width: file.width, height: file.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: file.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: (isOpaque ? CGImageAlphaInfo.noneSkipFirst : .premultipliedFirst).rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.interpolationQuality = .none
        context?.draw(file, in: CGRect(x: 0, y: 0, width: file.width, height: file.height))
        return (context?.makeImage() ?? file, max(1, (density / 72).rounded()))
    }
}

/// A snip's PNG, encoded once in the background and shared by the clipboard,
/// the recent snips, the saved file and drags.
final class SnipPNG: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "BetterSnap.encode", qos: .userInitiated, attributes: .concurrent)

    private let lock = NSLock(), group = DispatchGroup()
    private let scale: CGFloat
    /// Let go as soon as it is encoded: a full screen takes 24 MB, its PNG about one.
    private var image: CGImage?
    private var hasStarted = false
    private var bytes: Data?

    init(_ image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
    }

    private func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !hasStarted else { return }
        hasStarted = true
        group.enter()
        Self.queue.async {
            autoreleasepool { self.bytes = self.image.flatMap { SnipExport.encode($0, scale: self.scale, as: .png) } }
            self.image = nil
            self.group.leave()
        }
    }

    /// Waits for the encoder if it is still busy: about 40 ms for a full Retina display.
    var data: Data? { start(); group.wait(); return bytes }

    func whenReady(on queue: DispatchQueue = .main, _ work: @escaping (Data) -> Void) {
        start()
        group.notify(queue: queue) { if let bytes = self.bytes { work(bytes) } }
    }
}
