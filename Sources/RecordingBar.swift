import SwiftUI

/// The tiny glass control beside the recorded area. It never appears in the movie.
final class RecordingBar {
    private let panel = FloatingPanel(level: NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1))
    private let area: CGRect
    private let limits: CGRect

    init(session: RecordingSession, area: CGRect, display: CaptureDisplay) {
        self.area = area
        limits = CGRect(x: display.frame.minX, y: display.frame.minY + display.topInset,
                        width: display.frame.width, height: display.frame.height - display.topInset).insetBy(dx: 8, dy: 8)
        let host = FirstMouseHostingView(rootView: Controls(session: session, preferences: session.preferences) { [weak self] size in
            self?.fit(size)
        })
        host.sizingOptions = []
        panel.contentView = host
        panel.isMovable = true
        panel.isMovableByWindowBackground = true
        fit(host.fittingSize)
        panel.orderFrontRegardless()
    }

    private var isPlaced = false

    /// Keeps its centre when the controls change, also after the user moved it.
    private func fit(_ size: CGSize) {
        guard size.width > 0, size != panel.frame.size else { return }
        let margin = Controls.margin
        if isPlaced {
            let old = panel.frame
            panel.setFrame(NSRect(x: (old.midX - size.width / 2).rounded(), y: (old.midY - size.height / 2).rounded(),
                                  width: size.width, height: size.height), display: true)
        } else {
            isPlaced = true
            let bar = CGSize(width: size.width - 2 * margin, height: size.height - 2 * margin)
            let origin = controlOrigin(size: bar, beside: area, within: limits)
            let rect = CGRect(origin: origin, size: bar).insetBy(dx: -margin, dy: -margin)
            panel.setFrame(ScreenSpace.flip(rect), display: true)
        }
    }

    func close() { panel.close() }

    private struct Controls: View {
        static let margin: CGFloat = 24
        @ObservedObject var session: RecordingSession
        @ObservedObject var preferences: SnapPreferences
        var resized: (CGSize) -> Void

        var body: some View {
            HStack(spacing: 2) { content }
                .padding(5)
                .frame(height: 44)
                .glassBar()
                .padding(Self.margin)
                .fixedSize()
                .background { GeometryReader { box in
                    Color.clear.onAppear { resized(box.size) }.onChange(of: box.size) { _, size in resized(size) }
                } }
        }

        @ViewBuilder private var content: some View {
            switch session.phase {
            case .ready:
                if RecordingSession.canRecordMicrophone {
                    CaptureButton(name: preferences.settings.microphone ? "Microphone on" : "Microphone off",
                              symbol: preferences.settings.microphone ? "mic.fill" : "mic.slash",
                              selected: preferences.settings.microphone) { session.toggleMicrophone() }
                }
                CaptureButton(name: preferences.settings.systemAudio ? "Mac sound on" : "Mac sound off",
                          symbol: preferences.settings.systemAudio ? "speaker.wave.2.fill" : "speaker.slash",
                          selected: preferences.settings.systemAudio) { preferences.settings.systemAudio.toggle() }
                Button { session.start() } label: {
                    HStack(spacing: 7) {
                        RecordDot(size: 11)
                        Text("Record").font(.system(size: 13, weight: .semibold))
                    }
                    .padding(.horizontal, 13).frame(height: 34).contentShape(Capsule())
                    .background(Capsule().fill(.primary.opacity(0.12)))
                }
                .buttonStyle(.plain).padding(.horizontal, 4)
                CaptureButton(name: "Cancel", symbol: "xmark") { session.cancel() }
            case .countdown(let number):
                Text("\(number)").font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText(countsDown: true)).frame(width: 44)
                    .animation(.easeOut(duration: 0.15), value: number)
                CaptureButton(name: "Cancel", symbol: "xmark") { session.cancel() }
            case .starting, .live, .paused:
                HStack(spacing: 8) {
                    RecordDot(size: 10).opacity(session.phase == .paused ? 0.35 : 1)
                    Text(Self.clock(session.seconds)).font(.system(size: 13, weight: .medium)).monospacedDigit()
                        .foregroundStyle(session.phase == .paused ? .secondary : .primary)
                }
                .padding(.leading, 12).padding(.trailing, 6)
                .accessibilityElement(children: .ignore).accessibilityLabel("Recording, \(Self.clock(session.seconds))")
                CaptureButton(name: session.phase == .paused ? "Resume" : "Pause",
                          symbol: session.phase == .paused ? "play.fill" : "pause.fill") { session.togglePause() }
                CaptureButton(name: "Stop", symbol: "stop.fill") { session.stop() }
            case .saving, .done:
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small)
                    Text("Saving").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
            }
        }

        private static func clock(_ seconds: Int) -> String {
            let tail = String(format: "%02d:%02d", seconds / 60 % 60, seconds % 60)
            return seconds >= 3600 ? "\(seconds / 3600):" + tail : tail
        }
    }
}

/// Drawn as a picture: glass lightens plain shapes, which turns red into pink.
private struct RecordDot: View {
    var size: CGFloat
    private static let image = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: rect).fill()
        return true
    }
    var body: some View { Image(nsImage: Self.image).resizable().frame(width: size, height: size).accessibilityHidden(true) }
}

/// A thin outline around an area that is being recorded or scrolled. The
/// pointer passes through it.
final class RecordingFrame {
    private let panel = FloatingPanel(level: .screenSaver)
    private let shade = CAShapeLayer()

    var dimsSurroundings = true { didSet { shade.isHidden = !dimsSurroundings } }

    init(area: CGRect, display: CaptureDisplay) {
        let view = NSView(frame: CGRect(origin: .zero, size: display.frame.size))
        let root = CALayer()
        root.isGeometryFlipped = true
        root.frame = view.bounds
        view.wantsLayer = true
        view.layer?.addSublayer(root)
        let hole = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        let path = CGMutablePath(rect: view.bounds, transform: nil)
        path.addRect(hole)
        shade.path = path
        shade.fillRule = .evenOdd
        shade.fillColor = CGColor(gray: 0, alpha: 0.42)
        root.addSublayer(shade)
        let line = CALayer()
        line.frame = hole.insetBy(dx: -1.5, dy: -1.5)
        line.borderWidth = 1.5
        line.borderColor = CGColor(gray: 1, alpha: 1)
        line.shadowOpacity = 0.5
        line.shadowRadius = 1.5
        line.shadowOffset = .zero
        root.addSublayer(line)
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.setFrame(ScreenSpace.flip(display.frame), display: false)
        panel.contentView = view
        panel.orderFrontRegardless()
    }

    func close() { panel.close() }
}
