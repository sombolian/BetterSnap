import AppKit

// The seam between capturing (App, Capture*, Shelf, Pinboard, …) and editing
// (Editor*, Annotation*, Canvas*, TextActions*, Vision*, Combine*).
// Each half only knows the other through this file. Main thread only.

/// One captured picture. A value: the pixels are shared, never copied.
struct Snip: Identifiable {
    let id: UUID
    /// Native pixels in the colour space of the display they came from.
    let image: CGImage
    /// Pixels per point of that display. Show the picture at `pointSize`.
    let scale: CGFloat
    let date: Date
    /// The app the picture was taken of, when it is known.
    let appName: String?
    /// The same picture as a PNG, encoded once when first needed.
    let png: SnipPNG

    init(image: CGImage, scale: CGFloat, date: Date = Date(), appName: String? = nil, id: UUID = UUID()) {
        self.id = id
        self.image = image
        self.scale = max(1, scale)
        self.date = date
        self.appName = appName
        png = SnipPNG(image, scale: self.scale)
    }

    var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }
    var pointSize: CGSize { CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }
    var nsImage: NSImage { NSImage(cgImage: image, size: pointSize) }

    /// The same snip after an edit: same identity and date, new pixels.
    func replacing(_ image: CGImage) -> Snip {
        Snip(image: image, scale: scale, date: date, appName: appName, id: id)
    }
}

/// What the capture half asks of the editor half.
protocol SnipEditorPresenting: AnyObject {
    /// Build what makes the first open slow. Called once, when the app is idle.
    func prewarm()
    /// Opens the snip, or brings its window forward if it is already open.
    func open(_ snip: Snip)
    /// The same window, straight in text mode.
    func openText(_ snip: Snip)
    /// Starts reading in the background and keeps the result, so that text mode
    /// is instant later.
    func prepareText(_ snip: Snip)
    /// Text and codes in the picture, on the main thread. Nil when there are none.
    func readText(_ snip: Snip, done: @escaping (String?) -> Void)
    /// Several pictures at once: the combine view.
    func combine(_ snips: [Snip])
    /// True while a window holds edits that were neither saved nor copied.
    var hasUnsavedWork: Bool { get }
    /// Brings the unsaved window forward, because the user tried to quit.
    func showUnsavedWork()
    /// Closes every window. Only when nothing is unsaved.
    func closeAll()
}

/// What the editor half asks of the capture half.
protocol SnipServices: AnyObject {
    /// Hides our windows and starts a new snip.
    func newSnip()
    /// Pixels on the clipboard at once, encoded lazily. Shows no message.
    func copy(_ snip: Snip)
    func copyText(_ text: String)
    /// Asks where to save, as a sheet on `window`. `done(nil)` means cancelled.
    func save(_ snip: Snip, on window: NSWindow?, done: @escaping (Result<URL, Error>?) -> Void)
    func pin(_ snip: Snip)
    /// Uploading stays hidden until the user has set up a destination.
    var canUpload: Bool { get }
    func upload(_ snip: Snip)
    /// An edited snip was saved or copied. Updates it in the recent snips.
    func updated(_ snip: Snip)
    /// A drag source for `snip`: a PNG file for Finder, pixels for other apps.
    func dragWriter(for snip: Snip) -> NSPasteboardWriting
    /// The first editor window opened, or the last one closed. The app is an
    /// ordinary Dock app in between, so ⌘Tab finds the editor.
    func editorsChanged(open: Bool)
    /// One short line on glass at the bottom of the screen.
    func toast(_ message: String, symbol: String)
}

extension SnipServices {
    func toast(_ message: String) { toast(message, symbol: "checkmark") }
}
