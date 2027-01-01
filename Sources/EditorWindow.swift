import AppKit
import SwiftUI

/// One snip, open for editing.
final class EditorWindow: NSWindow, NSWindowDelegate, NSToolbarDelegate {
    let model: EditorModel
    var onClose: (() -> Void)?
    private let stage: EditorStage

    init(_ snip: Snip, services: SnipServices, styles: EditorStyles = .shared) {
        model = EditorModel(snip, services: services, styles: styles)
        stage = EditorStage(model: model)
        super.init(contentRect: CGRect(x: 0, y: 0, width: 800, height: 560),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = snip.appName ?? "Snip"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        isReleasedWhenClosed = false
        isRestorable = false
        tabbingMode = .disallowed
        animationBehavior = .none // the picture is wanted now
        collectionBehavior = [.fullScreenPrimary, .moveToActiveSpace]
        delegate = self

        let bar = NSToolbar(identifier: "editor")
        bar.delegate = self
        bar.displayMode = .iconOnly
        bar.allowsUserCustomization = false
        bar.centeredItemIdentifiers = [.tools]
        toolbar = bar
        toolbarStyle = .unified

        contentView = stage
        model.window = self
        contentMinSize = CGSize(width: 780, height: 340)
        place(snip.pointSize)
        initialFirstResponder = model.canvas
    }

    /// As large as the picture at true size, as far as the screen allows.
    private func place(_ picture: CGSize) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = (screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)).insetBy(dx: 24, dy: 24)
        let margin = EditorStage.margin
        let size = CGSize(width: min(visible.width, max(contentMinSize.width, picture.width + margin * 2)),
                          height: min(visible.height, max(contentMinSize.height, picture.height + margin * 2 + EditorStage.barHeight)))
        setFrame(CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                        width: size.width, height: size.height).integral, display: false)
    }

    func present() {
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
        // The snip was taken over another app, which is still in front.
        NSApp.activate(ignoringOtherApps: true)
        model.focus()
    }

    // MARK: Toolbar

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.new, .flexibleSpace, .tools, .flexibleSpace, .output]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        // The glass comes from the views, so the toolbar adds none of its own.
        item.isBordered = false
        switch id {
        case .new:
            item.view = NSHostingView(rootView: EditorNewButton { [weak model] in model?.services?.newSnip() })
            item.label = "New snip"
        case .tools:
            item.view = NSHostingView(rootView: EditorTools(model: model))
            item.label = "Tools"
        case .output:
            item.view = NSHostingView(rootView: EditorOutput(model: model))
            item.label = "Copy, save and share"
        default: return nil
        }
        item.visibilityPriority = .high
        return item
    }

    // MARK: Keys

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if attachedSheet == nil, event.modifierFlags.contains(.command), model.shortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { model.escape() }

    // MARK: Closing

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model.canvas.finishText()
        guard model.hasChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "Save the changes to this snip?"
        alert.informativeText = "Your changes will be lost if you don’t save or copy them."
        alert.addButton(withTitle: "Save…")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t save").hasDestructiveAction = true
        alert.beginSheetModal(for: self) { [weak self] answer in
            guard let self else { return }
            switch answer {
            case .alertFirstButtonReturn: self.model.save { self.close() }
            case .alertThirdButtonReturn: self.close()
            default: break
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        model.close()
        // The toolbar and its views keep the model, and with it the picture.
        toolbar = nil
        contentView = NSView()
        delegate = nil
        onClose?()
    }

    func windowDidResignKey(_ notification: Notification) { model.canvas.isPanning = false }
}

private extension NSToolbarItem.Identifier {
    static let new = Self("new"), tools = Self("tools"), output = Self("output")
}
