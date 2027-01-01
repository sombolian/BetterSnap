import AppKit

/// The last colour and size of each tool, kept between snips and launches.
final class EditorStyles: ObservableObject {
    struct Style: Codable, Equatable {
        var color: [CGFloat]
        /// Points.
        var size: CGFloat
        var filled = false
        var cover = Cover.blur.rawValue

        var ink: NSColor {
            get { NSColor(srgbRed: color[0], green: color[1], blue: color[2], alpha: 1) }
            set {
                guard let c = newValue.usingColorSpace(.sRGB) else { return }
                color = [c.redComponent, c.greenComponent, c.blueComponent]
            }
        }
    }

    static let shared = EditorStyles(defaults: .standard)
    static let palette: [(name: String, color: NSColor)] = [
        ("Red", NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)),
        ("Orange", NSColor(srgbRed: 1, green: 0.58, blue: 0, alpha: 1)),
        ("Yellow", NSColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1)),
        ("Green", NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1)),
        ("Blue", NSColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1)),
        ("Purple", NSColor(srgbRed: 0.69, green: 0.32, blue: 0.87, alpha: 1)),
        ("Black", NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)),
        ("White", NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ]

    @Published private var styles: [String: Style] { didSet { save() } }
    /// What the shapes button draws.
    @Published var shape: EditorTool { didSet { save() } }
    private let defaults: UserDefaults?
    private let key = "editor.styles"

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        let data = defaults?.data(forKey: key)
        let saved = data.flatMap { try? JSONDecoder().decode([String: Style].self, from: $0) } ?? [:]
        styles = saved.filter { $0.value.color.count == 3 }
        shape = defaults?.string(forKey: key + ".shape").flatMap(EditorTool.init).flatMap { $0.isShape ? $0 : nil } ?? .arrow
    }

    subscript(tool: EditorTool) -> Style {
        get {
            var style = styles[tool.rawValue] ?? Self.initial(tool)
            style.size = min(tool.sizes.upperBound, max(tool.sizes.lowerBound, style.size))
            return style
        }
        set { styles[tool.rawValue] = newValue }
    }

    private static func initial(_ tool: EditorTool) -> Style {
        let size: CGFloat = switch tool {
        case .highlighter: 16
        case .text: 20
        case .step: 15
        case .hide: 10
        case .arrow: 5
        case .measure: 1.5
        default: 3.5
        }
        var style = Style(color: [1, 0.23, 0.19], size: size)
        if tool == .highlighter { style.ink = palette[2].color }
        return style
    }

    private func save() {
        defaults?.set(try? JSONEncoder().encode(styles), forKey: key)
        defaults?.set(shape.rawValue, forKey: key + ".shape")
    }
}
