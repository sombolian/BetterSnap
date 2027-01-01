import AppKit
import Combine

/// What a shortcut or the main window can start.
enum SnapCommand: String, CaseIterable, Codable {
    case area, screen, repeatArea, extractor, record

    var title: String {
        switch self {
        case .area: "New snip"
        case .screen: "Full screen"
        case .repeatArea: "Repeat last area"
        case .extractor: "Copy text"
        case .record: "Record the screen"
        }
    }
}

enum AfterSnip: String, Codable, CaseIterable {
    case preview = "Show thumbnail", edit = "Open editor", nothing = "No preview"

    var title: String {
        switch self {
        case .preview: "Show a preview"
        case .edit: "Open the editor"
        case .nothing: "Do nothing"
        }
    }
}

enum SnapFormat: String, Codable, CaseIterable {
    case png = "PNG", jpeg = "JPEG"
    var ext: String { self == .jpeg ? "jpg" : "png" }
}

struct SnapSettings: Codable, Equatable {
    /// Windows uses the same three letters: snip, text, record.
    var shortcuts: [SnapCommand: SnapShortcut] = [.area: .snip, .extractor: .text, .record: .record]
    var after: AfterSnip = .preview
    var autosave = false
    var folder = Self.defaultFolder(.picturesDirectory)
    var format: SnapFormat = .png
    /// Keep recent snips in the main window.
    var remember = true
    var windowShadow = false

    var movieFolder = Self.defaultFolder(.moviesDirectory)
    var frameRate = 60
    var countdown = true
    var showsClicks = false
    var systemAudio = false
    var microphone = false

    private static func defaultFolder(_ kind: FileManager.SearchPathDirectory) -> String {
        let base = FileManager.default.urls(for: kind, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("BetterSnap").path
    }

    init() {}

    /// Any missing or unreadable value falls back alone, so settings written by
    /// version 1, or by a later one, still load.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
            if let stored = try? box.decode(T.self, forKey: key) { value = stored }
        }
        // Swift stores a dictionary with enum keys as a flat list of pairs.
        if var list = try? box.nestedUnkeyedContainer(forKey: .shortcuts) {
            shortcuts = [:]
            while !list.isAtEnd, let name = try? list.decode(String.self),
                  let shortcut = try? list.decode(SnapShortcut.self) {
                if let command = SnapCommand(rawValue: name) { shortcuts[command] = shortcut }
            }
        }
        read(.after, &after)
        read(.autosave, &autosave)
        read(.folder, &folder)
        read(.format, &format)
        read(.remember, &remember)
        read(.windowShadow, &windowShadow)
        read(.movieFolder, &movieFolder)
        read(.frameRate, &frameRate)
        read(.countdown, &countdown)
        read(.showsClicks, &showsClicks)
        read(.systemAudio, &systemAudio)
        read(.microphone, &microphone)
    }
}

final class SnapPreferences: ObservableObject {
    private static let key = "preferences.v1"
    private let defaults: UserDefaults

    @Published var settings: SnapSettings {
        didSet {
            guard settings != oldValue else { return }
            if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.key) }
            changed?(oldValue)
        }
    }
    /// Shortcuts another app already holds.
    @Published var taken: Set<SnapCommand> = []
    var changed: ((SnapSettings) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(SnapSettings.self, from: $0) } ?? SnapSettings()
    }

    /// One shortcut does one thing: assigning it takes it from any other command.
    func assign(_ shortcut: SnapShortcut?, to command: SnapCommand) {
        var next = settings
        if let shortcut {
            for (other, used) in next.shortcuts where other != command && used.matches(shortcut) {
                next.shortcuts[other] = nil
            }
        }
        next.shortcuts[command] = shortcut
        settings = next
    }
}
