import AppKit

func makeSnipEditor(services: SnipServices) -> SnipEditorPresenting { EditorPresenter(services: services) }

/// Keeps one window per open snip.
final class EditorPresenter: SnipEditorPresenting {
    private weak var services: SnipServices?
    private var windows = [UUID: EditorWindow]()

    init(services: SnipServices) { self.services = services }

    func prewarm() { TextReader.shared.prewarm() }

    func prepareText(_ snip: Snip) { TextReader.shared.read(snip.image) }

    func readText(_ snip: Snip, done: @escaping (String?) -> Void) {
        TextReader.shared.read(snip.image) { done($0.isEmpty ? nil : $0.string()) }
    }

    func open(_ snip: Snip) { window(for: snip)?.present() }

    func openText(_ snip: Snip) {
        guard let window = window(for: snip) else { return }
        window.present()
        window.model.enterText(asRoot: true)
    }

    func combine(_ snips: [Snip]) {
        guard let first = snips.first, let window = window(for: first) else { return }
        window.present()
        if snips.count > 1 { window.model.startCombining(snips.dropFirst().map(\.image)) }
    }

    private func window(for snip: Snip) -> EditorWindow? {
        if let open = windows[snip.id] { return open }
        guard let services else { return nil }
        let window = EditorWindow(snip, services: services)
        if windows.isEmpty { services.editorsChanged(open: true) }
        windows[snip.id] = window
        window.onClose = { [weak self] in
            guard let self else { return }
            self.windows[snip.id] = nil
            if self.windows.isEmpty { self.services?.editorsChanged(open: false) }
        }
        // So text mode is instant once it is asked for.
        prepareText(snip)
        return window
    }

    var hasUnsavedWork: Bool { windows.values.contains { $0.model.hasChanges } }

    func closeAll() { windows.values.forEach { $0.close() } }

    func showUnsavedWork() {
        guard let window = windows.values.first(where: \.model.hasChanges) else { return }
        window.present()
        window.performClose(nil)
    }
}
