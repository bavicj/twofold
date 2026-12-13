import SwiftUI

/// Left menu: favourite folders, mounted volumes and saved servers. Clicking one opens it in the active pane.
struct SidebarView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        let activeURL = app.activePane.tab.url
        // A folder on a server never counts as one of the local places, even with the same path.
        let current = activeURL.isRemote ? "" : activeURL.path
        let currentKey = activeURL.locationKey

        List {
            Section("Favourites") {
                ForEach(app.favorites, id: \.self) { url in
                    SidebarRow(
                        symbol: url.isRemote ? "externaldrive.connected.to.line.below" : Self.symbol(forFolder: url),
                        name: name(of: url),
                        path: url.isRemote
                            ? "\(Remotes.shared.name(for: url.connectionID)): \(url.remotePath)"
                            : url.path,
                        isCurrent: url.isRemote ? url.locationKey == currentKey : url.path == current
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

            if !app.connections.isEmpty {
                Section("Connections") {
                    ForEach(app.connections) { connection in
                        SidebarRow(
                            symbol: connection.kind == .sftp ? "lock.shield" : "network",
                            name: connection.displayName,
                            path: connection.summary,
                            isCurrent: activeURL.connectionID == connection.id,
                            isBusy: app.connectingID == connection.id
                        ) {
                            app.connect(connection)
                        }
                        .contextMenu {
                            Button("Open in New Tab") { app.connect(connection, in: .newTab) }
                            Button("Open in Other Pane") { app.connect(connection, in: .otherPane) }
                            Divider()
                            if connection.kind == .sftp {
                                Button("Open Terminal") { app.openTerminal(on: connection, folder: nil) }
                            }
                            Button("Edit…") { app.editingConnection = connection }
                            Button("Disconnect") { app.disconnect(connection) }
                                .disabled(!app.isShowing(connection))
                            Divider()
                            Button("Remove…") { app.deleteConnection(connection) }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                app.newConnection()
            } label: {
                Label("New Connection", systemImage: "plus.circle")
                    .font(.system(size: 12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .help("Add an SFTP or FTP server (⌘K)")
        }
        .dropDestination(for: URL.self) { urls, _ in
            app.addFavorites(urls)
            return true
        }
    }

    private func name(of url: URL) -> String {
        if url.isRemote {
            return url.remotePath == "/" ? Remotes.shared.name(for: url.connectionID) : url.lastPathComponent
        }
        return url.path == "/" ? FileManager.default.displayName(atPath: "/") : url.lastPathComponent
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
    var isBusy = false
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

            if isBusy {
                ProgressView()
                    .controlSize(.small)
            }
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
