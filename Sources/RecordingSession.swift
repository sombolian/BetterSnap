import AVFoundation
import ScreenCaptureKit
import SwiftUI

/// One recording, from the chosen area to the saved movie.
final class RecordingSession: NSObject, ObservableObject, SCStreamDelegate {
    enum Phase: Equatable { case ready, countdown(Int), starting, live, paused, saving, done }

    @Published private(set) var phase = Phase.ready
    @Published private(set) var seconds = 0
    let preferences: SnapPreferences

    private let area: CGRect
    private let display: CaptureDisplay
    private let region: RecordingRegion
    private let screens: CaptureScreens
    private let frame: RecordingFrame
    private var bar: RecordingBar?
    private var stream: SCStream?
    private var writer: RecordingWriter?
    private var file: URL?
    private var clock: Timer?
    private var elapsed: TimeInterval = 0
    private var resumedAt: TimeInterval = 0
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// The movie, or nil when it was cancelled.
    private let completion: (Result<URL, Error>?) -> Void

    init?(area: CGRect, display: CaptureDisplay, screens: CaptureScreens, preferences: SnapPreferences,
          completion: @escaping (Result<URL, Error>?) -> Void) {
        guard let region = RecordingRegion(area: area, on: display.frame, scale: display.scale) else { return nil }
        self.area = area.intersection(display.frame)
        self.display = display
        self.region = region
        self.screens = screens
        self.preferences = preferences
        self.completion = completion
        frame = RecordingFrame(area: self.area, display: display)
        super.init()
        bar = RecordingBar(session: self, area: self.area, display: display)
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (.default, NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                    if !CaptureDisplay.all.contains(display) { self?.interrupted() }
                }),
            (workspace, workspace.addObserver(
                forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.interrupted() })]
    }

    static var canRecordMicrophone: Bool { if #available(macOS 15.0, *) { true } else { false } }

    var isRecording: Bool { phase == .live || phase == .paused }

    private func interrupted() {
        if isRecording || phase == .starting { stop() } else if phase != .saving { cancel() }
    }

    // MARK: Controls

    func toggleMicrophone() {
        if preferences.settings.microphone { preferences.settings.microphone = false; return }
        let center = PermissionCenter.shared
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { preferences.settings.microphone = true; return }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async { if granted { self?.preferences.settings.microphone = true } }
            }
        } else { center.openSettings(.microphone) }
    }

    func start() {
        guard phase == .ready else { return }
        let settings = preferences.settings
        Task { @MainActor in
            if settings.countdown {
                for number in [3, 2, 1] {
                    phase = .countdown(number)
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard case .countdown = phase else { return }
                }
            }
            phase = .starting
            frame.dimsSurroundings = false
            do { try await record(settings) } catch { fail(error) }
        }
    }

    @MainActor private func record(_ settings: SnapSettings) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BetterSnap-\(UUID().uuidString).mp4")
        let microphone = settings.microphone && Self.canRecordMicrophone
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let writer = try RecordingWriter(url: url, region: region, frameRate: settings.frameRate,
                                         systemAudio: settings.systemAudio, microphone: microphone)
        writer.began = { [weak self] in self?.began() }
        file = url
        self.writer = writer

        let configuration = SCStreamConfiguration()
        configuration.sourceRect = region.source
        configuration.width = region.width
        configuration.height = region.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.frameRate))
        configuration.queueDepth = 6
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        configuration.showsCursor = true
        configuration.capturesAudio = settings.systemAudio
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.excludesCurrentProcessAudio = true
        if #available(macOS 15.0, *) {
            configuration.captureMicrophone = microphone
            configuration.showMouseClicks = settings.showsClicks
        }
        let stream = SCStream(filter: try await screens.filter(for: display.id), configuration: configuration, delegate: self)
        try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writer.queue)
        if settings.systemAudio { try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writer.queue) }
        if #available(macOS 15.0, *), microphone {
            try stream.addStreamOutput(writer, type: .microphone, sampleHandlerQueue: writer.queue)
        }
        self.stream = stream
        try await stream.startCapture()
        if phase == .saving { try? await stream.stopCapture() }
    }

    private func began() {
        guard phase == .starting else { return }
        phase = .live
        resumedAt = ProcessInfo.processInfo.systemUptime
        let clock = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, self.phase == .live else { return }
            let now = Int(self.elapsed + ProcessInfo.processInfo.systemUptime - self.resumedAt)
            if now != self.seconds { self.seconds = now }
        }
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
    }

    func togglePause() {
        if phase == .live {
            phase = .paused
            elapsed += ProcessInfo.processInfo.systemUptime - resumedAt
            writer?.pause()
        } else if phase == .paused {
            phase = .live
            resumedAt = ProcessInfo.processInfo.systemUptime
            writer?.resume()
        }
    }

    /// Before recording this cancels, during it saves.
    func stop() {
        switch phase {
        case .ready, .countdown: cancel()
        case .starting, .live, .paused: save()
        case .saving, .done: break
        }
    }

    func cancel() {
        guard phase != .saving, phase != .done else { return }
        let stream = stream
        Task { @MainActor in try? await stream?.stopCapture() }
        end(nil)
    }

    private func save() {
        phase = .saving
        clock?.invalidate()
        guard let writer, let file else { end(nil); return }
        let stream = stream, settings = preferences.settings
        let hasBoth = settings.systemAudio && settings.microphone && Self.canRecordMicrophone
        Task { @MainActor in
            do {
                async let closed: Void = writer.finish()
                try? await stream?.stopCapture()
                try await closed
                var movie = file
                if hasBoth, (try? await AVURLAsset(url: file).loadTracks(withMediaType: .audio).count) == 2 {
                    let mixed = file.deletingLastPathComponent().appendingPathComponent("BetterSnap-\(UUID().uuidString).mp4")
                    // An unmixed movie is still better than none.
                    if (try? await RecordingWriter.mixSound(of: file, into: mixed)) != nil {
                        try? FileManager.default.removeItem(at: file)
                        movie = mixed
                    }
                }
                let folder = URL(fileURLWithPath: settings.movieFolder, isDirectory: true)
                end(.success(try Self.move(movie, into: folder)))
            } catch { fail(error) }
        }
    }

    private static func move(_ movie: URL, into folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = SnipExport.name(for: Date(), prefix: "Recording")
        for number in 1...999 {
            let target = folder.appendingPathComponent(number == 1 ? name : "\(name) \(number)").appendingPathExtension("mp4")
            if FileManager.default.fileExists(atPath: target.path) { continue }
            try FileManager.default.moveItem(at: movie, to: target)
            return target
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private func fail(_ error: Error) {
        guard phase != .done else { return }
        let stream = stream
        Task { @MainActor in try? await stream?.stopCapture() }
        end(.failure(error))
    }

    private func end(_ result: Result<URL, Error>?) {
        guard phase != .done else { return }
        phase = .done
        clock?.invalidate()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        bar?.close()
        bar = nil
        frame.close()
        stream = nil
        writer = nil
        if case .success = result {} else if let file { try? FileManager.default.removeItem(at: file) }
        completion(result)
    }

    /// The user stopped it from the menu bar, or macOS did. Keep what there is.
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.interrupted() }
    }
}
