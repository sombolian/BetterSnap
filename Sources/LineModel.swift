import Accelerate
import Metal

/// The file with the weights of the reader (PG-OCR Multilingual v1, Apache-2.0),
/// written by Tools/convert.py. Most weights are stored in 8 bits.
struct LineModel {
    let characters: [Character]
    private let file: Data
    private let tensors: [String: Tensor]
    private let start: Int

    private struct Tensor: Decodable {
        let name: String, kind: String, shape: [Int], scale: Float, offset: Int
    }

    private struct Index: Decodable {
        let characters: [String], tensors: [Tensor]
    }

    init?(_ url: URL) {
        guard let file = try? Data(contentsOf: url, options: .alwaysMapped), file.count > 12,
              file.prefix(8) == Data("BSLR0001".utf8) else { return nil }
        let length = Int(file.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self) })
        guard file.count > 12 + length, let index = try? JSONDecoder().decode(Index.self, from: file[12..<(12 + length)]) else { return nil }
        start = 12 + length
        self.file = file
        characters = index.characters.map { Character($0) }
        tensors = Dictionary(index.tensors.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        // A file cut short would otherwise be read past its end.
        for tensor in index.tensors {
            let count = tensor.shape.reduce(1, *) * (["f32": 4, "f16": 2][tensor.kind] ?? 1)
            guard tensor.offset >= 0, start + tensor.offset + count <= file.count else { return nil }
        }
    }

    func shape(_ name: String) -> [Int] { tensors[name]!.shape }

    /// The weights as 16-bit numbers in memory the GPU reads directly.
    func buffer(_ name: String, on device: MTLDevice) -> MTLBuffer? {
        let tensor = tensors[name]!, count = tensor.shape.reduce(1, *)
        guard let buffer = device.makeBuffer(length: count * 2, options: .storageModeShared) else { return nil }
        file.withUnsafeBytes { all in
            let from = all.baseAddress! + start + tensor.offset, to = buffer.contents()
            func narrow(_ values: UnsafeRawPointer, _ count: Int, _ to: UnsafeMutableRawPointer) {
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: values), height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
                var target = vImage_Buffer(data: to, height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
                vImageConvert_PlanarFtoPlanar16F(&source, &target, vImage_Flags(kvImageDoNotTile))
            }
            switch tensor.kind {
            case "f16": memcpy(to, from, count * 2)
            case "f32": narrow(from, count, to)
            default:
                var scale = tensor.scale
                let block = 16384, values = UnsafeMutablePointer<Float>.allocate(capacity: block)
                defer { values.deallocate() }
                for at in stride(from: 0, to: count, by: block) {
                    let n = min(block, count - at)
                    vDSP_vflt8(from.assumingMemoryBound(to: Int8.self) + at, 1, values, 1, vDSP_Length(n))
                    vDSP_vsmul(values, 1, &scale, values, 1, vDSP_Length(n))
                    narrow(values, n, to + at * 2)
                }
            }
        }
        return buffer
    }
}
