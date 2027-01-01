import Accelerate
import AppKit

enum Thumbnail {
    /// Fits in 240 × 180 points at Retina density.
    ///
    /// Core Graphics keeps the last 32 pictures it scaled, about 20 MB of them,
    /// for as long as the app runs. vImage keeps nothing and is faster.
    static func make(_ image: CGImage, fitting box: CGSize = CGSize(width: 480, height: 360)) -> CGImage {
        let factor = min(1, box.width / CGFloat(image.width), box.height / CGFloat(image.height))
        let width = max(1, (CGFloat(image.width) * factor).rounded()), height = max(1, (CGFloat(image.height) * factor).rounded())
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let bits = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard var format = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: space, bitmapInfo: bits) else { return image }
        // Mapped, not from malloc, which would keep the block after it is freed.
        let row = image.width * 4, length = row * image.height
        guard let memory = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), memory != MAP_FAILED else { return image }
        defer { munmap(memory, length) }
        var source = vImage_Buffer(data: memory, height: vImagePixelCount(image.height), width: vImagePixelCount(image.width), rowBytes: row)
        var target = vImage_Buffer()
        defer { free(target.data) }
        let none = vImage_Flags(kvImageNoFlags)
        guard vImageBuffer_InitWithCGImage(&source, &format, nil, image, vImage_Flags(kvImageNoAllocate)) == kvImageNoError,
              vImageBuffer_Init(&target, vImagePixelCount(height), vImagePixelCount(width), 32, none) == kvImageNoError,
              vImageScale_ARGB8888(&source, &target, nil, none) == kvImageNoError,
              let small = try? target.createCGImage(format: format) else { return image }
        return small
    }

    static func points(_ thumbnail: CGImage) -> NSImage {
        NSImage(cgImage: thumbnail, size: NSSize(width: thumbnail.width / 2, height: thumbnail.height / 2))
    }
}
