import AppKit
import ScreenCaptureKit
import SwiftUI
import VideoToolbox

/// Scrolls through the chosen area and joins what it sees into one tall picture.
///
/// With Accessibility the page scrolls by itself. Without it, the user scrolls
/// and the picture grows along.
final class ScrollingSession: ObservableObject {
    @Published private(set) var height = 0
    @Published private(set) var hint = ""
    @Published private(set) var isFinishing = false

    private let area: CGRect
    private let display: CaptureDisplay
    private let screens: CaptureScreens
    private let hotKeys: SnapHotKeys
    private let frame: RecordingFrame
    private let panel = FloatingPanel(level: NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1))
    private let worker: Worker
    private var task: Task<Void, Never>?
    /// The picture, nil when cancelled, or what went wrong.
    private let completion: (Result<Snip, Error>?) -> Void
    private var isOver = false

    init(area: CGRect, display: CaptureDisplay, screens: CaptureScreens, hotKeys: SnapHotKeys,
         completion: @escaping (Result<Snip, Error>?) -> Void) {
        self.area = area.intersection(display.frame)
        self.display = display
        self.screens = screens
        self.hotKeys = hotKeys
        worker = Worker(scale: display.scale)
        self.completion = completion
        frame = RecordingFrame(area: self.area, display: display)
        let host = FirstMouseHostingView(rootView: Bar(session: self))
        panel.contentView = host
        let margin = Bar.margin, full = host.fittingSize
        let size = CGSize(width: full.width - 2 * margin, height: full.height - 2 * margin)
        let limits = CGRect(x: display.frame.minX, y: display.frame.minY + display.topInset,
                            width: display.frame.width, height: display.frame.height - display.topInset).insetBy(dx: 8, dy: 8)
        let origin = controlOrigin(size: size, beside: self.area, within: limits)
        panel.setFrame(ScreenSpace.flip(CGRect(origin: origin, size: size).insetBy(dx: -margin, dy: -margin)), display: true)
        panel.orderFrontRegardless()
        hotKeys.escape = { [weak self] in self?.cancel() }
    }

    func start() {
        guard area.width >= 60, area.height >= 100 else {
            end(.failure(CaptureProblem("Choose a taller area to scroll.")))
            return
        }
        task = Task { @MainActor in
            do { try await run() } catch is CancellationError {} catch {
                if height > 0 { finish() } else { end(.failure(error)) }
            }
        }
    }

    // MARK: Capturing

    @MainActor private func run() async throws {
        let filter = try await screens.filter(for: display.id)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        configuration.width = Int((area.width * display.scale).rounded())
        configuration.height = Int((area.height * display.scale).rounded())
        configuration.captureResolution = .best
        configuration.showsCursor = false
        func shoot() async throws -> CGImage {
            try Task.checkCancellation()
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        }

        let target = CGPoint(x: area.midX, y: area.midY)
        let window = CaptureWindow.onScreen().first { $0.frame.contains(target) }
        var automatic = CGPreflightPostEventAccess() && window != nil
        hint = automatic ? "Scrolling" : "Scroll down slowly"
        // Every part of the page is seen twice, also between a header and a footer
        // that stay in place, so that a scroll bar over it can be left out.
        var step = (area.height * 0.38).rounded()
        _ = await add(try await shoot(), expecting: nil)

        var still = 0, lost = 0
        while automatic {
            try Task.checkCancellation()
            // Something else is in front now, and must not be scrolled. It may only
            // be passing, like a notification.
            var waited = 0
            while CaptureWindow.onScreen().first(where: { $0.frame.contains(target) })?.id != window?.id {
                hint = "Paused"
                waited += 1
                if waited > 40 { finish(); return }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            hint = "Scrolling"
            Self.scroll(at: target, by: step)
            let shot = try await settled(shoot)
            switch await add(shot, expecting: Int(step * display.scale)) {
            case .added: still = 0; lost = 0
            case .duplicate:
                still += 1
                // Give a page that loads more at its end one more chance.
                if still < 2 { try await Task.sleep(nanoseconds: 350_000_000) }
                else if height > configuration.height {
                    // One more look, once the scroll bar has faded.
                    try await Task.sleep(nanoseconds: 400_000_000)
                    _ = await add(try await shoot(), expecting: nil)
                    finish()
                    return
                } else { automatic = false }
            case .noMatch:
                // Too far, or the page is still moving. Go back and take smaller steps.
                lost += 1
                if lost > 3 {
                    if height > configuration.height { finish(); return }
                    automatic = false
                    continue
                }
                Self.scroll(at: target, by: -step)
                step = max(24, (step / 2).rounded())
                _ = try await settled(shoot)
            case .limit: finish(); return
            case .first, .invalid: break
            }
        }

        hint = "Scroll down slowly"
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        let frames = ScreenFrames(filter: filter, configuration: configuration)
        defer { frames.stop() }
        for await frame in try await frames.start() {
            try Task.checkCancellation()
            switch await add(frame, expecting: nil) {
            case .added: hint = "Scroll down slowly"
            case .noMatch: hint = "Scroll back up a little"
            case .limit: finish(); return
            default: break
            }
        }
    }

    /// Waits until two pictures in a row are the same, for smooth scrolling.
    @MainActor private func settled(_ shoot: () async throws -> CGImage) async throws -> CGImage {
        try await Task.sleep(nanoseconds: 50_000_000)
        var last = try await shoot()
        for _ in 0..<12 {
            try await Task.sleep(nanoseconds: 16_000_000)
            let next = try await shoot()
            if await worker.same(last, next) { return next }
            last = next
        }
        return last
    }

    @MainActor private func add(_ image: CGImage, expecting distance: Int?) async -> ScrollStitcher.Step {
        let (step, height) = await worker.add(image, distance)
        if height != self.height { self.height = height }
        return step
    }

    /// macOS sends a scroll to the window under the pointer, and moves the pointer
    /// there. It is put back at once, so the user can reach the Done button.
    private static func scroll(at point: CGPoint, by points: CGFloat) {
        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0
        guard let pointer = CGEvent(source: nil)?.location,
              let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1,
                                  wheel1: Int32(-points), wheel2: 0, wheel3: 0) else { return }
        event.location = point
        event.flags = []
        event.post(tap: .cghidEventTap)
        CGWarpMouseCursorPosition(pointer)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// Matching and joining stay off the main thread.
    private actor Worker {
        private let stitcher: ScrollStitcher
        init(scale: CGFloat) { stitcher = ScrollStitcher(scale: scale) }
        func add(_ image: CGImage, _ distance: Int?) -> (ScrollStitcher.Step, Int) {
            (stitcher.append(image, suggestedDistance: distance), stitcher.height)
        }
        func image() -> CGImage? { stitcher.image() }
        func same(_ a: CGImage, _ b: CGImage) -> Bool {
            guard let a = a.dataProvider?.data, let b = b.dataProvider?.data else { return false }
            return a == b
        }
    }

    // MARK: Ending

    func finish() {
        guard !isFinishing, !isOver else { return }
        isFinishing = true
        task?.cancel()
        let app = CaptureWindow.onScreen().first { $0.frame.contains(CGPoint(x: area.midX, y: area.midY)) }?.appName
        Task { @MainActor in
            guard let image = await worker.image() else { end(nil); return }
            end(.success(Snip(image: image, scale: display.scale, appName: app)))
        }
    }

    func cancel() { end(nil) }

    private func end(_ result: Result<Snip, Error>?) {
        guard !isOver else { return }
        isOver = true
        task?.cancel()
        hotKeys.escape = nil
        frame.close()
        panel.close()
        completion(result)
    }

    private struct Bar: View {
        static let margin: CGFloat = 24
        @ObservedObject var session: ScrollingSession

        var body: some View {
            HStack(spacing: 2) {
                Text(session.hint).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    .frame(width: 150, alignment: .leading).padding(.leading, 14)
                Text(session.height > 0 ? "\(session.height) px" : "").font(.system(size: 13)).monospacedDigit()
                    .foregroundStyle(.secondary).frame(width: 74, alignment: .trailing).padding(.trailing, 6)
                CaptureButton(name: "Done", symbol: "checkmark") { session.finish() }
                CaptureButton(name: "Cancel", symbol: "xmark") { session.cancel() }
            }
            .padding(5).frame(height: 44)
            .glassBar()
            .padding(Self.margin)
            .fixedSize()
        }
    }
}

/// Every new picture of an area while the user scrolls it. A page that stands
/// still sends none, so waiting costs nothing.
private final class ScreenFrames: NSObject, SCStreamOutput {
    private let stream: SCStream
    private let queue = DispatchQueue(label: "BetterSnap.scroll", qos: .userInitiated)
    private var send: AsyncStream<CGImage>.Continuation?

    init(filter: SCContentFilter, configuration: SCStreamConfiguration) {
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
    }

    func start() async throws -> AsyncStream<CGImage> {
        let images = AsyncStream<CGImage>(bufferingPolicy: .bufferingNewest(6)) { send = $0 }
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        return images
    }

    func stop() {
        send?.finish()
        stream.stopCapture { _ in }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        var image: CGImage?
        guard let facts = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              facts.first?[.status] as? Int == SCFrameStatus.complete.rawValue, let pixels = sample.imageBuffer,
              VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image) == noErr, let image else { return }
        send?.yield(image)
    }
}
