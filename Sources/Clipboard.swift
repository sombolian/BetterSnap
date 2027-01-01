import AppKit

/// Puts a snip on the clipboard at once. The clipboard first holds a promise,
/// and gets the real PNG as soon as it is encoded.
enum SnipClipboard {
    /// Tests use a pasteboard of their own.
    static var board = NSPasteboard.general
    private static var last: (item: NSPasteboardItem, promise: Promise, count: Int)?

    static func write(_ snip: Snip) {
        let board = board
        let promise = Promise(snip.png), item = NSPasteboardItem()
        item.setDataProvider(promise, forTypes: [.png, .tiff])
        board.clearContents()
        guard board.writeObjects([item]) else { return }
        let count = board.changeCount
        last = (item, promise, count)
        promise.png.whenReady { data in
            // Someone else may have copied something in the meantime.
            if board.changeCount == count { item.setData(data, forType: .png) }
        }
    }

    static func write(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
    }

    /// Before quitting: a promise dies with its app.
    static func settle() {
        guard let last, board.changeCount == last.count else { return }
        last.promise.fulfil(last.item, .png)
        last.promise.fulfil(last.item, .tiff)
    }

    private final class Promise: NSObject, NSPasteboardItemDataProvider {
        let png: SnipPNG
        init(_ png: SnipPNG) { self.png = png }

        func fulfil(_ item: NSPasteboardItem, _ type: NSPasteboard.PasteboardType) {
            guard let data = png.data else { return }
            // Old apps only read TIFF. It is large, so it is made when asked for.
            let answer = type == .tiff ? NSBitmapImageRep(data: data)?.tiffRepresentation : data
            if let answer { item.setData(answer, forType: type) }
        }

        nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                                    provideDataForType type: NSPasteboard.PasteboardType) {
            fulfil(item, type)
        }
    }
}

/// A snip on its way to another app: a real PNG file, which every app takes.
enum SnipDrag {
    private static var folder: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent((Bundle.main.bundleIdentifier ?? "BetterSnap") + ".drag", isDirectory: true)
    }

    static func writer(for snip: Snip) -> NSPasteboardWriting {
        let item = NSPasteboardItem()
        guard let data = snip.png.data else { return snip.nsImage }
        let place = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        if let url = try? SnipExport.write(data, named: SnipExport.name(for: snip.date), ext: "png", in: place) {
            item.setString(url.absoluteString, forType: .fileURL)
        }
        item.setData(data, forType: .png)
        return item
    }

    /// Files dragged during the last run are no longer needed.
    static func cleanUp() { try? FileManager.default.removeItem(at: folder) }
}
