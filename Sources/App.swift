import AppKit
import SwiftUI

@main
struct Main {
    static func main() {
        VisionHelper.answerIfAsked()
        let app = SnapApp()
        BetterApp.run(app)
    }
}

final class SnapApp: BetterApp {
    let preferences = SnapPreferences()
    let hotKeys = SnapHotKeys()
    lazy var capture = CaptureController(hotKeys: hotKeys)
    lazy var recents = RecentSnips()
    lazy var preview = PreviewCard()
    lazy var pins = Pinboard()
    lazy var toaster = Toast()
    private lazy var uploader = SnipUploader()
    private lazy var editor: SnipEditorPresenting = makeSnipEditor(services: self)
    private(set) var recording: RecordingSession?
    private(set) var scrolling: ScrollingSession?

    override var info: AppInfo {
        let shortcut = preferences.settings.shortcuts[.area]?.label
        return AppInfo(
            name: "BetterSnap",
            tagline: "Snip any part of the screen, copy its text, or record it.",
            howTo: shortcut.map { "Press \($0) to snip. Open BetterSnap again to find your recent snips." }
                ?? "Open BetterSnap to take a snip and to find your recent ones.",
            needs: [
                PermissionNeed(permission: .screen, reason: "Take pictures of the screen."),
                PermissionNeed(permission: .accessibility, reason: "Scroll by itself in scrolling captures.", required: false),
                PermissionNeed(permission: .microphone, reason: "Add your voice to recordings.", required: false)])
    }

    override func makePages() -> [SettingsPage] {
        [SettingsPage("Snips", symbol: "photo.on.rectangle") {
            SnipsPage(recents: recents, preferences: preferences,
                      newSnip: { [weak self] in self?.newSnip() },
                      open: { [weak self] in self?.open($0) },
                      menu: { [weak self] in self?.actions(for: $0) ?? [] },
                      drag: { [weak self] in self?.dragProvider(for: $0) ?? NSItemProvider() })
         },
         SettingsPage("General", symbol: "gearshape") {
            GeneralPage(preferences: preferences) { [weak self] in self?.recents.clear() }
         },
         SettingsPage("Capture", symbol: "viewfinder") { CapturePage(preferences: preferences) },
         SettingsPage("Recording", symbol: "record.circle") { RecordingPage(preferences: preferences) }]
    }

    // MARK: Lifecycle

    override func launch() {
        capture.finished = { [weak self] in self?.receive($0) }
        capture.needsPermission = { [weak self] in self?.showWindow() }
        capture.windowShadow = preferences.settings.windowShadow
        hotKeys.perform = { [weak self] in self?.run($0) }
        preferences.taken = hotKeys.set(preferences.settings.shortcuts)
        preferences.changed = { [weak self] old in self?.preferencesChanged(from: old) }
        preview.open = { [weak self] in self?.open($0) }
        preview.makeMenu = { [weak self] in self?.menu(for: $0) ?? NSMenu() }
        pins.open = { [weak self] in self?.editor.open($0) }
        pins.makeMenu = { [weak self] in self?.menu(for: .snip($0)) ?? NSMenu() }
        // SwiftUI does not say that a page went away when its window closes.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard note.object is MainWindow else { return }
            self?.recents.isShown = false
        }
        SnipDrag.cleanUp()
        // Right after launch, when nobody waits for it.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            capture.prepare()
            _ = preview
            editor.prewarm()
        }
        // Once after an update, when the Mac has settled after starting the app.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { VisionHelper.prepare() }
    }

    override func permissionsChanged() { if permissions.isGranted(.screen) { capture.prepare() } }

    override func shutdown() { SnipClipboard.settle() }

    override var canRestart: Bool {
        recording == nil && scrolling == nil && pins.isEmpty && !editor.hasUnsavedWork
    }

    private func preferencesChanged(from old: SnapSettings) {
        let new = preferences.settings
        capture.windowShadow = new.windowShadow
        if old.shortcuts != new.shortcuts { preferences.taken = hotKeys.set(new.shortcuts) }
    }

    override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let recording, recording.isRecording {
            // Save the movie first, then quit.
            quitAfterRecording = true
            recording.stop()
            return .terminateCancel
        }
        if editor.hasUnsavedWork {
            editor.showUnsavedWork()
            return .terminateCancel
        }
        return super.applicationShouldTerminate(sender)
    }
    private var quitAfterRecording = false
    private var hasOpenEditors = false
    override var staysInDock: Bool { hasOpenEditors }

    /// Its keys have to work whether or not one of its windows is open.
    override var outlivesItsWindows: Bool { true }
    override func closeOtherWindows() { editor.closeAll() }
    override func stayedBehind() {
        toast(preferences.settings.shortcuts[.area].map { "BetterSnap is still ready. Press \($0.label) to snip." } ?? "BetterSnap is still ready.", symbol: "viewfinder")
    }

    @objc(application:openURLs:) func open(_ application: NSApplication, urls: [URL]) {
        let snips = urls.filter(\.isFileURL).compactMap { url in
            SnipExport.load(url).map { Snip(image: $0.image, scale: $0.scale) }
        }
        if snips.count > 1 { editor.combine(snips) }
        else if let snip = snips.first { editor.open(snip) }
        else { toast("That file isn’t a picture.", symbol: "exclamationmark.triangle") }
    }

    // MARK: Capturing

    private func run(_ command: SnapCommand) {
        if command == .record, let recording { recording.stop(); return }
        guard scrolling == nil else { return }
        preview.dismiss(animated: false)
        switch command {
        case .area: capture.start()
        case .screen: capture.fullScreen()
        case .repeatArea: capture.repeatArea()
        case .extractor: capture.start(.extractor)
        case .record: capture.start(.record)
        }
    }

    private func receive(_ outcome: CaptureController.Outcome) {
        switch outcome {
        case .snip(let snip): keep(snip)
        case .text(let snip): editor.openText(snip)
        case .record(let area, let display): record(area, display)
        case .scroll(let area, let display): scroll(area, display)
        case .color(let color):
            SnipClipboard.write(color.hex)
            toaster.show("\(color.hex) copied", swatch: color.color)
        case .measured(let size):
            let text = CaptureOverlay.describe(size)
            SnipClipboard.write(text)
            toaster.show("\(text) copied")
        case .failed(let message): toast(message, symbol: "exclamationmark.triangle")
        }
    }

    private func keep(_ snip: Snip) {
        SnipClipboard.write(snip)
        let settings = preferences.settings
        switch settings.after {
        case .preview: preview.show(.snip(snip), on: screen)
        case .edit: editor.open(snip)
        case .nothing: break
        }
        if settings.remember { recents.add(snip) }
        if settings.autosave { save(snip, settings) }
    }

    private var screen: NSScreen? { NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? .main }

    private func save(_ snip: Snip, _ settings: SnapSettings) {
        let png = snip.png, folder = URL(fileURLWithPath: settings.folder, isDirectory: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                guard let data = settings.format == .png ? png.data : SnipExport.encode(snip.image, scale: snip.scale, as: .jpeg)
                else { throw CocoaError(.fileWriteUnknown) }
                return try SnipExport.write(data, named: SnipExport.name(for: snip.date), ext: settings.format.ext, in: folder)
            }
            guard case .failure(let error) = result else { return }
            DispatchQueue.main.async { self.toast("Not saved. \(error.localizedDescription)", symbol: "exclamationmark.triangle") }
        }
    }

    private func record(_ area: CGRect, _ display: CaptureDisplay) {
        guard recording == nil else { return }
        recording = RecordingSession(area: area, display: display, screens: capture.screens, preferences: preferences) { [weak self] result in
            self?.recorded(result)
        }
        if recording == nil { toast("Choose a larger area to record.", symbol: "exclamationmark.triangle") }
    }

    private func recorded(_ result: Result<URL, Error>?) {
        recording = nil
        switch result {
        case .success(let movie):
            if quitAfterRecording { quitForGood(); return }
            MovieFrame.first(of: movie) { [weak self] frame in
                guard let self else { return }
                if let frame { preview.show(.movie(movie, frame), on: screen) } else { toast("Saved to \(movie.deletingLastPathComponent().lastPathComponent)") }
            }
        case .failure(let error): toast("Recording failed. \(error.localizedDescription)", symbol: "exclamationmark.triangle")
        case nil: break
        }
        quitAfterRecording = false
    }

    private func scroll(_ area: CGRect, _ display: CaptureDisplay) {
        let session = ScrollingSession(area: area, display: display, screens: capture.screens, hotKeys: hotKeys) { [weak self] result in
            self?.scrolling = nil
            switch result {
            case .success(let snip): self?.keep(snip)
            case .failure(let error): self?.toast(error.localizedDescription, symbol: "exclamationmark.triangle")
            case nil: break
            }
        }
        scrolling = session
        session.start()
    }

    // MARK: Opening and menus

    private func open(_ content: PreviewCard.Content) {
        switch content {
        case .snip(let snip): editor.open(snip)
        case .movie(let url, _): NSWorkspace.shared.open(url)
        }
    }

    private func open(_ item: RecentSnips.Item) {
        guard let snip = recents.snip(item) else { recents.remove(item); return }
        editor.open(snip)
    }

    private func dragProvider(for item: RecentSnips.Item) -> NSItemProvider {
        let provider = NSItemProvider(contentsOf: recents.url(of: item)) ?? NSItemProvider()
        provider.suggestedName = SnipExport.name(for: item.date)
        return provider
    }

    private func actions(for item: RecentSnips.Item) -> [SnipAction] {
        actions { [weak self] in self?.recents.snip(item) } + [
            SnipAction(title: "Delete", symbol: "trash", isDestructive: true, startsGroup: true) { [weak self] in self?.recents.remove(item) }]
    }

    private func actions(_ snip: @escaping () -> Snip?) -> [SnipAction] {
        func with(_ work: @escaping (SnapApp, Snip) -> Void) -> () -> Void {
            { [weak self] in if let self, let snip = snip() { work(self, snip) } }
        }
        var list = [
            SnipAction(title: "Edit", symbol: "pencil", run: with { $0.editor.open($1) }),
            SnipAction(title: "Copy", symbol: "doc.on.doc", run: with { $0.copy($1); $0.toast("Copied") }),
            SnipAction(title: "Copy text", symbol: "text.viewfinder", run: with { app, snip in
                app.editor.readText(snip) { text in
                    if let text { app.copyText(text); app.toast("Text copied") }
                    else { app.toast("No text found", symbol: "text.viewfinder") }
                }
            }),
            SnipAction(title: "Save as…", symbol: "square.and.arrow.down", run: with { $0.save($1, on: nil) { _ in } }),
            SnipAction(title: "Pin on top", symbol: "pin", run: with { $0.pin($1) })]
        if canUpload { list.append(SnipAction(title: "Upload", symbol: "icloud.and.arrow.up", run: with { $0.upload($1) })) }
        return list
    }

    private func menu(for content: PreviewCard.Content) -> NSMenu {
        let menu = NSMenu()
        switch content {
        case .snip(let snip):
            for action in actions({ snip }) { menu.addItem(ActionItem(action.title, action.symbol, run: action.run)) }
        case .movie(let url, _):
            menu.addItem(ActionItem("Open", "play") { NSWorkspace.shared.open(url) })
            menu.addItem(ActionItem("Show in Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
            menu.addItem(ActionItem("Move to Trash", "trash") { [weak self] in
                self?.preview.dismiss()
                NSWorkspace.shared.recycle([url])
            })
        }
        return menu
    }

    override func extraMenus() -> [NSMenuItem] {
        let menu = NSMenu(title: "File")
        menu.addItem(ActionItem("New Snip", key: "n") { [weak self] in self?.newSnip() })
        menu.addItem(ActionItem("New from Clipboard", key: "N") { [weak self] in self?.openClipboard() })
        menu.addItem(ActionItem("Open…", key: "o") { [weak self] in self?.openFiles() })
        let item = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        item.submenu = menu
        return [item]
    }

    private func openFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { open(NSApp, urls: panel.urls) }
    }

    private func openClipboard() {
        guard let image = NSImage(pasteboard: SnipClipboard.board), let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            toast("There is no picture on the clipboard.", symbol: "clipboard")
            return
        }
        editor.open(Snip(image: pixels, scale: max(1, (CGFloat(pixels.width) / max(1, image.size.width)).rounded())))
    }
}

extension SnapApp: SnipServices {
    func newSnip() {
        closeWindow()
        run(.area)
    }

    func copy(_ snip: Snip) { SnipClipboard.write(snip) }
    func copyText(_ text: String) { SnipClipboard.write(text) }

    func save(_ snip: Snip, on window: NSWindow?, done: @escaping (Result<URL, Error>?) -> Void) {
        let settings = preferences.settings
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: settings.folder, isDirectory: true).existing
        panel.nameFieldStringValue = SnipExport.name(for: snip.date) + "." + settings.format.ext
        panel.allowedContentTypes = [settings.format.type] + SnapFormat.allCases.filter { $0 != settings.format }.map(\.type)
        panel.isExtensionHidden = false
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { done(nil); return }
            let format: SnapFormat = ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) ? .jpeg : .png
            let png = snip.png
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result {
                    guard let data = format == .png ? png.data : SnipExport.encode(snip.image, scale: snip.scale, as: .jpeg)
                    else { throw CocoaError(.fileWriteUnknown) }
                    try data.write(to: url, options: .atomic)
                    return url
                }
                DispatchQueue.main.async {
                    if case .failure(let error) = result { self.toast("Not saved. \(error.localizedDescription)", symbol: "exclamationmark.triangle") }
                    done(result)
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { panel.begin(completionHandler: finish) }
    }

    func pin(_ snip: Snip) {
        preview.dismiss()
        pins.pin(snip)
    }

    var canUpload: Bool { uploader.isConfigured }
    func upload(_ snip: Snip) {
        toast("Uploading", symbol: "icloud.and.arrow.up")
        uploader.send(snip) { [weak self] result in
            switch result {
            case .success(let link): self?.copyText(link.absoluteString); self?.toast("Link copied", symbol: "link")
            case .failure(let error): self?.toast(error.localizedDescription, symbol: "exclamationmark.triangle")
            }
        }
    }

    func editorsChanged(open: Bool) {
        hasOpenEditors = open
        // Before the window opens, so it can come to the front. After one closes
        // it waits a turn, or the change would cut the closing short.
        if open { updateDockPresence() } else { DispatchQueue.main.async { [weak self] in self?.updateDockPresence() } }
    }

    func updated(_ snip: Snip) { recents.update(snip) }
    func dragWriter(for snip: Snip) -> NSPasteboardWriting { SnipDrag.writer(for: snip) }
    func toast(_ message: String, symbol: String) { toaster.show(message, symbol: symbol) }
}

private extension URL {
    /// The nearest folder that exists, for a save dialog.
    var existing: URL { FileManager.default.fileExists(atPath: path) ? self : deletingLastPathComponent() }
}
