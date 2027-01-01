import SwiftUI

/// The glass bar at the bottom while the whole picture is being changed.
struct EditorPanelView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        Group {
            switch model.panel {
            case .crop: CropPanel(model: model)
            case .resize: ResizePanel(model: model)
            case .adjust: AdjustPanel(model: model)
            case .backdrop: BackdropPanel(model: model)
            case .combine: CombinePanel(model: model)
            case .working(let title):
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(title)
                }
                .padding(.horizontal, 18).frame(height: 44)
            case nil: EmptyView()
            }
        }
        .font(.system(size: 13))
        .fixedSize()
        .glassSlab(cornerRadius: 22)
    }
}

private struct PanelButtons: View {
    @ObservedObject var model: EditorModel
    var title: String
    var isReady = true

    var body: some View {
        HStack(spacing: 8) {
            Button("Cancel", action: model.closePanel).systemGlassButton()
            Button(title, action: model.applyPanel).systemGlassProminent().disabled(!isReady)
        }
    }
}

private struct CropPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        HStack(spacing: 14) {
            if let size = model.cropSize {
                Text(verbatim: "\(Int(size.width)) × \(Int(size.height))").monospacedDigit().foregroundStyle(.secondary)
                    .frame(minWidth: 84)
            }
            PanelButtons(model: model, title: "Crop")
        }
        .padding(.leading, 16).padding(8)
    }
}

private struct ResizePanel: View {
    @ObservedObject var model: EditorModel
    @State private var keepsShape = true

    private var full: CGSize { model.canvas.state.size }
    private var size: CGSize { model.change.size ?? full }
    private var isReady: Bool {
        size != full && size.width >= 1 && size.height >= 1 && size.width * size.height <= ImageChange.largest
    }

    var body: some View {
        HStack(spacing: 10) {
            field("Width", size.width) { width in
                CGSize(width: width, height: keepsShape ? max(1, (width * full.height / full.width).rounded()) : size.height)
            }
            Toggle(isOn: $keepsShape) { Image(systemName: keepsShape ? "lock.fill" : "lock.open").frame(width: 14) }
                .toggleStyle(.button).buttonStyle(.borderless).help("Keep proportions").accessibilityLabel("Keep proportions")
            field("Height", size.height) { height in
                CGSize(width: keepsShape ? max(1, (height * full.width / full.height).rounded()) : size.width, height: height)
            }
            Menu("\(Int((size.width / full.width * 100).rounded())) %") {
                ForEach([200, 150, 75, 50, 25], id: \.self) { percent in
                    Button("\(percent) %") {
                        model.change.size = CGSize(width: max(1, (full.width * CGFloat(percent) / 100).rounded()),
                                                   height: max(1, (full.height * CGFloat(percent) / 100).rounded()))
                    }
                }
            }
            .menuStyle(.button).buttonStyle(.borderless).fixedSize()
            PanelButtons(model: model, title: "Resize", isReady: isReady).padding(.leading, 6)
        }
        .padding(.leading, 16).padding(8)
    }

    private func field(_ name: String, _ value: CGFloat, _ change: @escaping (CGFloat) -> CGSize) -> some View {
        HStack(spacing: 6) {
            Text(name).foregroundStyle(.secondary)
            TextField(name, value: Binding(get: { Int(value) }, set: { model.change.size = change(CGFloat(max(1, min(60_000, $0)))) }),
                      format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder).frame(width: 62).multilineTextAlignment(.trailing).labelsHidden()
                .onSubmit { if isReady { model.applyPanel() } }
        }
    }
}

private struct PanelSlider: View {
    var name: String
    @Binding var value: Double
    var range: ClosedRange<Double>

    var body: some View {
        HStack(spacing: 8) {
            Text(name).foregroundStyle(.secondary)
            Slider(value: $value, in: range).controlSize(.small).frame(width: 96).accessibilityLabel(name)
        }
    }
}

private struct AdjustPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        HStack(spacing: 16) {
            PanelSlider(name: "Brightness", value: $model.change.brightness, range: -0.4...0.4)
            PanelSlider(name: "Contrast", value: $model.change.contrast, range: 0.5...1.5)
            PanelSlider(name: "Color", value: $model.change.saturation, range: 0...2)
            PanelButtons(model: model, title: "Apply", isReady: model.change != ImageChange())
        }
        .padding(.leading, 16).padding(8)
    }
}

private struct BackdropPanel: View {
    @ObservedObject var model: EditorModel

    private var largest: Double { Double(min(model.canvas.state.size.width, model.canvas.state.size.height)) * 0.3 }
    private static let colors: [(String, NSColor?)] = [
        ("White", .white), ("Grey", NSColor(white: 0.85, alpha: 1)), ("Black", .black), ("None", nil)]

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 4) {
                ForEach(Self.colors, id: \.0) { name, color in
                    Button { model.change.backdrop = color } label: { swatch(color) }
                        .buttonStyle(.plain).help(name).accessibilityLabel(name)
                }
                ColorPicker("Other color", selection: Binding(
                    get: { Color(nsColor: model.change.backdrop ?? .white) }, set: { model.change.backdrop = NSColor($0) }),
                    supportsOpacity: false).labelsHidden().controlSize(.small).help("Other color")
            }
            PanelSlider(name: "Space", value: number(\.padding), range: 0...max(1, largest))
            PanelSlider(name: "Corners", value: number(\.radius), range: 0...Double(40 * model.canvas.scale))
            Toggle("Shadow", isOn: $model.change.shadow).toggleStyle(.switch).controlSize(.small)
            PanelButtons(model: model, title: "Apply")
        }
        .padding(.leading, 12).padding(8)
    }

    private func number(_ path: WritableKeyPath<ImageChange, CGFloat>) -> Binding<Double> {
        Binding(get: { Double(model.change[keyPath: path]) }, set: { model.change[keyPath: path] = CGFloat($0).rounded() })
    }

    private func swatch(_ color: NSColor?) -> some View {
        let isOn = model.change.backdrop == color
        return ZStack {
            if let color { Circle().fill(Color(nsColor: color)) }
            else { Image(systemName: "circle.slash").font(.system(size: 17)).foregroundStyle(.secondary) }
        }
        .overlay(Circle().strokeBorder(Color.primary.opacity(color == nil ? 0 : 0.2)))
        .frame(width: 18, height: 18).padding(3)
        .overlay(Circle().strokeBorder(Color.primary.opacity(isOn ? 0.85 : 0), lineWidth: 1.5))
        .contentShape(Circle())
    }
}

/// Thumbnails in order. Drag one to move it, press the cross to take it out.
private struct CombinePanel: View {
    @ObservedObject var model: EditorModel
    @State private var dragged: UUID?
    @State private var hovered: UUID?
    private static let step: CGFloat = 52

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                ForEach(model.pile.items) { item in thumbnail(item) }
                Button(action: model.pickPictures) { RoundIcon(symbol: "plus", diameter: 30) }
                    .buttonStyle(.glassRound).help("Add pictures").accessibilityLabel("Add pictures")
            }
            .coordinateSpace(name: "pile")
            Picker("Direction", selection: $model.pile.vertical) {
                Image(systemName: "rectangle.split.1x2").accessibilityLabel("Stacked").tag(true)
                Image(systemName: "rectangle.split.2x1").accessibilityLabel("Side by side").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            PanelSlider(name: "Space", value: Binding(get: { Double(model.pile.gap) }, set: { model.pile.gap = CGFloat($0).rounded() }),
                        range: 0...Double(60 * model.canvas.scale))
            Toggle(model.pile.vertical ? "Same width" : "Same height", isOn: $model.pile.matches).toggleStyle(.switch).controlSize(.small)
                .help("Shrinks the larger pictures so the edges line up")
            PanelButtons(model: model, title: "Combine", isReady: model.pile.items.count > 1)
        }
        .padding(.leading, 6).padding(8)
    }

    private func thumbnail(_ item: PicturePile.Item) -> some View {
        Image(decorative: item.image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            .frame(width: Self.step - 6, height: 34).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
            .opacity(dragged == item.id ? 0.5 : 1)
            .overlay(alignment: .topTrailing) {
                if hovered == item.id, dragged == nil, model.pile.items.count > 1 {
                    Button { model.pile.items.removeAll { $0.id == item.id } } label: {
                        Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.6)).font(.system(size: 14))
                    }
                    .buttonStyle(.plain).offset(x: 5, y: -5).accessibilityLabel("Remove")
                }
            }
            .onHover { hovered = $0 ? item.id : hovered == item.id ? nil : hovered }
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("pile")).onChanged { value in
                dragged = item.id
                withAnimation(.easeOut(duration: 0.15)) { model.pile.move(item.id, to: Int(value.location.x / Self.step)) }
            }.onEnded { _ in dragged = nil })
    }
}
