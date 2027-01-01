import AppKit
import SwiftUI

/// Counts down a delayed snip at the top of the screen. A click cancels it.
final class CountdownPill {
    private final class Model: ObservableObject { @Published var seconds = 0 }

    private struct Label: View {
        @ObservedObject var model: Model
        var cancel: () -> Void
        var body: some View {
            Button(action: cancel) {
                Text("\(model.seconds)").font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                    .frame(width: 60, height: 60).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassBar()
            .help("Click to cancel").accessibilityLabel("Snip in \(model.seconds) seconds. Click to cancel.")
            .animation(.easeOut(duration: 0.15), value: model.seconds)
            .padding(24)
        }
    }

    private let model = Model()
    private let panel = FloatingPanel(level: .screenSaver)
    private var timer: Timer?
    var cancel: (() -> Void)?
    var isVisible: Bool { timer != nil }

    init() {
        let host = FirstMouseHostingView(rootView: Label(model: model) { [weak self] in self?.cancel?() })
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
    }

    func show(_ seconds: Int, then done: @escaping () -> Void) {
        hide()
        guard let display = CaptureDisplay.containing(ScreenSpace.flip(NSEvent.mouseLocation)) else { return }
        model.seconds = seconds
        let size = panel.frame.size
        let area = CGRect(x: display.frame.midX - size.width / 2, y: display.frame.minY + display.topInset - 10,
                          width: size.width, height: size.height)
        panel.setFrameOrigin(ScreenSpace.flip(area).origin)
        panel.orderFrontRegardless()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.model.seconds -= 1
            if self.model.seconds <= 0 { self.hide(); done() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        panel.orderOut(nil)
    }
}
