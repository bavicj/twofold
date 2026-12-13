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

    private var backStack: [URL] = []
    private var forwardStack: [URL] = []

    @ObservationIgnored private var allItems: [FileItem] = []
    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var loadToken = 0
    @ObservationIgnored private var pendingReload: Task<Void, Never>?

    init(url: URL, showHidden: Bool) {
        self.url = url.standardizedFileURL
        self.showHidden = showHidden
        startWatching()
        reload()
    }

    var title: String {
        url.path == "/" ? FileManager.default.displayName(atPath: "/") : url.lastPathComponent
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var canGoUp: Bool { url.path != "/" }

    // MARK: Navigation

    func navigate(to newURL: URL, selecting: URL? = nil) {
        let target = newURL.standardizedFileURL
        guard target.path != url.path else {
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
        let cameFromChild = current.deletingLastPathComponent().path == previous.path
        show(previous, selecting: cameFromChild ? current : nil)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(url)
        show(next)
    }

    func goUp() {
        guard canGoUp else { return }
        navigate(to: url.deletingLastPathComponent(), selecting: url)
    }

    private func show(_ target: URL, selecting: URL? = nil) {
        url = target
        selection = []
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

    func reload(selecting: URL? = nil) {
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
            let capacity = try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            freeSpace = capacity?.volumeAvailableCapacityForImportantUsage
            rebuild(selecting: selecting)
        }
    }

    nonisolated private static func list(_ url: URL) -> Result<[FileItem], Error> {
        Result(catching: {
            try FileManager.default
                .contentsOfDirectory(at: url, includingPropertiesForKeys: FileItem.resourceKeys, options: [])
                .map { FileItem(url: $0) }
        })
    }

    private static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadNoPermissionError {
            return "Twofold is not allowed to read this folder. Allow it in System Settings › Privacy & Security › Files and Folders, or grant Full Disk Access."
        }
        return error.localizedDescription
    }

    private func rebuild(selecting: URL? = nil) {
        let visible = showHidden ? allItems : allItems.filter { !$0.isHidden }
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
