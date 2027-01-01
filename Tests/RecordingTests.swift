import AVFoundation
import ScreenCaptureKit

/// The movie file, made from invented frames and tones.
@main
struct RecordingTests {
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent("BetterSnapTests-\(UUID().uuidString)", isDirectory: true)

    static func main() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        region()
        control()
        try await pausing()
        try await mixing()
        print("Recording tests passed")
    }

    static func region() {
        let display = CGRect(x: -1920, y: 400, width: 1920, height: 1080)
        let part = RecordingRegion(area: CGRect(x: -1820, y: 500, width: 501, height: 301), on: display, scale: 2)!
        precondition(part.source == CGRect(x: 100, y: 100, width: 501, height: 301))
        precondition(part.width == 1002 && part.height == 602)
        let odd = RecordingRegion(area: CGRect(x: -1820, y: 500, width: 501, height: 301), on: display, scale: 1)!
        precondition(odd.width == 500 && odd.height == 300, "H.264 needs even sides")
        let large = CGRect(x: 0, y: 0, width: 3008, height: 1692)
        let full = RecordingRegion(area: large, on: large, scale: 2)!
        precondition(full.width <= 4096 && full.height <= 2304 && abs(Double(full.width) / Double(full.height) - 3008 / 1692) < 0.01)
        precondition(RecordingRegion(area: CGRect(x: -1920, y: 400, width: 20, height: 20), on: display, scale: 2) == nil)
    }

    static func control() {
        let limits = CGRect(x: 0, y: 40, width: 1000, height: 700), size = CGSize(width: 200, height: 44)
        let middle = CGRect(x: 300, y: 200, width: 400, height: 200)
        precondition(controlOrigin(size: size, beside: middle, within: limits) == CGPoint(x: 400, y: 412), "below")
        let low = CGRect(x: 0, y: 500, width: 100, height: 230)
        precondition(controlOrigin(size: size, beside: low, within: limits) == CGPoint(x: 0, y: 444), "above, and never off the side")
        let inside = controlOrigin(size: size, beside: CGRect(x: 0, y: 0, width: 1000, height: 780), within: limits)
        precondition(limits.contains(CGRect(origin: inside, size: size)), "inside when there is no other room")
    }

    static func frame(_ gray: UInt8, at time: CMTime) -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        memset(CVPixelBufferGetBaseAddress(buffer!)!, Int32(gray), CVPixelBufferGetDataSize(buffer!))
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        let format = try! CMVideoFormatDescription(imageBuffer: buffer!)
        let sample = try! CMSampleBuffer(imageBuffer: buffer!, formatDescription: format,
                                         sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid))
        // ScreenCaptureKit marks whole frames like this.
        let facts = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as! [NSMutableDictionary]
        facts[0][SCStreamFrameInfo.status.rawValue] = SCFrameStatus.complete.rawValue
        return sample
    }

    /// A second of film, a pause, another second: the movie has two.
    static func pausing() async throws {
        let url = root.appendingPathComponent("pause.mp4")
        let size = RecordingRegion(area: CGRect(x: 0, y: 0, width: 64, height: 48), on: CGRect(x: 0, y: 0, width: 640, height: 480), scale: 1)!
        let writer = try RecordingWriter(url: url, region: size, frameRate: 30, systemAudio: false, microphone: false)
        func film(_ gray: UInt8, frames: Int) async throws {
            for _ in 0..<frames {
                writer.queue.sync { writer.add(frame(gray, at: RecordingWriter.now), of: .screen) }
                try await Task.sleep(nanoseconds: 33_000_000)
            }
        }
        try await film(30, frames: 30)
        writer.pause()
        try await film(120, frames: 30)
        writer.resume()
        try await film(220, frames: 30)
        try await writer.finish()

        let movie = AVURLAsset(url: url), length = try await movie.load(.duration).seconds
        precondition(abs(length - 2.1) < 0.4, "the pause is cut out, got \(length)")
        let images = AVAssetImageGenerator(asset: movie)
        images.requestedTimeToleranceBefore = .zero
        images.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 20)
        func gray(_ second: Double) async throws -> CGFloat {
            let image = try await images.image(at: CMTime(seconds: second, preferredTimescale: 600)).image
            return NSBitmapImageRep(cgImage: image).colorAt(x: 30, y: 20)!.usingColorSpace(.sRGB)!.redComponent
        }
        let before = try await gray(0.5), after = try await gray(length - 0.4)
        precondition(before < 0.25 && after > 0.75, "both sides of the pause are there, got \(before) and \(after)")

        // Nothing filmed is an error, not an empty movie.
        let none = try RecordingWriter(url: root.appendingPathComponent("none.mp4"), region: size, frameRate: 30, systemAudio: false, microphone: false)
        do { try await none.finish(); preconditionFailure("expected an error") } catch {}
    }

    /// Two sound tracks in, one out, both still audible, the video untouched.
    static func mixing() async throws {
        let source = root.appendingPathComponent("two.mp4"), target = root.appendingPathComponent("one.mp4")
        let writer = try AVAssetWriter(outputURL: source, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 48])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        let tones = [2, 1].map { AVAssetWriterInput(mediaType: .audio, outputSettings: RecordingWriter.aac(channels: $0)) }
        ([video] + tones).forEach(writer.add)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<30 {
            for (track, input) in tones.enumerated() where index % 3 == 0 {
                while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
                input.append(tone([440, 1320][track], block: index / 3))
            }
            while !video.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            pixels.append(frame(UInt8(index * 8), at: .zero).imageBuffer!, withPresentationTime: CMTime(value: Int64(index), timescale: 30))
        }
        ([video] + tones).forEach { $0.markAsFinished() }
        await writer.finishWriting()
        precondition(writer.status == .completed, "\(String(describing: writer.error))")

        try await RecordingWriter.mixSound(of: source, into: target)
        let movie = AVURLAsset(url: target)
        let sound = try await movie.loadTracks(withMediaType: .audio), film = try await movie.loadTracks(withMediaType: .video)
        precondition(sound.count == 1 && film.count == 1)
        let length = try await movie.load(.duration).seconds
        precondition(abs(length - 1) < 0.1)
        for pitch in [440.0, 1320] {
            let strength = try loudness(of: pitch, in: sound[0], movie)
            precondition(strength > 0.05, "\(pitch) Hz got lost, \(strength)")
        }
    }

    static func tone(_ pitch: Double, block: Int) -> CMSampleBuffer {
        let count = 4800, start = block * count
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: true)!
        var samples = (0..<count).map { Float(sin(Double(start + $0) / 48_000 * pitch * 2 * .pi) * 0.3) }
        var data: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 4, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: count * 4, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &data)
        CMBlockBufferReplaceDataBytes(with: &samples, blockBuffer: data!, offsetIntoDestination: 0, dataLength: count * 4)
        return try! CMSampleBuffer(dataBuffer: data!, formatDescription: format.formatDescription, numSamples: count,
                                   presentationTimeStamp: CMTime(value: Int64(start), timescale: 48_000), packetDescriptions: [])
    }

    static func loudness(of pitch: Double, in track: AVAssetTrack, _ asset: AVAsset) throws -> Double {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 48_000])
        reader.add(output)
        reader.startReading()
        var cosine = 0.0, sine = 0.0, count = 0
        while let sample = output.copyNextSampleBuffer() {
            try sample.dataBuffer!.withUnsafeMutableBytes { raw in
                for value in raw.bindMemory(to: Float.self) {
                    let angle = Double(count) / 48_000 * pitch * 2 * .pi
                    cosine += Double(value) * cos(angle); sine += Double(value) * sin(angle); count += 1
                }
            }
        }
        return 2 * hypot(cosine, sine) / Double(max(count, 1))
    }
}
