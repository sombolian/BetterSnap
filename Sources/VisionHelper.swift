import AppKit
import CoreImage
import Vision

/// Does what needs a lot of memory in a short-lived copy of this program, so
/// that all of it goes back with the copy: the Vision framework for QR codes and
/// for cutting out a subject, and the model that reads the alphabets Apple's
/// reader doesn't know.
enum VisionHelper {
    private enum Job: Int32 { case codes, cutout, lines, prepare }
    private static let flag = "--vision-helper"
    /// Set once `main` has shown that it answers. Without that a copy would be
    /// a second app, and could start copies of its own.
    private static var isReady = false

    private struct Code: Codable {
        let text: String
        let box: CGRect
    }

    static func codes(in pixels: GrayPixels) async -> [(text: String, box: CGRect)] {
        guard let reply = await ask(.codes, pixels.bytes, pixels.width, pixels.height, readingBack: { $0.readDataToEndOfFile() }),
              let codes = try? JSONDecoder().decode([Code].self, from: reply) else { return [] }
        return codes.map { ($0.text, $0.box) }
    }

    /// The characters of each line, or nil when the model is not there. If the
    /// first `probe` lines hold nothing that needs it, the rest stay unread.
    static func lines(_ pixels: GrayPixels, _ lines: [CGRect], _ probe: Int) async -> [[SeenCharacter]]? {
        guard WideModel.isInstalled, let request = try? JSONEncoder().encode(LineRequest(lines: lines, probe: probe)),
              let reply = await ask(.lines, pixels.bytes, pixels.width, pixels.height, request, readingBack: { $0.readDataToEndOfFile() }),
              let read = try? JSONDecoder().decode([[SeenCharacter]].self, from: reply), read.count == lines.count else { return nil }
        return read
    }

    /// The first run after an update takes some seconds, because macOS compiles
    /// the model for this Mac once. Does that ahead of time, in the background.
    static func prepare() {
        guard isReady, WideModel.isInstalled, let pixel = PageBuffer(1) else { return }
        let key = "preparedBuild", build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        guard let build, UserDefaults.standard.string(forKey: key) != build else { return }
        Task.detached(priority: .background) {
            if await ask(.prepare, pixel, 1, 1, quality: .utility, readingBack: { $0.readDataToEndOfFile() }) != nil {
                UserDefaults.standard.set(build, forKey: key)
            }
        }
    }

    private struct LineRequest: Codable {
        let lines: [CGRect]
        let probe: Int
    }

    /// Nil when there is no clear subject. The size stays, so nothing jumps.
    static func cutout(_ image: CGImage) async -> CGImage? {
        let width = image.width, height = image.height, count = width * height * 4
        guard let pixels = PageBuffer(count), pixels.draw(image, width, height) else { return nil }
        return await ask(.cutout, pixels, width, height) { file in
            guard let result = PageBuffer(count), result.fill(from: file) else { return nil }
            return result.image(width, height)
        }.flatMap { $0 }
    }

    /// A copy that was started and waits for its picture.
    private final class Copy: @unchecked Sendable {
        let job: Job
        private let process = Process(), input = Pipe(), output = Pipe()

        init?(_ job: Job, _ quality: QualityOfService) {
            guard isReady, let program = Bundle.main.executableURL else { return nil }
            self.job = job
            process.executableURL = program
            process.arguments = [flag, String(job.rawValue)]
            process.qualityOfService = quality
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            // A copy that dies early must not take this process with it.
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            do { try process.run() } catch { return nil }
        }

        var isRunning: Bool { process.isRunning }

        /// Without a picture it ends by itself.
        func dismiss() { try? input.fileHandleForWriting.close() }

        /// The pixels go straight from their own memory into the pipe. Collecting
        /// them in a Data first left 50 MB of freed blocks behind.
        func answer<T>(_ pixels: PageBuffer, _ width: Int, _ height: Int, _ note: Data, _ read: (FileHandle) -> T) -> T? {
            let limit = DispatchWorkItem { [process] in if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: limit)
            defer { limit.cancel() }
            let writer = input.fileHandleForWriting
            let header = [job.rawValue, Int32(width), Int32(height), Int32(note.count)]
            try? writer.write(contentsOf: header.withUnsafeBytes { Data($0) } + note)
            pixels.use { bytes in
                try? writer.write(contentsOf: Data(bytesNoCopy: bytes, count: pixels.count, deallocator: .none))
            }
            try? writer.close()
            let reply = read(output.fileHandleForReading)
            process.waitUntilExit()
            return process.terminationStatus == 0 ? reply : nil
        }
    }

    /// Starting a program takes some milliseconds, so it happens here.
    private static let queue = DispatchQueue(label: "VisionHelper", qos: .userInitiated)
    private static var early: Copy?

    /// Starts loading the model before it is certain that it is needed.
    static func expectLines() {
        guard WideModel.isInstalled else { return }
        queue.async { if early?.isRunning != true { early = Copy(.lines, .userInitiated) } }
    }

    static func expectNothing() {
        queue.async {
            early?.dismiss()
            early = nil
        }
    }

    private static func ask<T>(_ job: Job, _ pixels: PageBuffer, _ width: Int, _ height: Int, _ note: Data = Data(),
                               quality: QualityOfService = .userInitiated, readingBack read: @escaping (FileHandle) -> T) async -> T? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: quality == .utility ? .utility : .userInitiated).async {
                let waiting = job == .lines ? queue.sync { () -> Copy? in
                    defer { early = nil }
                    return early?.isRunning == true ? early : nil
                } : nil
                continuation.resume(returning: (waiting ?? Copy(job, quality))?.answer(pixels, width, height, note, read))
            }
        }
    }

    // MARK: In the copy

    /// Call first in `main`. In the copy it does the job and exits.
    static func answerIfAsked() {
        guard CommandLine.arguments.contains(flag) else { isReady = true; return }
        // The system ends the copy after a minute, whatever happened to the app
        // that started it.
        alarm(60)
        // The model loads while the picture is still on its way.
        if CommandLine.arguments.last == String(Job.lines.rawValue) { WideModel.load() }
        let file = FileHandle.standardInput
        guard let header = try? file.read(upToCount: 16), header.count == 16 else { exit(1) }
        let numbers = header.withUnsafeBytes { raw in (0..<4).map { Int(raw.loadUnaligned(fromByteOffset: $0 * 4, as: Int32.self)) } }
        let width = numbers[1], height = numbers[2], noteLength = numbers[3]
        guard let job = Job(rawValue: Int32(numbers[0])), (1..<100_000).contains(width), (1..<200_000).contains(height),
              (0..<10_000_000).contains(noteLength), let note = noteLength == 0 ? Data() : try? file.read(upToCount: noteLength),
              note.count == noteLength,
              let pixels = PageBuffer(width * height * (job == .cutout ? 4 : 1)), pixels.fill(from: file) else { exit(1) }
        switch job {
        case .codes: answerCodes(pixels, width, height)
        case .cutout: answerCutout(pixels, width, height)
        case .lines: answerLines(GrayPixels(pixels, width, height), note)
        case .prepare: WideModel.warmUp()
        }
        exit(0)
    }

    private static func answerLines(_ pixels: GrayPixels, _ note: Data) {
        guard let request = try? JSONDecoder().decode(LineRequest.self, from: note),
              let read = WideReader.read(request.lines, probe: request.probe, with: { WideModel.read(pixels, $0) }),
              let reply = try? JSONEncoder().encode(read) else { exit(1) }
        FileHandle.standardOutput.write(reply)
    }

    private static func answerCodes(_ pixels: PageBuffer, _ width: Int, _ height: Int) {
        guard let image = pixels.image(width, height) else { exit(1) }
        let request = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let codes = (request.results ?? []).compactMap { code -> Code? in
            guard let text = code.payloadStringValue, !text.isEmpty else { return nil }
            return Code(text: text, box: image.pixels(code.boundingBox))
        }
        FileHandle.standardOutput.write((try? JSONEncoder().encode(codes)) ?? Data())
    }

    private static func answerCutout(_ pixels: PageBuffer, _ width: Int, _ height: Int) {
        guard let image = pixels.image(width, height) else { exit(1) }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil, let found = request.results?.first, !found.allInstances.isEmpty,
              let buffer = try? found.generateMaskedImage(ofInstances: found.allInstances, from: handler,
                                                          croppedToInstancesExtent: false) else { exit(1) }
        let masked = CIImage(cvPixelBuffer: buffer)
        guard let result = CIContext().createCGImage(masked, from: masked.extent),
              let reply = PageBuffer(pixels.count), reply.draw(result, width, height) else { exit(1) }
        reply.use { FileHandle.standardOutput.write(Data(bytesNoCopy: $0, count: reply.count, deallocator: .none)) }
    }
}

/// Pictures as plain bytes: one per pixel for grey, four for colour.
extension PageBuffer {
    private static let color = CGColorSpace(name: CGColorSpace.displayP3)!

    func draw(_ image: CGImage, _ width: Int, _ height: Int) -> Bool {
        use { bytes in
            guard count == width * height * 4,
                  let context = CGContext(data: bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: Self.color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
    }

    func fill(from file: FileHandle) -> Bool {
        use { bytes in
            var done = 0
            while done < count {
                let got = read(file.fileDescriptor, bytes + done, count - done)
                if got <= 0 { return false }
                done += got
            }
            return true
        }
    }

    /// Keeps this buffer alive as long as the picture lives.
    func image(_ width: Int, _ height: Int) -> CGImage? {
        let isGray = count == width * height
        let provider = use { bytes in
            CGDataProvider(dataInfo: Unmanaged.passRetained(self).toOpaque(), data: bytes, size: count) { owner, _, _ in
                owner.map { Unmanaged<PageBuffer>.fromOpaque($0).release() }
            }
        }
        guard let provider else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: isGray ? 8 : 32,
                       bytesPerRow: isGray ? width : width * 4, space: isGray ? CGColorSpaceCreateDeviceGray() : Self.color,
                       bitmapInfo: CGBitmapInfo(rawValue: isGray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
