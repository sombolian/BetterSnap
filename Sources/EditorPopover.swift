import SwiftUI

/// Colour, size and the few choices of one tool.
struct StylePopover: View {
    @ObservedObject var model: EditorModel
    var tool: EditorTool

    private var style: EditorStyles.Style { model.style(for: tool) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if tool.isShape {
                Picker("Shape", selection: Binding(get: { tool }, set: model.pickShape)) {
                    ForEach(EditorTool.shapes, id: \.self) { Image(systemName: $0.symbol).accessibilityLabel($0.name).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            if tool == .hide {
                Picker("Style", selection: Binding(get: { style.cover }, set: { cover in
                    model.restyle(tool) { $0.cover = cover }
                    model.endStyling()
                })) {
                    ForEach(Cover.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            if tool.hasColor { swatches }
            if tool == .eraser {
                Button("Erase everything") {
                    model.canvas.deleteAll()
                    model.popover = nil
                }
                .frame(maxWidth: .infinity)
            } else if tool != .hide || style.cover != Cover.solid.rawValue {
                size
            }
            if tool.fills {
                Toggle(tool == .text ? "Background" : "Fill", isOn: Binding(get: { style.filled }, set: { filled in
                    model.restyle(tool) { $0.filled = filled }
                    model.endStyling()
                }))
                .toggleStyle(.switch).controlSize(.small)
            }
        }
        .font(.system(size: 13))
        .padding(16)
        .frame(width: tool == .eraser ? 180 : 268)
    }

    private var swatches: some View {
        HStack(spacing: 0) {
            ForEach(EditorStyles.palette, id: \.name) { name, color in
                let isOn = Self.same(style.ink, color)
                Button {
                    model.restyle(tool) { $0.ink = color }
                    model.endStyling()
                } label: {
                    Circle().fill(Color(nsColor: color))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.18)))
                        .frame(width: 18, height: 18)
                        .padding(3)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(isOn ? 0.85 : 0), lineWidth: 1.5))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name).accessibilityAddTraits(isOn ? .isSelected : [])
                Spacer(minLength: 0)
            }
            ColorPicker("Other color", selection: Binding(get: { Color(nsColor: style.ink) }, set: { color in
                model.restyle(tool) { $0.ink = NSColor(color) }
                model.endStyling()
            }), supportsOpacity: false)
            .labelsHidden().controlSize(.small).help("Other color")
        }
    }

    private var size: some View {
        HStack(spacing: 10) {
            Circle().fill(.secondary).frame(width: 4, height: 4)
            Slider(value: Binding(get: { style.size }, set: { size in model.restyle(tool) { $0.size = size } }),
                   in: tool.sizes) { editing in if !editing { model.endStyling() } }
                .controlSize(.small).accessibilityLabel(tool == .hide ? "Strength" : "Size")
            Circle().fill(.secondary).frame(width: 11, height: 11)
        }
    }

    private static func same(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let a = a.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent)
            + abs(a.blueComponent - b.blueComponent) < 0.02
    }
}
