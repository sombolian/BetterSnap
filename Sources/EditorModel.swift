import AppKit
import Combine

/// What the toolbar and panels of one editor window show and do.
final class EditorModel: ObservableObject {
    enum Panel: Equatable { case crop, resize, adjust, backdrop, combine, working(String) }
    enum Done: Equatable { case copied, saved, copiedText }

    let canvas: CanvasView
    let viewport: EditorViewport
    let styles: EditorStyles
    private(set) var snip: Snip
    private(set) weak var services: SnipServices?
    weak var window: NSWindow?

    @Published private(set) var tool = EditorTool.select
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var selection: Mark?
    @Published private(set) var cropSize: CGSize?
    @Published var popover: EditorTool?
    /// Opened from the colour button, not from the tool itself.
    var popoverAtColor = false
    @Published private(set) var panel: Panel?
    /// A short tick on the button that did it.
    @Published private(set) var done: Done?

    // Text mode
    @Published private(set) var isReadingText = false
    @Published private(set) var page: TextPage?
    private(set) var textView: TextActionsView?
    private var textIsRoot = false

    // Panels that change the whole picture
    @Published var change = ImageChange() { didSet { if change != oldValue { renderPreview() } } }
    @Published var pile = PicturePile() { didSet { if pile != oldValue { renderPreview() } } }
    var showPreview: ((CGImage?) -> Void)?
    private let previews = DispatchQueue(label: "BetterSnap.preview", qos: .userInteractive)
    private var previewNumber = 0
    private var savedRevision = 0

    init(_ snip: Snip, services: SnipServices, styles: EditorStyles = .shared) {
        self.snip = snip
        self.services = services
        self.styles = styles
        canvas = CanvasView(snip.image, scale: snip.scale, styles: styles)
        viewport = EditorViewport(canvas: canvas)
        canvas.changed = { [weak self] in self?.refresh() }
        canvas.choose = { [weak self] in self?.choose($0) }
        canvas.unhandledKey = { [weak self] in self?.key($0) ?? false }
        canvas.dragWriter = { [weak self] in
            guard let self, let current = self.current else { return nil }
            return self.services?.dragWriter(for: current)
        }
    }

    /// Lets go of everything heavy. The window calls it when it closes.
    func close() {
        TextReader.shared.cancel(canvas.state.source)
        previewNumber += 1
        textView?.removeFromSuperview()
        textView = nil
        canvas.changed = nil
    }

    private func refresh() {
        viewport.settle()
        // Each set redraws the toolbar, so only real changes count.
        func set<T: Equatable>(_ path: ReferenceWritableKeyPath<EditorModel, T>, _ value: T) {
            if self[keyPath: path] != value { self[keyPath: path] = value }
        }
        set(\.canUndo, canvas.history.canUndo || canvas.history.isLive)
        set(\.canRedo, canvas.history.canRedo)
        set(\.selection, canvas.drag == nil ? canvas.selectedMark : selection)
        set(\.cropSize, canvas.crop?.size)
        window?.isDocumentEdited = hasChanges
        if isReadingText { updatePage() }
    }

    // MARK: Leaving the window

    var hasChanges: Bool { canvas.history.isLive || canvas.history.revision != savedRevision }

    /// The snip as it looks now.
    var current: Snip? {
        canvas.finishText()
        guard let flat = canvas.painter.flatten(canvas.state) else { return nil }
        return flat === snip.image ? snip : snip.replacing(flat)
    }

    private func output(_ use: (Snip) -> Void) {
        guard let current else { services?.toast("Not enough memory for this picture", symbol: "exclamationmark.triangle"); return }
        use(current)
    }

    private func markSaved(_ snip: Snip) {
        if hasChanges { services?.updated(snip) }
        savedRevision = canvas.history.revision
        window?.isDocumentEdited = false
    }

    func copy() {
        if isReadingText, let text = textView?.selectedText, !text.isEmpty { copyText(text); return }
        copyPicture()
    }

    func copyPicture() {
        output { snip in
            services?.copy(snip)
            markSaved(snip)
            tick(.copied)
        }
    }

    func save(then finish: (() -> Void)? = nil) {
        output { snip in
            let revision = canvas.history.revision
            services?.save(snip, on: window) { [weak self] result in
                guard let self, let result else { return }
                switch result {
                case .success:
                    if self.canvas.history.revision == revision { self.markSaved(snip) }
                    self.tick(.saved)
                    finish?()
                case .failure(let error):
                    if let window = self.window { NSAlert(error: error).beginSheetModal(for: window) }
                }
            }
        }
    }

    func pin() { output { services?.pin($0); markSaved($0) } }
    func upload() { output { services?.upload($0) } }

    func share(from view: NSView) {
        output { [weak self] snip in
            // As a file it has a name and a thumbnail, and every service takes it.
            let file = (self?.services?.dragWriter(for: snip) as? NSPasteboardItem)?.string(forType: .fileURL).flatMap(URL.init)
            NSSharingServicePicker(items: [file ?? snip.nsImage]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        }
    }

    private func tick(_ what: Done) {
        done = what
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak self] in
            if self?.done == what { self?.done = nil }
        }
    }

    // MARK: Tools

    /// From the toolbar: choosing the active tool again opens its style.
    func press(_ tool: EditorTool) {
        popoverAtColor = false
        if self.tool == tool, !isReadingText, tool.hasStyle { popover = popover == nil ? tool : nil; return }
        choose(tool)
        // A shape has to be picked, so its choices show at once.
        if tool.isShape { popover = tool }
    }

    func choose(_ next: EditorTool) {
        leaveText()
        if next != .crop, panel != nil { closePanel() }
        popover = nil
        if next.isShape { styles.shape = next }
        tool = next
        canvas.tool = next
        if next == .crop { open(.crop) }
        focus()
    }

    func focus() { window?.makeFirstResponder(isReadingText ? textView : canvas) }

    /// The tool whose style is on show: that of the selected mark, if any.
    var styledTool: EditorTool { selection?.tool ?? tool }

    func style(for tool: EditorTool) -> EditorStyles.Style {
        guard let mark = selection, mark.tool == tool else { return styles[tool] }
        var style = styles[tool]
        style.ink = mark.color
        style.size = mark.size / canvas.scale
        style.filled = mark.filled
        style.cover = mark.cover.rawValue
        return style
    }

    /// Changes the selected mark and what the tool draws next. A slider calls
    /// this many times and `endStyling` once, which makes one undo step.
    func restyle(_ tool: EditorTool, _ change: (inout EditorStyles.Style) -> Void) {
        var style = style(for: tool)
        change(&style)
        styles[tool] = style
        guard let mark = canvas.selectedMark, mark.tool == tool else { return }
        canvas.history.begin()
        canvas.restyle {
            $0.color = style.ink
            $0.size = style.size * canvas.scale
            $0.filled = style.filled
            $0.cover = Cover(rawValue: style.cover) ?? .blur
        }
    }

    func endStyling() { if canvas.editing == nil { canvas.history.commit() } }

    /// Turns a selected shape into another one, or picks what to draw next.
    func pickShape(_ shape: EditorTool) {
        if let mark = canvas.selectedMark, mark.tool.isShape {
            let style = style(for: mark.tool)
            canvas.history.begin()
            canvas.restyle { $0.tool = shape; if shape != .arrow { $0.bend = .zero } }
            canvas.history.commit()
            styles[shape] = style
        }
        if tool != .select {
            styles.shape = shape
            tool = shape
            let selected = canvas.selected
            canvas.tool = shape
            canvas.selected = selected
        }
        popover = shape
    }

    func undo() { canvas.undo(); focus() }
    func redo() { canvas.redo(); focus() }

    // MARK: Text

    func toggleText() { isReadingText ? leaveText() : enterText() }

    func enterText(asRoot: Bool = false) {
        guard !isReadingText else { return }
        if panel != nil { closePanel() }
        if tool != .select { choose(.select) }
        canvas.selected = nil
        canvas.finishText()
        popover = nil
        textIsRoot = asRoot
        isReadingText = true
        let view = TextActionsView(frame: canvas.bounds)
        view.copyText = { [weak self] in self?.copyText($0) }
        view.redact = { [weak self] in self?.redact($0) }
        view.unhandledKey = { [weak self] in self?.key($0) ?? false }
        canvas.addSubview(view)
        textView = view
        updatePage()
        focus()
    }

    func leaveText() {
        guard isReadingText else { return }
        isReadingText = false
        page = nil
        textView?.removeFromSuperview()
        textView = nil
        focus()
    }

    /// Reads what is needed and leaves out what is hidden under a mark.
    private func updatePage() {
        let source = canvas.state.source
        let show: (TextPage) -> Void = { [weak self] full in
            guard let self, isReadingText, canvas.state.source === source else { return }
            let hidden = canvas.state.marks.filter { $0.tool == .hide }.map(\.rect)
            let page = full.hiding(hidden)
            // Reading again must not drop the selection for nothing.
            guard self.page == nil || self.page?.lines.map(\.string) != page.lines.map(\.string) else { return }
            // And a better reading waits until nothing is selected.
            if let textView, textView.selection != nil {
                textView.whenDeselected = { [weak self] in self?.updatePage() }
                return
            }
            self.page = page
            textView?.page = page
        }
        TextReader.shared.read(source, early: show, done: show)
    }

    func copyText(_ text: String) {
        services?.copyText(text)
        tick(.copiedText)
    }

    func copyAllText() {
        whenRead { [weak self] in if !$0.isEmpty { self?.copyText($0.string()) } }
    }

    func copyTable() { whenRead { [weak self] in $0.tableText.map { self?.copyText($0) } } }

    /// Copies what was read in the end, not what was there first.
    private func whenRead(_ act: @escaping (TextPage) -> Void) {
        let source = canvas.state.source
        TextReader.shared.read(source) { [weak self] full in
            guard let self, canvas.state.source === source else { return }
            act(full.hiding(canvas.state.marks.filter { $0.tool == .hide }.map(\.rect)))
        }
    }

    func redact(_ kinds: [TextPage.Sensitive]) {
        guard let page else { return }
        let rects = kinds.flatMap(page.rects(of:))
        if rects.isEmpty { services?.toast("Nothing to redact", symbol: "eye.slash") } else { redact(rects) }
    }

    /// Black, not blurred: this has to be safe at any size.
    private func redact(_ rects: [CGRect]) {
        canvas.history.edit { marks in
            marks += rects.map { rect in
                var mark = Mark(.hide, from: rect.origin, to: CGPoint(x: rect.maxX, y: rect.maxY),
                                color: .black, size: 10 * canvas.scale, scale: canvas.scale)
                mark.cover = .solid
                return mark
            }
        }
    }

    // MARK: Whole picture

    func open(_ panel: Panel) {
        leaveText()
        if panel != .crop, tool != .select { choose(.select) }
        canvas.finishText()
        canvas.selected = nil
        popover = nil
        change = ImageChange()
        switch panel {
        case .resize: change.size = canvas.state.size
        case .backdrop:
            change.padding = (min(canvas.state.size.width, canvas.state.size.height) * 0.08).rounded()
            change.radius = 10 * canvas.scale
            change.shadow = true
            change.backdrop = .white
        default: break
        }
        self.panel = panel
        // All of it in view, above the panel.
        viewport.fit()
        if panel != .crop, panel != .resize { renderPreview() }
    }

    func closePanel() {
        let was = panel
        panel = nil
        previewNumber += 1
        pile = PicturePile()
        showPreview?(nil)
        if was == .crop, tool == .crop { choose(.select) }
        focus()
    }

    func applyPanel() {
        switch panel {
        case .crop:
            canvas.applyCrop()
        case .resize, .adjust, .backdrop:
            let change = change
            closePanel()
            apply(change)
        case .combine:
            let pile = pile
            closePanel()
            replace(working: "Combining") { pile.render() }
        default: break
        }
    }

    /// Marks become part of the picture when it turns or changes size.
    func apply(_ change: ImageChange) {
        let state = canvas.state
        guard change != ImageChange(), change.size != state.size || change != ImageChange(size: state.size) else { return }
        canvas.finishText()
        let burn: [PictureStep] = state.marks.isEmpty ? [] : [.burn(state.marks)]
        let flat = state.marks.isEmpty ? state.source : canvas.painter.flatten(state)
        work("Working") {
            flat.flatMap(change.apply)
        } done: { [weak self] result in
            guard let self, let result, self.canvas.state == state else { return }
            self.canvas.selected = nil
            self.canvas.history.apply(burn + [.change(change)], marks: [], result: result)
        }
    }

    func removeBackground() {
        guard let picture = canvas.painter.flatten(canvas.state) else { return }
        replace(working: "Removing background", failure: "No clear subject found") { await VisionHelper.cutout(picture) }
    }

    /// For results that are slow to repeat: undo keeps them as a packed file.
    private func replace(working: String, failure: String? = nil, _ make: @escaping () async -> CGImage?) {
        let state = canvas.state
        work(working) {
            guard let image = await make(), let step = PictureStep.pack(image) else { return nil }
            return (image, step)
        } done: { [weak self] (result: (CGImage, PictureStep)?) in
            guard let self, self.canvas.state == state else { return }
            guard let result else { if let failure { self.services?.toast(failure, symbol: "person.crop.rectangle") }; return }
            self.canvas.selected = nil
            self.canvas.history.apply([result.1], marks: [], result: result.0)
        }
    }

    /// Computes off the main thread and says so if it takes a moment.
    private func work<T>(_ title: String, _ make: @escaping () async -> T?, done: @escaping (T?) -> Void) {
        let notice = DispatchWorkItem { [weak self] in self?.panel = .working(title) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: notice)
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { await make() }.value
            notice.cancel()
            if case .working = self?.panel { self?.panel = nil }
            done(result)
        }
    }

    /// Shows the result of an open panel, computed on a small copy. Only the
    /// newest one counts while a slider moves.
    private func renderPreview() {
        previewNumber += 1
        let number = previewNumber, change = change, pile = pile, state = canvas.state
        guard panel == .adjust || panel == .backdrop || panel == .combine else { return }
        let painter = canvas.painter, combining = panel == .combine
        let base = combining ? nil : painter.flatten(state)
        previews.async { [weak self] in
            guard let self, number == self.previewNumber else { return }
            let image: CGImage?
            if combining { image = pile.render(limit: 1800) }
            else {
                let small = base.flatMap { Self.shrunk($0, to: 1800) }
                let ratio = CGFloat(small?.width ?? 1) / max(1, state.size.width)
                var scaled = change
                scaled.padding *= ratio
                scaled.radius *= ratio
                image = small.flatMap(scaled.apply)
            }
            DispatchQueue.main.async {
                if number == self.previewNumber, self.panel != nil { self.showPreview?(image) }
            }
        }
    }

    static func shrunk(_ image: CGImage, to side: CGFloat) -> CGImage? {
        let ratio = side / CGFloat(max(image.width, image.height))
        guard ratio < 1 else { return image }
        return ImageChange(size: CGSize(width: (CGFloat(image.width) * ratio).rounded(),
                                        height: (CGFloat(image.height) * ratio).rounded())).apply(to: image)
    }

    // MARK: Combining

    func startCombining(_ images: [CGImage]) {
        guard let first = panel == .combine ? nil : canvas.painter.flatten(canvas.state) else {
            pile.add(images)
            return
        }
        open(.combine)
        var next = PicturePile()
        next.add([first] + images)
        pile = next
    }

    func pickPictures() {
        guard let window else { return }
        let open = NSOpenPanel()
        open.allowedContentTypes = [.image]
        open.allowsMultipleSelection = true
        open.prompt = "Add"
        open.beginSheetModal(for: window) { [weak self] answer in
            if answer == .OK { self?.addFiles(open.urls) }
        }
    }

    func addFiles(_ urls: [URL]) {
        Task { @MainActor [weak self] in
            let images = await Task.detached(priority: .userInitiated) { urls.compactMap(CGImage.load) }.value
            if !images.isEmpty { self?.startCombining(images) }
        }
    }

    // MARK: Keys

    /// Esc backs out one step at a time, and closes the window at the end.
    func escape() {
        if popover != nil { popover = nil; return }
        if let panel {
            if case .working = panel { return }
            closePanel()
            return
        }
        if isReadingText {
            if textView?.clearSelection() == true { return }
            if textIsRoot { window?.performClose(nil) } else { leaveText() }
            return
        }
        if !canvas.escape() { window?.performClose(nil) }
    }

    /// Single letters choose tools.
    private func key(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        if event.keyCode == 53 { escape(); return true }
        if panel != nil {
            if event.keyCode == 36 || event.keyCode == 76 { applyPanel(); return true }
            if panel != .crop { return false }
        }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if key == "[" || key == "]" {
            let tool = styledTool
            guard tool.hasStyle, tool != .eraser else { return false }
            let step = max(1, (tool.sizes.upperBound - tool.sizes.lowerBound) / 20)
            restyle(tool) { $0.size = min(tool.sizes.upperBound, max(tool.sizes.lowerBound, $0.size + (key == "]" ? step : -step))) }
            endStyling()
            return true
        }
        guard let tool = EditorTool.allCases.first(where: { $0.key == key }) else { return false }
        choose(tool)
        return true
    }

    /// Command keys. The window asks here before the menus do.
    func shortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // While typing, editing keys belong to the text.
        let typing = window?.firstResponder is NSText
        if typing, ["a", "c", "v", "x", "z"].contains(key) { return false }
        if case .working = panel { return key != "w" }
        switch (flags, key) {
        case (.command, "a") where isReadingText: textView?.selectAll(nil)
        case (.command, "c"): copy()
        case (.command, "s"): save()
        case (.command, "z"): undo()
        case ([.command, .shift], "z"): redo()
        case (.command, "d"): canvas.duplicateSelected()
        case (.command, "t"): toggleText()
        case (.command, "p"): pin()
        case (.command, "n"): services?.newSnip()
        case (.command, "0"): viewport.setZoom(1)
        case (.command, "9"): viewport.fit()
        case (.command, "="), ([.command, .shift], "+"), (.command, "+"): viewport.zoom(by: 1.25)
        case (.command, "-"): viewport.zoom(by: 0.8)
        default: return false
        }
        return true
    }
}

extension CGImage {
    /// Reads a picture file with its rotation applied.
    static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 20_000] as CFDictionary)
    }
}
