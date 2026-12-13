import SwiftUI

/// Left menu: favourite folders and mounted volumes. Clicking one opens it in the active pane.
struct SidebarView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let current = app.activePane.tab.url.path

        List {
            Section("Favourites") {
                ForEach(app.favorites, id: \.self) { url in
                    SidebarRow(
                        symbol: Self.symbol(forFolder: url),
                        name: name(of: url),
                        path: url.path,
                        isCurrent: url.path == current
                    ) {
                        app.open(url)
                    }
                    .contextMenu {
                        Button("Open in New Tab") { app.openInNewTab(url) }
                        Button("Open in Other Pane") { app.openInOtherPane(url) }
                        Divider()
                        Button("Remove from Favourites") { app.removeFavorite(url) }
                    }
                }
                .onMove { app.moveFavorites(from: $0, to: $1) }
            }

            Section("Locations") {
                ForEach(app.volumes) { volume in
                    SidebarRow(
                        symbol: volume.isEjectable ? "externaldrive" : "internaldrive",
                        name: volume.name,
                        path: volume.url.path,
                        isCurrent: volume.url.path == current,
                        onEject: volume.isEjectable ? { app.eject(volume) } : nil
                    ) {
                        app.open(volume.url)
                    }
                    .contextMenu {
                        Button("Open in New Tab") { app.openInNewTab(volume.url) }
                        Button("Open in Other Pane") { app.openInOtherPane(volume.url) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .dropDestination(for: URL.self) { urls, _ in
            app.addFavorites(urls)
            return true
        }
    }

    private func name(of url: URL) -> String {
        url.path == "/" ? FileManager.default.displayName(atPath: "/") : url.lastPathComponent
    }

    private static func symbol(forFolder url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        switch url.path {
        case home: return "house"
        case home + "/Desktop": return "menubar.dock.rectangle"
        case home + "/Documents": return "doc"
        case home + "/Downloads": return "arrow.down.circle"
        case home + "/Pictures": return "photo"
        case home + "/Music": return "music.note"
        case home + "/Movies": return "film"
        case "/Applications": return "square.grid.2x2"
        case "/": return "internaldrive"
        default: return "folder"
        }
    }
}

private struct SidebarRow: View {
    let symbol: String
    let name: String
    let path: String
    let isCurrent: Bool
    var onEject: (() -> Void)?
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 20)
                    Text(name)
                        .lineLimit(1)
                        .fontWeight(isCurrent ? .medium : .regular)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let onEject {
                Button(action: onEject) {
                    Image(systemName: "eject.fill").font(.system(size: 10))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Eject “\(name)”")
            }
        }
        .padding(.vertical, 2)
        .onHover { isHovering = $0 }
        .listRowBackground(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(isCurrent ? 0.10 : (isHovering ? 0.05 : 0)))
                .padding(.horizontal, 10)
        )
        .help(path)
    }
}
