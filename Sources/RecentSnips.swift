import AppKit

/// The last snips, kept as files so that they survive a restart and take no
/// memory. Small thumbnails are loaded only while their page is open.
final class RecentSnips: ObservableObject {
    struct Item: Codable, Identifiable, Equatable {
        var id: UUID
        var file: String
        var date: Date
        var appName: String?
        var scale: CGFloat
    }

    static let limit = 30

    @Published private(set) var items: [Item] = []
    @Published private(set) var thumbnails: [UUID: NSImage] = [:]
    private let folder: URL
    private var index: URL { folder.appendingPathComponent("index.json") }
    /// File work happens in order, away from the main thread.
    private let queue = DispatchQueue(label: "BetterSnap.recents", qos: .utility)

    init(folder: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.folder = folder ?? support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "BetterSnap", isDirectory: true)
            .appendingPathComponent("Recent", isDirectory: true)
        if let data = try? Data(contentsOf: index), let stored = try? JSONDecoder().decode([Item].self, from: data) {
            items = stored.filter { FileManager.default.fileExists(atPath: url(of: $0).path) }
        }
    }

    func url(of item: Item) -> URL { folder.appendingPathComponent(item.file) }
    private func smallURL(of item: Item) -> URL { folder.appendingPathComponent(item.id.uuidString + ".small.png") }
    private func files(of item: Item) -> [URL] { [url(of: item), smallURL(of: item)] }

    /// True while the page with the snips is on screen.
    var isShown = false {
        didSet {
            guard isShown != oldValue else { return }
            if isShown { loadThumbnails() } else { thumbnails = [:] }
        }
    }

    func add(_ snip: Snip) {
        let item = Item(id: snip.id, file: snip.id.uuidString + ".png", date: snip.date, appName: snip.appName, scale: snip.scale)
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
        let dropped = items.count > Self.limit ? Array(items[Self.limit...]) : []
        items.removeLast(dropped.count)
        dropped.forEach { thumbnails[$0.id] = nil }
        store(snip, as: item, removing: dropped)
    }

    /// New pixels for a snip that was edited. It keeps its place.
    func update(_ snip: Snip) {
        guard let item = items.first(where: { $0.id == snip.id }) else { return }
        store(snip, as: item, removing: [])
    }

    private func store(_ snip: Snip, as item: Item, removing dropped: [Item]) {
        let folder = folder, target = url(of: item), small = smallURL(of: item), old = dropped.flatMap(files)
        snip.png.whenReady(on: queue) { data in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            try? data.write(to: target, options: .atomic)
            let picture = Thumbnail.make(snip.image)
            try? SnipExport.encode(picture, scale: 2, as: .png)?.write(to: small, options: .atomic)
            old.forEach { try? FileManager.default.removeItem(at: $0) }
            DispatchQueue.main.async { if self.isShown { self.thumbnails[item.id] = Thumbnail.points(picture) } }
        }
        saveIndex()
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        thumbnails[item.id] = nil
        let files = files(of: item)
        queue.async { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        saveIndex()
    }

    func clear() {
        items = []
        thumbnails = [:]
        let folder = folder
        queue.async { try? FileManager.default.removeItem(at: folder) }
    }

    func snip(_ item: Item) -> Snip? {
        queue.sync {} // the file may still be on its way
        return SnipExport.load(url(of: item)).map {
            Snip(image: $0.image, scale: item.scale, date: item.date, appName: item.appName, id: item.id)
        }
    }

    private func loadThumbnails() {
        let missing = items.map { ($0.id, smallURL(of: $0)) }
        queue.async {
            for (id, url) in missing {
                guard let small = SnipExport.load(url)?.image else { continue }
                DispatchQueue.main.async { if self.isShown { self.thumbnails[id] = Thumbnail.points(small) } }
            }
        }
    }

    private func saveIndex() {
        let folder = folder, index = index, items = items
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            if let data = try? JSONEncoder().encode(items) { try? data.write(to: index, options: .atomic) }
        }
    }
}
