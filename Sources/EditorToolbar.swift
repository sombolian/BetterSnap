import SwiftUI

// The toolbar is three pieces of glass: tools in the middle, and at the right
// what happens to the picture. In text mode the text actions take the middle.

/// One symbol in a glass bar. Chosen ones sit on a quiet shape, like in Apple's own bars.
struct BarButton: View {
    var name: String
    var symbol: String
    var key = ""
    var isOn = false
    var action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 32, height: 28)
                .background(Capsule().fill(Color.primary.opacity(isOn ? 0.16 : hovering && isEnabled ? 0.07 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.primary.opacity(isEnabled ? (isOn ? 1 : 0.82) : 0.3))
        .onHover { hovering = $0 }
        .help(key.isEmpty ? name : "\(name)  \(key.uppercased())")
        .accessibilityLabel(name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A word in a glass bar. `done` takes its place for a moment, in the same width.
struct BarText: View {
    var title: String
    var done: String?
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title).opacity(done == nil ? 1 : 0)
                .overlay { if let done { Text(done) } }
                .font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize()
                .foregroundStyle(Color.primary.opacity(0.88))
                .padding(.horizontal, 10).frame(height: 28)
                .background(Capsule().fill(Color.primary.opacity(hovering ? 0.07 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct Bar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 1) { content }.padding(4).glassIsland(in: Capsule())
    }
}

private struct BarDivider: View {
    var body: some View { Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 16).padding(.horizontal, 5) }
}

struct EditorNewButton: View {
    var action: () -> Void
    var body: some View { Bar { BarButton(name: "New snip", symbol: "plus", key: "⌘N", action: action) } }
}

struct EditorTools: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var styles: EditorStyles

    init(model: EditorModel) {
        self.model = model
        styles = model.styles
    }

    var body: some View {
        HStack(spacing: 8) {
            Bar {
                if model.isReadingText { textActions } else { tools }
            }
            Bar {
                BarButton(name: "Undo", symbol: "arrow.uturn.backward", key: "⌘Z", action: model.undo).disabled(!model.canUndo)
                BarButton(name: "Redo", symbol: "arrow.uturn.forward", key: "⇧⌘Z", action: model.redo).disabled(!model.canRedo)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.isReadingText)
        .fixedSize()
    }

    // MARK: Drawing

    @ViewBuilder private var tools: some View {
        tool(.select)
        tool(.pen)
        tool(.highlighter)
        tool(.eraser)
        tool(shape, isOn: model.tool.isShape)
        tool(.text)
        tool(.step)
        tool(.hide)
        tool(.crop)
        StyleButton(model: model)
        BarDivider()
        textButton
    }

    private var shape: EditorTool { model.tool.isShape ? model.tool : styles.shape }

    private func tool(_ tool: EditorTool, isOn: Bool? = nil) -> some View {
        BarButton(name: tool.isShape ? "Shapes" : tool.name, symbol: tool.symbol, key: tool.key,
                  isOn: isOn ?? (model.tool == tool)) { model.press(tool) }
            .popover(isPresented: Binding(get: { model.popover == tool && !model.popoverAtColor },
                                          set: { if !$0, !model.popoverAtColor { model.popover = nil } }),
                     arrowEdge: .bottom) { StylePopover(model: model, tool: tool) }
    }

    private var textButton: some View {
        BarButton(name: "Text actions", symbol: "text.viewfinder", key: "⌘T", isOn: model.isReadingText, action: model.toggleText)
    }

    // MARK: Text

    @ViewBuilder private var textActions: some View {
        textButton
        BarDivider()
        if let page = model.page {
            if page.isEmpty {
                Text("No text found")
                    .font(.system(size: 13)).foregroundStyle(.secondary).padding(.horizontal, 10).frame(height: 28)
            } else {
                BarText(title: "Copy all text", done: model.done == .copiedText ? "Copied" : nil, action: model.copyAllText)
                BarText(title: "Quick redact") { model.redact([.email, .phone]) }
                    .help("Cover emails and phone numbers")
                Menu {
                    Button("Emails and phone numbers") { model.redact([.email, .phone]) }
                    Button("Emails") { model.redact([.email]) }
                    Button("Phone numbers") { model.redact([.phone]) }
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 18, height: 28)
                .foregroundStyle(.secondary).padding(.leading, -8).accessibilityLabel("What to redact")
                if page.table != nil { BarText(title: "Copy as table", action: model.copyTable) }
            }
        } else {
            ProgressView().controlSize(.small).frame(width: 60, height: 28)
        }
    }
}

/// The current colour. Opens the style of the tool or of the selected mark.
private struct StyleButton: View {
    @ObservedObject var model: EditorModel
    @State private var hovering = false

    private var tool: EditorTool { model.styledTool }

    var body: some View {
        Button {
            model.popoverAtColor = true
            model.popover = model.popover == nil ? tool : nil
        } label: {
            ZStack {
                if tool.hasColor {
                    Circle().fill(Color(nsColor: model.style(for: tool).ink))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.25)))
                } else {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 13, weight: .medium))
                }
            }
            .frame(width: 15, height: 15)
            .frame(width: 32, height: 28)
            .background(Capsule().fill(Color.primary.opacity(hovering ? 0.07 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(!tool.hasStyle)
        .opacity(tool.hasStyle ? 1 : 0.3)
        .help("Color and size")
        .accessibilityLabel("Color and size")
        .popover(isPresented: Binding(get: { model.popover != nil && model.popoverAtColor },
                                      set: { if !$0, model.popoverAtColor { model.popover = nil } }),
                 arrowEdge: .bottom) { StylePopover(model: model, tool: tool) }
    }
}

struct EditorOutput: View {
    @ObservedObject var model: EditorModel
    @State private var shareAnchor = AnchorView()

    var body: some View {
        Bar {
            BarButton(name: "Copy", symbol: model.done == .copied ? "checkmark" : "doc.on.doc", key: "⌘C", action: model.copyPicture)
            BarButton(name: "Save", symbol: model.done == .saved ? "checkmark" : "square.and.arrow.down", key: "⌘S") { model.save() }
            BarButton(name: "Share", symbol: "square.and.arrow.up") { model.share(from: shareAnchor) }
                .background(Anchor(view: shareAnchor))
            Menu { EditorMenu(model: model) } label: {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium)).frame(width: 32, height: 28)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .frame(width: 32, height: 28)
            .help("More").accessibilityLabel("More")
        }
        .fixedSize()
        .padding(.trailing, 6)
    }
}

/// Everything that is not needed for most snips.
private struct EditorMenu: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        Button("Spotlight", systemImage: EditorTool.spotlight.symbol) { model.choose(.spotlight) }
        Button("Measure", systemImage: EditorTool.measure.symbol) { model.choose(.measure) }
        Divider()
        Menu("Rotate and flip", systemImage: "rotate.right") {
            Button("Rotate left") { model.apply(ImageChange(turns: 3)) }
            Button("Rotate right") { model.apply(ImageChange(turns: 1)) }
            Button("Flip horizontally") { model.apply(ImageChange(flipX: true)) }
            Button("Flip vertically") { model.apply(ImageChange(flipY: true)) }
        }
        Button("Resize…", systemImage: "arrow.up.left.and.arrow.down.right") { model.open(.resize) }
        Button("Adjust…", systemImage: "slider.horizontal.3") { model.open(.adjust) }
        Button("Background…", systemImage: "photo.on.rectangle") { model.open(.backdrop) }
        Button("Remove background", systemImage: "person.crop.rectangle") { model.removeBackground() }
        Button("Combine with…", systemImage: "rectangle.split.1x2") { model.pickPictures() }
        Divider()
        Button("Pin on top", systemImage: "pin") { model.pin() }
        if model.services?.canUpload == true { Button("Upload", systemImage: "icloud.and.arrow.up") { model.upload() } }
        Divider()
        Button("Actual size") { model.viewport.setZoom(1) }
        Button("Zoom to fit") { model.viewport.fit() }
    }
}

/// A plain view for AppKit to point at.
final class AnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct Anchor: NSViewRepresentable {
    let view: AnchorView
    func makeNSView(context: Context) -> AnchorView { view }
    func updateNSView(_ view: AnchorView, context: Context) {}
}
