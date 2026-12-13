import SwiftUI

/// One pane, drawn as a card: tab strip, path bar, file list and status line.
struct PaneView: View {
    @Environment(AppState.self) private var app
    let side: Side

    var body: some View {
        let pane = app.pane(side)
        let tab = pane.tab
        let isActive = app.activeSide == side
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        VStack(spacing: 0) {
            TabStrip(pane: pane, isActive: isActive) { app.focus(side) }
            PathBar(tab: tab) { app.focus(side) }
            if tab.isFilterShown {
                FilterBar(tab: tab, side: side)
            }
            Divider().opacity(0.6)
            FileTableView(
                app: app,
                side: side,
                tab: tab,
                version: tab.version,
                selection: tab.selection,
                sortKey: tab.sortKey,
                ascending: tab.ascending,
                isActive: isActive,
                focusRequest: app.focusRequest,
                renameRequest: app.renameRequest
            )
            .overlay { placeholder(for: tab) }
            Divider().opacity(0.6)
            StatusBar(tab: tab)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(
                isActive ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.12),
                lineWidth: isActive ? 1.5 : 1
            )
        }
        .shadow(color: .black.opacity(isActive ? 0.10 : 0.04), radius: isActive ? 6 : 2, y: 1)
        // A tab restored from last time reads its folder when it first comes into view.
        .onChange(of: tab.id, initial: true) { tab.wake() }
        .animation(.easeOut(duration: 0.15), value: isActive)
    }

    @ViewBuilder
    private func placeholder(for tab: TabState) -> some View {
        if tab.isRemote, tab.isLoading, tab.items.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text("Loading from the server…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .allowsHitTesting(false)
        } else if let message = tab.errorMessage {
            ContentUnavailableView {
                Label(
                    "This folder can't be shown",
                    systemImage: tab.isRemote ? "wifi.exclamationmark" : "lock.slash"
                )
            } description: {
                Text(tab.isRemote ? message + "\nPress ⌘R to try again." : message)
            }
            .allowsHitTesting(false)
        } else if tab.items.isEmpty, !tab.isLoading, tab.unfilteredCount > 0 {
            ContentUnavailableView {
                Label("No matches", systemImage: "magnifyingglass")
            } description: {
                Text("Nothing in this folder has “\(tab.filterText)” in its name. Press Esc to show everything.")
            }
            .allowsHitTesting(false)
        } else if tab.items.isEmpty, !tab.isLoading {
            ContentUnavailableView {
                Label("Empty folder", systemImage: "folder")
            } description: {
                Text("Drop files here or press F7 to make a new folder.")
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Tabs

private struct TabStrip: View {
    @Environment(AppState.self) private var app
    let pane: PaneState
    let isActive: Bool
    let activate: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(pane.tabs.enumerated()), id: \.element.id) { index, tab in
                        TabChip(
                            // ⌘1 to ⌘9 act on the active pane, so only its tabs show a number.
                            number: app.showsTabNumbers && isActive && index < 9 ? index + 1 : nil,
                            title: tab.title,
                            path: tab.location,
                            isRemote: tab.isRemote,
                            isSelected: index == pane.activeIndex,
                            isActivePane: isActive,
                            canClose: pane.tabs.count > 1,
                            select: {
                                pane.activeIndex = index
                                activate()
                            },
                            close: { pane.closeTab(at: index) }
                        )
                    }
                }
                .padding(.horizontal, 8)
            }
            Button {
                pane.addTab(url: pane.tab.url, showHidden: app.showHidden)
                activate()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.trailing, 8)
            .help("New Tab (⌘T)")
        }
        .frame(height: 38)
    }
}

private struct TabChip: View {
    /// The digit that ⌘ jumps to this tab with, shown in place of the icon while ⌘ is held.
    let number: Int?
    let title: String
    let path: String
    let isRemote: Bool
    let isSelected: Bool
    let isActivePane: Bool
    let canClose: Bool
    let select: () -> Void
    let close: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isRemote ? "network" : (isSelected ? "folder.fill" : "folder"))
                .font(.system(size: 11))
                .foregroundStyle(isSelected && isActivePane ? Color.accentColor : Color.secondary)
                .opacity(number == nil ? 1 : 0)
                // Drawn over the icon, so the tab keeps its width.
                .overlay {
                    if let number {
                        Text("\(number)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(width: 15, height: 15)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .transition(.opacity)
                    }
                }
            Text(title)
                .lineLimit(1)
                .foregroundStyle(isSelected ? .primary : .secondary)
                .fontWeight(isSelected ? .medium : .regular)
            if canClose {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .opacity(isHovering ? 1 : 0)
                .help("Close Tab (⌘W)")
            }
        }
        .font(.system(size: 12))
        .padding(.leading, 10)
        .padding(.trailing, canClose ? 6 : 10)
        .frame(height: 26)
        .frame(maxWidth: 220)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(isSelected ? 0.09 : (isHovering ? 0.05 : 0)))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { isHovering = $0 }
        .help(path)
        .animation(.easeOut(duration: 0.12), value: number)
    }
}

// MARK: - Path

private struct PathBar: View {
    let tab: TabState
    let activate: () -> Void

    private struct Crumb: Identifiable {
        let url: URL
        let name: String
        var id: String { url.locationKey }
    }

    private var crumbs: [Crumb] {
        if let id = tab.url.connectionID {
            // On a server the first crumb is the server itself.
            var path = "/"
            var result = [Crumb(
                url: RemoteURL.make(id, path: path, isDirectory: true),
                name: Remotes.shared.name(for: id)
            )]
            for part in tab.url.remotePath.split(separator: "/") {
                path = RemoteURL.join(path, String(part))
                result.append(Crumb(url: RemoteURL.make(id, path: path, isDirectory: true), name: String(part)))
            }
            return result
        }
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        var result = [Crumb(url: current, name: FileManager.default.displayName(atPath: "/"))]
        for part in tab.url.pathComponents.dropFirst() {
            current.appendPathComponent(part, isDirectory: true)
            result.append(Crumb(url: current, name: part))
        }
        return result
    }

    var body: some View {
        HStack(spacing: 0) {
            navButton("chevron.left", help: "Back (⌘[)", enabled: tab.canGoBack) { tab.goBack() }
            navButton("chevron.right", help: "Forward (⌘])", enabled: tab.canGoForward) { tab.goForward() }
            navButton("arrow.up", help: "Enclosing Folder (⌘↑)", enabled: tab.canGoUp) { tab.goUp() }

            ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    let crumbs = crumbs
                    ForEach(Array(crumbs.enumerated()), id: \.element.id) { index, crumb in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        CrumbButton(name: crumb.name, isLast: index == crumbs.count - 1) {
                            tab.navigate(to: crumb.url)
                            activate()
                        }
                        .id(crumb.id)
                    }
                }
                .padding(.horizontal, 6)
            }
            // Keep the current folder in view when the path is longer than the bar.
            .onChange(of: tab.url, initial: true) { _, url in
                // After the new crumbs are laid out; before that there is nothing to scroll to.
                DispatchQueue.main.async {
                    proxy.scrollTo(url.locationKey, anchor: .trailing)
                }
            }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
    }

    private func navButton(_ symbol: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            activate()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? .secondary : .quaternary)
        .disabled(!enabled)
        .help(help)
    }
}

private struct CrumbButton: View {
    let name: String
    let isLast: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(name)
                .font(.system(size: 12, weight: isLast ? .medium : .regular))
                .foregroundStyle(isLast ? .primary : .secondary)
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(isHovering ? 0.07 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

// MARK: - Filter

/// A field above the list: only names containing what is typed stay listed.
private struct FilterBar: View {
    @Environment(AppState.self) private var app
    let tab: TabState
    let side: Side

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tab.filterText.isEmpty ? Color.secondary : Color.accentColor)
            TextField("Filter by name", text: Binding(
                get: { tab.filterText },
                set: { tab.setFilter($0) }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .focused($isFocused)
            // Return or ↓ hands the keyboard to the list, with the filter still on.
            .onSubmit { app.focus(side) }
            .onKeyPress(.downArrow) {
                app.focus(side)
                return .handled
            }
            .onExitCommand(perform: close)

            Button(action: close) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Show everything again (Esc)")
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .onChange(of: app.filterFocusRequest, initial: true) {
            if app.activeSide == side { isFocused = true }
        }
    }

    private func close() {
        tab.clearFilter()
        app.focus(side)
    }
}

// MARK: - Status

private struct StatusBar: View {
    let tab: TabState

    private var summary: String {
        let count = tab.items.count
        var text = count == 1 ? "1 item" : "\(count) items"
        if !tab.filterText.isEmpty {
            text = "\(count) of \(tab.unfilteredCount) items"
        }
        let selected = tab.items.filter { tab.selection.contains($0.url) }
        if !selected.isEmpty {
            text += " · \(selected.count) selected"
            let bytes = selected.compactMap(\.size).reduce(0, +)
            if bytes > 0 {
                text += " (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))"
            }
        }
        return text
    }

    var body: some View {
        HStack {
            Text(summary)
            Spacer()
            if let free = tab.freeSpace {
                Text("\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free")
            }
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 24)
    }
}
