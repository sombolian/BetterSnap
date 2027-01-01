import AppKit
import SwiftUI

/// One short line on glass near the bottom of the screen, gone after two seconds.
final class Toast {
    private final class Model: ObservableObject {
        @Published var text = ""
        @Published var symbol = "checkmark"
        @Published var swatch: NSColor?
    }

    private struct Label: View {
        @ObservedObject var model: Model
        var body: some View {
            HStack(spacing: 9) {
                if let swatch = model.swatch {
                    Circle().fill(Color(nsColor: swatch)).frame(width: 15, height: 15)
                        .overlay { Circle().strokeBorder(.primary.opacity(0.25)) }
                } else {
                    Image(systemName: model.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                }
                Text(model.text).font(.system(size: 13, weight: .medium)).lineLimit(2).frame(maxWidth: 420)
                    .fixedSize()
            }
            .padding(.horizontal, 18).frame(minHeight: 40)
            .glassBar()
            .padding(28)
        }
    }

    private let model = Model()
    private let panel = FloatingPanel()
    private let host: NSHostingView<Label>
    private var hiding: DispatchWorkItem?

    init() {
        host = NSHostingView(rootView: Label(model: model))
        panel.contentView = host
        panel.ignoresMouseEvents = true
    }

    func show(_ text: String, symbol: String = "checkmark", swatch: NSColor? = nil) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? .main else { return }
        model.text = text
        model.symbol = symbol
        model.swatch = swatch
        let size = host.fittingSize, area = screen.visibleFrame
        panel.setFrame(NSRect(x: (area.midX - size.width / 2).rounded(), y: area.minY + 28, width: size.width, height: size.height), display: true)
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        fade(to: 1, 0.12)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        hiding?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.fade(to: 0, 0.2) { if self?.panel.alphaValue == 0 { self?.panel.orderOut(nil) } }
        }
        hiding = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func fade(to alpha: CGFloat, _ duration: TimeInterval, then done: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = alpha
        }, completionHandler: done)
    }
}
