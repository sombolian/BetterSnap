import AVFoundation
import ScreenCaptureKit

/// Turns ScreenCaptureKit's samples into one MP4. Pausing leaves the stream
/// running and cuts the time out, so there are no parts to join later.
final class RecordingWriter: NSObject, SCStreamOutput, @unchecked Sendable {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let pixels: AVAssetWriterInputPixelBufferAdaptor
    private let sound: AVAssetWriterInput?
    private let voice: AVAssetWriterInput?
    let queue = DispatchQueue(label: "BetterSnap.recording", qos: .userInitiated)

    // Everything below belongs to `queue`.
    private var started = false
    private var finished = false
    private var cut = CMTime.zero
    private var pausedAt: CMTime?
    private var lastFrame: CVPixelBuffer?
    private var lastTime = CMTime.negativeInfinity
    /// Called once, on the main thread, when the first frame is in.
    var began: (() -> Void)?

    static var now: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    init(url: URL, region: RecordingRegion, frameRate: Int, systemAudio: Bool, microphone: Bool) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: region.width, AVVideoHeightKey: region.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: region.bitRate(at: frameRate),
                AVVideoExpectedSourceFrameRateKey: frameRate,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]])
        video.expectsMediaDataInRealTime = true
        pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        func audio(_ channels: Int) -> AVAssetWriterInput {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.aac(channels: channels))
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            return input
        }
        let writer = writer
        sound = systemAudio ? audio(2) : nil
        voice = microphone ? audio(1) : nil
        super.init()
        guard writer.startWriting() else { throw writer.error ?? CaptureProblem("The movie file couldn’t be created.") }
    }

    static func aac(channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channels,
         AVEncoderBitRateKey: channels == 1 ? 96_000 : 192_000]
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        add(sample, of: type)
    }

    /// On `queue`.
    func add(_ sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !finished, sample.isValid else { return }
        if type == .screen { addFrame(sample) }
        else if type == .audio { addAudio(sample, to: sound) }
        else { addAudio(sample, to: voice) }
    }

    private func addFrame(_ sample: CMSampleBuffer) {
        guard let facts = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              facts.first?[.status] as? Int == SCFrameStatus.complete.rawValue,
              let frame = sample.imageBuffer else { return }
        lastFrame = frame
        guard pausedAt == nil else { return }
        write(frame, at: sample.presentationTimeStamp)
    }

    private func write(_ frame: CVPixelBuffer, at time: CMTime) {
        let time = time - cut
        if !started {
            started = true
            writer.startSession(atSourceTime: time)
            DispatchQueue.main.async { self.began?(); self.began = nil }
        }
        guard time > lastTime, video.isReadyForMoreMediaData else { return }
        if pixels.append(frame, withPresentationTime: time) { lastTime = time }
    }

    private func addAudio(_ sample: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard started, pausedAt == nil, let input, input.isReadyForMoreMediaData else { return }
        if cut == .zero { input.append(sample); return }
        guard var timings = try? sample.sampleTimingInfos() else { return }
        for index in timings.indices { timings[index].presentationTimeStamp = timings[index].presentationTimeStamp - cut }
        if let shifted = try? CMSampleBuffer(copying: sample, withNewTiming: timings) { input.append(shifted) }
    }

    func pause() {
        queue.async { if self.pausedAt == nil { self.pausedAt = Self.now } }
    }

    func resume() {
        queue.async {
            guard let since = self.pausedAt else { return }
            let now = Self.now
            self.cut = self.cut + (now - since)
            self.pausedAt = nil
            // A still screen sends no new frame. Show what it looks like now.
            if let frame = self.lastFrame { self.write(frame, at: now) }
        }
    }

    /// Closes the file. Throws when nothing was filmed.
    func finish() async throws {
        let filmed: Bool = await withCheckedContinuation { done in
            queue.async {
                self.finished = true
                guard self.started, self.writer.status == .writing else { done.resume(returning: false); return }
                // The last frame stays up until the moment of the stop.
                let end = (self.pausedAt ?? Self.now) - self.cut
                if let frame = self.lastFrame, end > self.lastTime, self.video.isReadyForMoreMediaData {
                    self.pixels.append(frame, withPresentationTime: end)
                    self.lastTime = end
                }
                self.lastFrame = nil
                [self.video, self.sound, self.voice].compactMap { $0 }.forEach { $0.markAsFinished() }
                self.writer.endSession(atSourceTime: max(end, self.lastTime))
                done.resume(returning: true)
            }
        }
        guard filmed else {
            writer.cancelWriting()
            throw writer.error ?? CaptureProblem("Nothing was recorded.")
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CaptureProblem("The movie couldn’t be saved.") }
    }

    /// Browsers and chat apps play only a movie's first sound track. With both
    /// the Mac and the microphone recorded, they are mixed into one. The video
    /// is copied as it is.
    static func mixSound(of source: URL, into target: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let movie = try await asset.loadTracks(withMediaType: .video).first,
              let format = try await movie.load(.formatDescriptions).first else { throw CaptureProblem("The movie has no video.") }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: asset), writer = try AVAssetWriter(outputURL: target, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let frames = AVAssetReaderTrackOutput(track: movie, outputSettings: nil)
        let mix = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: aac(channels: 2))
        for output in [frames, mix] as [AVAssetReaderOutput] {
            output.alwaysCopiesSampleData = false
            reader.add(output)
        }
        [video, sound].forEach(writer.add)
        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? CaptureProblem("The sound couldn’t be mixed.")
        }
        writer.startSession(atSourceTime: .zero)
        async let copiedVideo: Void = Pump(from: frames, to: video, name: "video").run()
        async let copiedSound: Void = Pump(from: mix, to: sound, name: "sound").run()
        _ = await (copiedVideo, copiedSound)
        await writer.finishWriting()
        guard reader.status == .completed, writer.status == .completed else {
            throw reader.error ?? writer.error ?? CaptureProblem("The sound couldn’t be mixed.")
        }
    }

    /// Moves one track from the reader to the writer, as fast as the writer takes it.
    private struct Pump: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        let queue: DispatchQueue

        init(from output: AVAssetReaderOutput, to input: AVAssetWriterInput, name: String) {
            self.output = output
            self.input = input
            queue = DispatchQueue(label: "BetterSnap.mix." + name)
        }

        func run() async {
            await withCheckedContinuation { done in
                input.requestMediaDataWhenReady(on: queue) {
                    while input.isReadyForMoreMediaData {
                        guard let sample = output.copyNextSampleBuffer(), input.append(sample) else {
                            input.markAsFinished()
                            done.resume()
                            return
                        }
                    }
                }
            }
        }
    }
}
