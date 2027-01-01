import AppKit
import SwiftUI

/// The glass bar at the top of the dimmed screen, as in Windows.
final class CaptureToolbar {
    enum Command {
        case mode(CaptureMode), fullScreen, repeatArea, delay(Int), close
    }

    final class Model: ObservableObject {
        @Published var mode = CaptureMode.area
    }

    private let model = Model()
    private let panel = FloatingPanel(level: NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1))
    private var menu: NSMenu?
    var perform: ((Command) -> Void)?

    init() {
        let content = Bar(model: model) { [weak self] in self?.perform?($0) } more: { [weak self] in self?.showMore() }
        let host = FirstMouseHostingView(rootView: content)
        panel.contentView = host
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setContentSize(host.fittingSize)
    }

    var frame: CGRect { panel.isVisible ? ScreenSpace.flip(panel.frame.insetBy(dx: Bar.margin, dy: Bar.margin)) : .zero }

    func show(on display: CaptureDisplay, mode: CaptureMode) {
        model.mode = mode
        let size = panel.frame.size
        let top = display.frame.minY + display.topInset + 14 - Bar.margin
        let area = CGRect(x: (display.frame.midX - size.width / 2).rounded(), y: top, width: size.width, height: size.height)
        panel.setFrameOrigin(ScreenSpace.flip(area).origin)
        panel.orderFrontRegardless()
    }

    func hide() {
        menu?.cancelTracking()
        panel.orderOut(nil)
    }

    func showMore() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionItem("Scrolling capture", "arrow.up.and.down.text.horizontal") { [weak self] in self?.perform?(.mode(.scrolling)) })
        menu.addItem(ActionItem("Repeat last area", "arrow.clockwise") { [weak self] in self?.perform?(.repeatArea) })
        let delay = NSMenuItem(title: "Delay", action: nil, keyEquivalent: "")
        delay.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        let times = NSMenu()
        for seconds in [3, 5, 10] {
            times.addItem(ActionItem("\(seconds) seconds") { [weak self] in self?.perform?(.delay(seconds)) })
        }
        delay.submenu = times
        menu.addItem(delay)
        menu.addItem(.separator())
        menu.addItem(ActionItem("Color picker", "eyedropper") { [weak self] in self?.perform?(.mode(.color)) })
        menu.addItem(ActionItem("Measure", "ruler") { [weak self] in self?.perform?(.mode(.measure)) })
        guard let host = panel.contentView else { return }
        self.menu = menu
        defer { self.menu = nil }
        let x = host.bounds.maxX - Bar.margin - Bar.trailingToMore
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: host.isFlipped ? host.bounds.maxY - Bar.margin + 6 : Bar.margin - 6), in: host)
    }

    private struct Bar: View {
        static let margin: CGFloat = 24
        static let trailingToMore: CGFloat = 92
        @ObservedObject var model: Model
        var perform: (Command) -> Void
        var more: () -> Void

        var body: some View {
            HStack(spacing: 2) {
                tool(.area, "Rectangle", "rectangle.dashed")
                tool(.window, "Window", "macwindow")
                button("Full screen", "desktopcomputer") { perform(.fullScreen) }
                tool(.freeform, "Freeform", "lasso")
                divider
                tool(.extractor, "Copy text", "text.viewfinder")
                tool(.record, "Record", "record.circle")
                button("More", "ellipsis", selected: [.scrolling, .color, .measure].contains(model.mode), action: more)
                divider
                button("Close", "xmark") { perform(.close) }
            }
            .padding(6)
            .glassBar()
            .padding(Self.margin)
            .fixedSize()
        }

        private var divider: some View {
            Rectangle().fill(.primary.opacity(0.16)).frame(width: 1, height: 20).padding(.horizontal, 5)
        }

        private func tool(_ mode: CaptureMode, _ name: String, _ symbol: String) -> some View {
            button(name, symbol, selected: model.mode == mode) { perform(.mode(mode)) }
        }

        private func button(_ name: String, _ symbol: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
            CaptureButton(name: name, symbol: symbol, selected: selected, action: action)
        }
    }
}

/// A symbol in a glass bar: quiet until pointed at, lit when it is the current mode.
struct CaptureButton: View {
    var name: String
    var symbol: String
    var selected = false
    var tint: Color = .primary
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 40, height: 36)
                .background(Capsule().fill(.primary.opacity(selected ? 0.24 : hovering ? 0.1 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, _ symbol: String? = nil, key: String = "", run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    }
    required init(coder: NSCoder) { fatalError("Not used") }
    @objc private func fire() { run() }
}
