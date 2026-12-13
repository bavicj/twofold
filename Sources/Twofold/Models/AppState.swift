import AppKit
import Observation

enum Side: String {
    case left, right

    var other: Side { self == .left ? .right : .left }
}

struct Volume: Identifiable, Hashable {
    let url: URL
    let name: String
    let isEjectable: Bool

    var id: URL { url }
}

/// One of the two panes: a row of tabs with one of them showing.
@MainActor @Observable
final class PaneState {
    private(set) var tabs: [TabState]
    var activeIndex: Int

    init(urls: [URL], activeIndex: Int, showHidden: Bool) {
        tabs = urls.map { TabState(url: $0, showHidden: showHidden) }
        self.activeIndex = min(max(activeIndex, 0), urls.count - 1)
    }

    var tab: TabState { tabs[min(max(activeIndex, 0), tabs.count - 1)] }

    func addTab(url: URL, showHidden: Bool) {
        let index = min(activeIndex + 1, tabs.count)
        tabs.insert(TabState(url: url, showHidden: showHidden), at: index)
        activeIndex = index
    }

    /// Closes a tab; the last one stays. Returns whether a tab was closed.
    @discardableResult
    func closeTab(at index: Int) -> Bool {
        guard tabs.count > 1, tabs.indices.contains(index) else { return false }
        tabs.remove(at: index)
        if index < activeIndex { activeIndex -= 1 }
        activeIndex = min(activeIndex, tabs.count - 1)
        return true
    }

    func selectTab(offset: Int) {
        activeIndex = (activeIndex + offset + tabs.count) % tabs.count
    }
}

/// Everything the window shows: both panes, the sidebar lists and running operations.
@MainActor @Observable
final class AppState {
    static let shared = AppState()

    let left: PaneState
    let right: PaneState
    var activeSide: Side = .left
    /// Bumped to ask the active pane's file list to take keyboard focus.
    private(set) var focusRequest = 0
    private(set) var favorites: [URL]
    private(set) var volumes: [Volume] = []
    private(set) var showHidden: Bool
    private(set) var operations: [FileOperation] = []

    private enum Keys {
        static let favorites = "favorites"
        static let showHidden = "showHidden"
        static let activeSide = "activeSide"
        static func tabs(_ side: Side) -> String { "\(side.rawValue).tabs" }
        static func activeTab(_ side: Side) -> String { "\(side.rawValue).activeTab" }
    }

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    private init() {
        let defaults = UserDefaults.standard
        let home = Self.home
        let hidden = defaults.bool(forKey: Keys.showHidden)
        showHidden = hidden

        if let saved = defaults.stringArray(forKey: Keys.favorites) {
            favorites = saved.map { URL(fileURLWithPath: $0, isDirectory: true) }
        } else {
            favorites = [
                home,
                home.appendingPathComponent("Desktop", isDirectory: true),
                home.appendingPathComponent("Documents", isDirectory: true),
                home.appendingPathComponent("Downloads", isDirectory: true),
                URL(fileURLWithPath: "/Applications", isDirectory: true),
            ].filter { FileManager.default.fileExists(atPath: $0.path) }
        }

        left = PaneState(
            urls: Self.savedTabs(.left),
            activeIndex: defaults.integer(forKey: Keys.activeTab(.left)),
            showHidden: hidden
        )
        right = PaneState(
            urls: Self.savedTabs(.right),
            activeIndex: defaults.integer(forKey: Keys.activeTab(.right)),
            showHidden: hidden
        )
        if let side = defaults.string(forKey: Keys.activeSide).flatMap(Side.init(rawValue:)) {
            activeSide = side
        }

        refreshVolumes()
        let center = NSWorkspace.shared.notificationCenter
        let names = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification,
        ]
        for name in names {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshVolumes() }
            }
        }
    }

    // MARK: Panes

    func pane(_ side: Side) -> PaneState { side == .left ? left : right }
    var activePane: PaneState { pane(activeSide) }
    var otherPane: PaneState { pane(activeSide.other) }
    private var allTabs: [TabState] { left.tabs + right.tabs }

    /// Makes a pane the active one and gives its file list the keyboard.
    func focus(_ side: Side) {
        activeSide = side
        focusRequest += 1
    }

    func selectedItems() -> [FileItem] {
        let tab = activePane.tab
        return tab.items.filter { tab.selection.contains($0.url) }
    }

    // MARK: Navigation

    func open(_ url: URL) {
        activePane.tab.navigate(to: url)
        focus(activeSide)
    }

    func openInNewTab(_ url: URL) {
        activePane.addTab(url: url, showHidden: showHidden)
        focus(activeSide)
    }

    func openInOtherPane(_ url: URL) {
        otherPane.tab.navigate(to: url)
    }

    func openSelection() {
        let selected = selectedItems()
        if selected.count == 1, let item = selected.first, item.isBrowsable {
            activePane.tab.navigate(to: item.url)
            return
        }
        for item in selected where !item.isBrowsable {
            NSWorkspace.shared.open(item.url)
        }
    }

    func goHome() { open(Self.home) }

    func goToFolder() {
        guard let input = Dialogs.prompt(
            title: "Go to Folder",
            message: "Type a path, for example ~/Documents or /usr/local.",
            initial: activePane.tab.url.path,
            confirm: "Go"
        ) else { return }
        let path = (input as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            Dialogs.error("Folder not found", "Nothing exists at “\(path)”.")
            return
        }
        let url = URL(fileURLWithPath: path)
        if isDirectory.boolValue {
            open(url)
        } else {
            activePane.tab.navigate(to: url.deletingLastPathComponent(), selecting: url)
            focus(activeSide)
        }
    }

    func newTab() {
        openInNewTab(activePane.tab.url)
    }

    func toggleHidden() {
        showHidden.toggle()
        UserDefaults.standard.set(showHidden, forKey: Keys.showHidden)
        for tab in allTabs { tab.setShowHidden(showHidden) }
    }

    func reloadAll() {
        for tab in allTabs { tab.reload() }
    }

    // MARK: File actions

    func copyToOtherPane() {
        start(.copy, selectedItems().map(\.url), to: otherPane.tab.url)
    }

    func moveToOtherPane() {
        start(.move, selectedItems().map(\.url), to: otherPane.tab.url)
    }

    func newFolder() {
        let tab = activePane.tab
        guard let name = Dialogs.prompt(
            title: "New Folder",
            message: "Name of the new folder in “\(tab.title)”:",
            initial: "untitled folder",
            confirm: "Create"
        ) else { return }
        guard isValidName(name) else { return }
        let url = tab.url.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            tab.reload(selecting: url)
        } catch {
            Dialogs.error("Could not create the folder", error.localizedDescription)
        }
    }

    func renameSelection() {
        let selected = selectedItems()
        guard selected.count == 1, let item = selected.first else { return }
        guard let name = Dialogs.prompt(
            title: "Rename “\(item.name)”",
            initial: item.name,
            confirm: "Rename",
            selectStem: !item.isDirectory
        ), name != item.name else { return }
        guard isValidName(name) else { return }
        let target = item.url.deletingLastPathComponent().appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: item.url, to: target)
            activePane.tab.reload(selecting: target)
        } catch {
            Dialogs.error("Could not rename “\(item.name)”", error.localizedDescription)
        }
    }

    private func isValidName(_ name: String) -> Bool {
        if name.contains("/") || name == "." || name == ".." {
            Dialogs.error("That name can't be used", "A name cannot contain “/” or be “.” or “..”.")
            return false
        }
        return true
    }

    func trashSelection() {
        let urls = selectedItems().map(\.url)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.recycle(urls) { _, error in
            Task { @MainActor in
                if let error {
                    Dialogs.error("Could not move to the Trash", error.localizedDescription)
                }
                self.reloadAll()
            }
        }
    }

    func copyToPasteboard() {
        let urls = selectedItems().map(\.url)
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
    }

    func pasteFromPasteboard() {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        start(.copy, urls, to: activePane.tab.url)
    }

    func copyPaths() {
        let selected = selectedItems()
        let paths = selected.isEmpty ? [activePane.tab.url.path] : selected.map(\.url.path)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(paths.joined(separator: "\n"), forType: .string)
    }

    /// Copies or moves items into a folder, one item at a time, with progress.
    func start(_ kind: OperationKind, _ urls: [URL], to directory: URL) {
        var sources = urls
        if kind == .move {
            sources.removeAll { FileOps.sameFolder($0.deletingLastPathComponent(), directory) }
        }
        guard !sources.isEmpty else { return }

        let conflicts = sources.filter { source in
            let target = directory.appendingPathComponent(source.lastPathComponent)
            return !FileOps.sameFolder(source.deletingLastPathComponent(), directory)
                && FileManager.default.fileExists(atPath: target.path)
        }
        var policy = ConflictPolicy.keepBoth
        if let first = conflicts.first {
            guard let chosen = Dialogs.conflict(
                count: conflicts.count,
                sample: first.lastPathComponent,
                destination: directory
            ) else { return }
            policy = chosen
        }

        let operation = FileOperation(kind: kind, total: sources.count)
        operations.append(operation)
        Task {
            for source in sources {
                if operation.isCancelled { break }
                operation.currentName = source.lastPathComponent
                let failure = await Task.detached { () -> String? in
                    do {
                        try FileOps.perform(kind, source: source, into: directory, policy: policy)
                        return nil
                    } catch {
                        return "\(source.lastPathComponent): \(error.localizedDescription)"
                    }
                }.value
                if let failure { operation.errors.append(failure) }
                operation.completed += 1
            }
            operations.removeAll { $0.id == operation.id }
            reloadAll()
            if !operation.errors.isEmpty {
                let verb = kind == .copy ? "copied" : "moved"
                Dialogs.error(
                    "\(operation.errors.count) of \(operation.total) items could not be \(verb)",
                    operation.errors.prefix(8).joined(separator: "\n")
                )
            }
        }
    }

    // MARK: Favourites

    func isFavorite(_ url: URL) -> Bool {
        favorites.contains { FileOps.sameFolder($0, url) }
    }

    func addFavorites(_ urls: [URL]) {
        for url in urls where !isFavorite(url) {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            favorites.append(url)
        }
        saveFavorites()
    }

    func removeFavorite(_ url: URL) {
        favorites.removeAll { FileOps.sameFolder($0, url) }
        saveFavorites()
    }

    func moveFavorites(from offsets: IndexSet, to destination: Int) {
        favorites.move(fromOffsets: offsets, toOffset: destination)
        saveFavorites()
    }

    private func saveFavorites() {
        UserDefaults.standard.set(favorites.map(\.path), forKey: Keys.favorites)
    }

    // MARK: Volumes

    private func refreshVolumes() {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsRemovableKey]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? []
        volumes = urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let ejectable = url.path != "/" && (
                values?.volumeIsEjectable == true
                    || values?.volumeIsRemovable == true
                    || values?.volumeIsInternal == false
            )
            return Volume(
                url: url,
                name: values?.volumeName ?? url.lastPathComponent,
                isEjectable: ejectable
            )
        }
    }

    func eject(_ volume: Volume) {
        // Tabs showing the volume keep it busy, so move them away first.
        for tab in allTabs where FileOps.isInside(tab.url, ancestor: volume.url) {
            tab.navigate(to: Self.home)
        }
        Task {
            let failure = await Task.detached { () -> String? in
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let failure {
                Dialogs.error("Could not eject “\(volume.name)”", failure)
            }
            refreshVolumes()
        }
    }

    // MARK: Session

    private static func savedTabs(_ side: Side) -> [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: Keys.tabs(side)) ?? []
        let urls = paths.compactMap { path -> URL? in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return urls.isEmpty ? [home] : urls
    }

    /// Remembers the open tabs so the next launch starts where this one ended.
    func saveSession() {
        let defaults = UserDefaults.standard
        for side in [Side.left, .right] {
            defaults.set(pane(side).tabs.map(\.url.path), forKey: Keys.tabs(side))
            defaults.set(pane(side).activeIndex, forKey: Keys.activeTab(side))
        }
        defaults.set(activeSide.rawValue, forKey: Keys.activeSide)
    }
}

#if DEBUG
extension AppState {
    /// Shows a half-finished progress card, for `--snapshot --demo`.
    func debugShowSampleOperation() {
        let operation = FileOperation(kind: .copy, total: 12)
        operation.completed = 5
        operation.currentName = "Holiday photos 2026"
        operations.append(operation)
    }
}
#endif
