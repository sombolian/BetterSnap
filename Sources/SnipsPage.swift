import SwiftUI

/// The first page: start a snip, and the last ones taken.
struct SnipsPage: View {
    @ObservedObject var recents: RecentSnips
    @ObservedObject var preferences: SnapPreferences
    var newSnip: () -> Void
    var open: (RecentSnips.Item) -> Void
    var menu: (RecentSnips.Item) -> [SnipAction]
    var drag: (RecentSnips.Item) -> NSItemProvider

    private let columns = [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 14)]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Button(action: newSnip) {
                    Label("New snip", systemImage: "plus.viewfinder").padding(.horizontal, 6)
                }
                .controlSize(.large).systemGlassProminent()
                if let shortcut = preferences.settings.shortcuts[.area] {
                    Text("or press \(shortcut.label)").font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            if recents.items.isEmpty {
                empty
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(recents.items) { item in
                        SnipTile(item: item, image: recents.thumbnails[item.id], actions: menu(item)) { open(item) }
                            .onDrag { drag(item) }
                    }
                }
            }
        }
        .onAppear { recents.isShown = true }
        .onDisappear { recents.isShown = false }
    }

    private var empty: some View {
        Text(preferences.settings.remember ? "Your snips appear here." : "Recent snips are off in General.")
            .font(.system(size: 13)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 260)
    }
}

/// One entry of a snip's right-click menu, for SwiftUI and AppKit alike.
struct SnipAction: Identifiable {
    var title: String
    var symbol: String
    var isDestructive = false
    /// Starts a new section of the menu.
    var startsGroup = false
    var run: () -> Void
    var id: String { title }
}

private struct SnipTile: View {
    var item: RecentSnips.Item
    var image: NSImage?
    var actions: [SnipAction]
    var open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(hovering ? 0.12 : 0.06))
                    if let image {
                        Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                            .padding(9)
                    }
                }
                .frame(height: 104)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.appName ?? "Snip").font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(item.date, format: .relative(presentation: .named)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.leading, 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            ForEach(actions) { action in
                if action.startsGroup { Divider() }
                Button(role: action.isDestructive ? .destructive : nil, action: action.run) {
                    Label(action.title, systemImage: action.symbol)
                }
            }
        }
        .accessibilityLabel("Snip of \(item.appName ?? "the screen")")
    }
}
