import Foundation
import Observation

/// Watches one folder and calls back when its contents change.
final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?

    init?(url: URL, onChange: @escaping () -> Void) {
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete],
            queue: .main
        )
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    deinit { source?.cancel() }
}

/// One tab: a folder, its listing, the selection and the back/forward history.
@MainActor @Observable
final class TabState: Identifiable {
    let id = UUID()

    private(set) var url: URL
    private(set) var items: [FileItem] = []
    /// Bumped whenever `items` is rebuilt, so the table knows to reload.
    private(set) var version = 0
    private(set) var errorMessage: String?
    private(set) var isLoading = false
    private(set) var freeSpace: Int64?
    private(set) var sortKey: SortKey = .name
    private(set) var ascending = true
    private(set) var showHidden: Bool
    var selection: Set<URL> = []
    /// Only names containing this text are listed. Empty shows everything.
    private(set) var filterText = ""
    /// Whether the filter field is on screen.
    var isFilterShown = false
    /// How many items the folder shows when nothing is filtered out.
    private(set) var unfilteredCount = 0

    private var backStack: [URL] = []
    private var forwardStack: [URL] = []

    @ObservationIgnored private var allItems: [FileItem] = []
    /// Everything in the folder, including what the view hides.
    var allListedItems: [FileItem] { allItems }
    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var loadToken = 0
    @ObservationIgnored private var pendingReload: Task<Void, Never>?
    /// True for a tab that has not read its folder yet; see `wake()`.
    @ObservationIgnored private var isAsleep = false

    /// `lazy` puts off reading the folder until the tab is first shown. Tabs on servers that
    /// come back at launch use it, so starting the app does not log in to every server at once.
    init(url: URL, showHidden: Bool, lazy: Bool = false) {
        self.url = url.asLocation
        self.showHidden = showHidden
        startWatching()
        if lazy {
            isAsleep = true
            isLoading = true
        } else {
            reload()
        }
    }

    /// Reads the folder of a lazy tab the first time the tab is shown.
    func wake() {
        if isAsleep { reload() }
    }

    var isRemote: Bool { url.isRemote }

    var title: String {
        if url.isRemote {
            return url.remotePath == "/" ? Remotes.shared.name(for: url.connectionID) : url.lastPathComponent
        }
        return url.path == "/" ? FileManager.default.displayName(atPath: "/") : url.lastPathComponent
    }

    /// The whole place in words, for tooltips: a path, or "Server: /path".
    var location: String {
        url.isRemote ? "\(Remotes.shared.name(for: url.connectionID)): \(url.remotePath)" : url.path
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var canGoUp: Bool { url.isRemote ? url.remotePath != "/" : url.path != "/" }

    // MARK: Navigation

    func navigate(to newURL: URL, selecting: URL? = nil) {
        let target = newURL.asLocation
        guard target.locationKey != url.locationKey else {
            reload(selecting: selecting)
            return
        }
        backStack.append(url)
        forwardStack.removeAll()
        show(target, selecting: selecting)
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        let current = url
        forwardStack.append(current)
        let cameFromChild = current.parentLocation.locationKey == previous.locationKey
        show(previous, selecting: cameFromChild ? current : nil)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(url)
        show(next)
    }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: url.parentLocation, selecting: url)
    }

    private func show(_ target: URL, selecting: URL? = nil) {
        url = target
        selection = []
        filterText = ""
        isFilterShown = false
        allItems = []
        items = []
        errorMessage = nil
        version += 1
        startWatching()
        reload(selecting: selecting)
    }

    // MARK: Listing

    func setSort(_ key: SortKey, ascending: Bool) {
        guard key != sortKey || ascending != self.ascending else { return }
        sortKey = key
        self.ascending = ascending
        rebuild()
    }

    func setShowHidden(_ value: Bool) {
        guard value != showHidden else { return }
        showHidden = value
        rebuild()
    }

    func setFilter(_ text: String) {
        guard text != filterText else { return }
        filterText = text
        rebuild()
    }

    /// Hides the filter field and shows the whole folder again.
    func clearFilter() {
        isFilterShown = false
        setFilter("")
    }

    /// Whether a name passes the filter: every word typed must occur in it, ignoring case and accents.
    nonisolated static func matches(_ name: String, filter: String) -> Bool {
        filter.split(separator: " ").allSatisfy {
            name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    func reload(selecting: URL? = nil) {
        isAsleep = false
        loadToken += 1
        let token = loadToken
        let target = url
        isLoading = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { Self.list(target) }.value
            guard token == loadToken else { return }
            isLoading = false
            switch result {
            case .success(let list):
                allItems = list
                errorMessage = nil
            case .failure(let error):
                allItems = []
                errorMessage = Self.describe(error)
            }
            if target.isRemote {
                freeSpace = nil
            } else {
                let capacity = try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                freeSpace = capacity?.volumeAvailableCapacityForImportantUsage
            }
            rebuild(selecting: selecting)
        }
    }

    nonisolated private static func list(_ url: URL) -> Result<[FileItem], Error> {
        Result(catching: {
            if url.isRemote { return try Remotes.shared.items(in: url) }
            return try FileManager.default
                .contentsOfDirectory(at: url, includingPropertiesForKeys: FileItem.resourceKeys, options: [])
                .map { FileItem(url: $0) }
        })
    }

    private static func describe(_ error: Error) -> String {
        if let remote = error as? RemoteError { return remote.message }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoPermissionError {
            return "Twofold is not allowed to read this folder. Allow it in System Settings › Privacy & Security › Files and Folders, or grant Full Disk Access."
        }
        return error.localizedDescription
    }

    private func rebuild(selecting: URL? = nil) {
        var visible = showHidden ? allItems : allItems.filter { !$0.isHidden }
        unfilteredCount = visible.count
        if !filterText.isEmpty {
            visible = visible.filter { Self.matches($0.name, filter: filterText) }
        }
        items = FileItem.sorted(visible, by: sortKey, ascending: ascending)
        // Match by name: listed URLs can spell the folder differently (/var vs /private/var).
        if let selecting, let match = items.first(where: { $0.name == selecting.lastPathComponent }) {
            selection = [match.url]
        } else {
            selection = selection.intersection(Set(items.map(\.url)))
        }
        version += 1
    }

    // MARK: Watching for changes on disk

    private func startWatching() {
        // Folders on a server cannot be watched; they reload after each action instead.
        guard !url.isRemote else {
            watcher = nil
            return
        }
        watcher = DirectoryWatcher(url: url) { [weak self] in
            Task { @MainActor in self?.scheduleReload() }
        }
    }

    private func scheduleReload() {
        pendingReload?.cancel()
        pendingReload = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }
}
