import AppKit
import ImageIO

/// What happens to a snip after it is taken: files, clipboard, recents, settings.
@main
struct SnipTests {
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent("BetterSnapTests-\(UUID().uuidString)", isDirectory: true)

    static func picture(_ width: Int, _ height: Int, clear: Bool = false, space: CFString = CGColorSpace.displayP3) -> CGImage {
        let info = (clear ? CGImageAlphaInfo.premultipliedFirst : .noneSkipFirst).rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: space)!, bitmapInfo: info)!
        if !clear {
            context.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return context.makeImage()!
    }

    /// Red, green, blue and alpha of one pixel in sRGB, counted from the top left.
    static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .none
        context.draw(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<4).map { Int(bytes[$0]) }
    }

    static func main() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try files()
        clipboard()
        try recents()
        settings()
        print("Snip tests passed")
    }

    static func wait(_ condition: () -> Bool) {
        let end = Date().addingTimeInterval(20)
        while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(condition(), "timed out")
    }

    static func files() throws {
        let name = SnipExport.name(for: Date(timeIntervalSince1970: 1_800_000_000))
        precondition(name.hasPrefix("Snip 20") && !name.contains(":") && !name.contains("/"))
        let data = SnipExport.encode(picture(60, 40), scale: 2, as: .png)!
        let first = try SnipExport.write(data, named: name, ext: "png", in: root)
        let second = try SnipExport.write(data, named: name, ext: "png", in: root)
        precondition(first != second && second.lastPathComponent == name + " 2.png", "never overwrites")

        let (image, scale) = SnipExport.load(first)!
        precondition(image.width == 60 && scale == 2, "a Retina snip keeps its density")
        precondition(image.colorSpace?.name == CGColorSpace.displayP3, "and its colours")
        let jpeg = SnipExport.encode(picture(10, 10, clear: true), scale: 1, as: .jpeg)!
        let white = NSBitmapImageRep(data: jpeg)!.colorAt(x: 5, y: 5)!
        precondition(white.redComponent > 0.98 && white.blueComponent > 0.98, "clear becomes white in a JPEG")

        let tall = Thumbnail.make(picture(300, 9000))
        precondition(tall.height == 360 && tall.width == 12)
        precondition(Thumbnail.make(picture(20, 10)).width == 20, "never enlarged")
        let small = pixel(Thumbnail.make(picture(2000, 1000)), 200, 100)
        precondition(zip(small, [51, 128, 230, 255]).allSatisfy { abs($0 - $1) <= 3 }, "same colours, same byte order, got \(small)")
    }

    static func clipboard() {
        let board = NSPasteboard(name: NSPasteboard.Name("BetterSnapTests.\(UUID().uuidString)"))
        SnipClipboard.board = board
        defer { board.releaseGlobally() }
        SnipClipboard.write(Snip(image: picture(64, 32), scale: 2))
        precondition(board.types?.contains(.png) == true && board.types?.contains(.tiff) == true, "promised at once")
        precondition(NSBitmapImageRep(data: board.data(forType: .png)!)?.pixelsWide == 64)
        precondition(NSBitmapImageRep(data: board.data(forType: .tiff)!)?.pixelsWide == 64)

        // Something copied right after a snip must survive the late encoder.
        SnipClipboard.write(Snip(image: picture(3000, 2000), scale: 2))
        SnipClipboard.write("newer")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        precondition(board.string(forType: .string) == "newer" && board.data(forType: .png) == nil)

        let dragged = SnipDrag.writer(for: Snip(image: picture(40, 40), scale: 1)) as! NSPasteboardItem
        let url = URL(string: dragged.string(forType: .fileURL)!)!
        precondition(url.pathExtension == "png" && FileManager.default.fileExists(atPath: url.path))
        SnipDrag.cleanUp()
        precondition(!FileManager.default.fileExists(atPath: url.path))
    }

    static func recents() throws {
        let folder = root.appendingPathComponent("recent", isDirectory: true)
        let store = RecentSnips(folder: folder)
        let snips = (0..<RecentSnips.limit + 3).map { Snip(image: picture(50 + $0, 40), scale: 2, appName: "App \($0)") }
        snips.forEach(store.add)
        precondition(store.items.count == RecentSnips.limit && store.items.first?.appName == "App \(RecentSnips.limit + 2)")
        precondition(store.thumbnails.isEmpty, "nothing is loaded while the page is closed")
        let newest = store.items[0]
        wait { FileManager.default.fileExists(atPath: store.url(of: newest).path) }
        precondition(store.snip(newest)?.image.width == 50 + RecentSnips.limit + 2)

        store.update(store.snip(newest)!.replacing(picture(7, 7)))
        wait { store.snip(newest)?.image.width == 7 }
        precondition(store.items[0].id == newest.id, "an edited snip keeps its place")

        store.isShown = true
        wait { store.thumbnails.count == RecentSnips.limit }
        store.isShown = false
        precondition(store.thumbnails.isEmpty)

        let again = RecentSnips(folder: folder)
        precondition(again.items == store.items, "they are still there after a restart")
        again.remove(again.items[0])
        _ = again.snip(again.items[0])
        precondition(!FileManager.default.fileExists(atPath: again.url(of: newest).path))
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        precondition(files.count == (RecentSnips.limit - 1) * 2 + 1, "dropped snips leave no files behind")
        again.clear()
        wait { !FileManager.default.fileExists(atPath: folder.path) }
    }

    static func settings() {
        let defaults = UserDefaults(suiteName: "BetterSnapTests")!
        defer { defaults.removePersistentDomain(forName: "BetterSnapTests") }
        // As version 1 stored it: other commands, dropped options, a dropped format.
        let old = """
        {"shortcuts":["area",{"keyCode":18,"flags":1179648,"key":"1"},"ocr",{"keyCode":8,"flags":655360,"key":"C"}],
         "after":"Open editor","autosave":true,"folder":"/tmp/snips","format":"TIFF","shelfTime":7,"delay":3,"quality":0.9}
        """
        defaults.set(Data(old.utf8), forKey: "preferences.v1")
        let preferences = SnapPreferences(defaults: defaults)
        precondition(preferences.settings.shortcuts.count == 1 && preferences.settings.shortcuts[.area]?.keyCode == 18)
        precondition(preferences.settings.after == .edit && preferences.settings.autosave && preferences.settings.folder == "/tmp/snips")
        precondition(preferences.settings.format == .png, "an unknown value falls back alone")

        preferences.assign(preferences.settings.shortcuts[.area], to: .record)
        precondition(preferences.settings.shortcuts[.area] == nil, "one shortcut, one command")
        precondition(SnapPreferences(defaults: defaults).settings == preferences.settings)
    }
}
