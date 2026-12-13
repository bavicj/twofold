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
        // Tabs on servers wait until they are looked at before they log in.
        tabs = urls.map { TabState(url: $0, showHidden: showHidden, lazy: $0.isRemote) }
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

    /// Shows the tab at a position, counted from zero. Returns false when there is no such tab.
    @discardableResult
    func selectTab(at index: Int) -> Bool {
        guard tabs.indices.contains(index) else { return false }
        activeIndex = index
        return true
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
    /// Bumped to ask the active pane's filter field to take the keyboard.
    private(set) var filterFocusRequest = 0
    private(set) var favorites: [URL]
    private(set) var volumes: [Volume] = []
    private(set) var showHidden: Bool
    private(set) var operations: [FileOperation] = []
    private(set) var connections: [Connection]
    /// The connection being added or changed in the sheet, if any.
    var editingConnection: Connection?
    /// Whether Twofold looks for a newer version by itself, once a day at launch.
    var checksForUpdates = Updater.checksAutomatically {
        didSet { Updater.checksAutomatically = checksForUpdates }
    }
    /// The folder comparison on screen, if any.
    var comparison: FolderComparison?
    /// The items being renamed together in the sheet, if any.
    var renaming: BatchRenameRequest?
    /// The items whose details are on screen in the Info sheet, if any.
    var info: InfoRequest?
    /// What ⌘Z can take back, the latest action last.
    private(set) var undoStack: [UndoRecord] = []
    /// Bumped to ask the active pane's list to let the selected name be edited in place.
    private(set) var renameRequest = 0
    /// The connection that is logging in right now, if any.
    private(set) var connectingID: UUID?
    /// True while ⌘ is held by itself: the tabs of the active pane then show their numbers.
    private(set) var showsTabNumbers = false
    @ObservationIgnored private var commandHold: Task<Void, Never>?
    #if DEBUG
    /// Keeps the numbers up for a picture, whatever the keyboard does meanwhile.
    @ObservationIgnored private var pinsTabNumbers = false
    #endif
    /// The terminal "Open in Terminal" uses.
    var terminal: ExternalApps.Terminal {
        didSet { UserDefaults.standard.set(terminal.rawValue, forKey: Keys.terminal) }
    }
    /// The app F4 opens files in; nil leaves each file to its usual app.
    var editor: URL? {
        didSet { UserDefaults.standard.set(editor?.path, forKey: Keys.editor) }
    }
    @ObservationIgnored private var edits: RemoteEdits!

    private enum Keys {
        static let connections = "connections"
        static let favorites = "favorites"
        static let showHidden = "showHidden"
        static let activeSide = "activeSide"
        static let terminal = "terminalApp"
        static let editor = "editorApp"
        static func tabs(_ side: Side) -> String { "\(side.rawValue).tabs" }
        static func activeTab(_ side: Side) -> String { "\(side.rawValue).activeTab" }
    }

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    private init() {
        let defaults = UserDefaults.standard
        let home = Self.home
        let hidden = defaults.bool(forKey: Keys.showHidden)
        showHidden = hidden
        // A terminal or editor that has been removed since falls back to the default.
        let savedTerminal = defaults.string(forKey: Keys.terminal).flatMap(ExternalApps.Terminal.init(rawValue:))
        terminal = savedTerminal.flatMap { $0.url == nil ? nil : $0 } ?? .terminal
        editor = defaults.string(forKey: Keys.editor)
            .flatMap { FileManager.default.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }

        var savedConnections: [Connection] = []
        if let data = defaults.data(forKey: Keys.connections),
           let saved = try? JSONDecoder().decode([Connection].self, from: data) {
            savedConnections = saved
        }
        connections = savedConnections
        // Before the tabs are made: a tab on a server needs its connection to be known.
        Remotes.shared.setConnections(savedConnections)
        let known = Set(savedConnections.map(\.id))

        if let saved = defaults.stringArray(forKey: Keys.favorites) {
            favorites = saved.compactMap { Self.place(from: $0, connections: known) }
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
            urls: Self.savedTabs(.left, connections: known),
            activeIndex: defaults.integer(forKey: Keys.activeTab(.left)),
            showHidden: hidden
        )
        right = PaneState(
            urls: Self.savedTabs(.right, connections: known),
            activeIndex: defaults.integer(forKey: Keys.activeTab(.right)),
            showHidden: hidden
        )
        if let side = defaults.string(forKey: Keys.activeSide).flatMap(Side.init(rawValue:)) {
            activeSide = side
        }
        edits = RemoteEdits(
            upload: { [unowned self] local, remote in await self.saveToServer(local, remote) },
            failed: { local, remote, message in
                Dialogs.error(
                    "Could not save “\(remote.lastPathComponent)” to “\(Remotes.shared.name(for: remote.connectionID))”",
                    "\(message)\n\nYour changes are still in the copy on this Mac. Save again to retry, or keep the copy from:\n\(local.path)"
                )
            }
        )

        // Holding ⌘ shows the tab numbers that ⌘1 to ⌘9 jump to.
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let held = event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
            MainActor.assumeIsolated { self?.commandKeyChanged(heldAlone: held) }
            return event
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.commandKeyChanged(heldAlone: false) }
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
        let files = selected.filter { !$0.isBrowsable }
        if activePane.tab.isRemote {
            openFromServer(files, in: nil)
        } else {
            for item in files { NSWorkspace.shared.open(item.url) }
        }
    }

    /// F4: opens the selected files in the editor chosen in Settings. Folders are left alone.
    func editSelection() {
        let files = selectedItems().filter { !$0.isDirectory }
        guard !files.isEmpty else {
            NSSound.beep()
            return
        }
        if let editor, !FileManager.default.fileExists(atPath: editor.path) {
            Dialogs.error(
                "“\(ExternalApps.name(of: editor))” is no longer there",
                "Choose another editor in Twofold › Settings."
            )
            return
        }
        if activePane.tab.isRemote {
            openFromServer(files, in: editor)
        } else {
            open(files.map(\.url), in: editor)
        }
    }

    /// Opens files on this Mac in one app, or each in its usual app when none is given.
    private func open(_ files: [URL], in application: URL?) {
        guard let application else {
            for file in files { NSWorkspace.shared.open(file) }
            return
        }
        NSWorkspace.shared.open(files, withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            Task { @MainActor in
                Dialogs.error("Could not open in “\(ExternalApps.name(of: application))”", error.localizedDescription)
            }
        }
    }

    /// Fetches files from a server into a temporary folder and opens the copies, in `application`
    /// or in their usual app. Each copy is watched from then on: saving it sends it back to the server.
    private func openFromServer(_ items: [FileItem], in application: URL?) {
        guard !items.isEmpty else { return }
        let operation = FileOperation(verb: "Opening", symbol: "arrow.down.circle.fill", total: items.count)
        operation.bytesTotal = items.allSatisfy { $0.size != nil } ? items.compactMap(\.size).reduce(0, +) : nil
        operations.append(operation)
        let token = operation.token
        let meter = operation.meter
        let sampling = follow(operation)
        Task {
            for item in items {
                if operation.isCancelled { break }
                operation.currentName = item.name
                let result = await Task.detached { () -> Result<URL, Error> in
                    Result {
                        defer { meter.finishPart() }
                        // Every file gets a folder of its own, so two files with one name cannot collide.
                        let folder = Remotes.openedFilesFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        let local = folder.appendingPathComponent(item.name)
                        try Transfers.download(
                            item.url, to: local, client: try Remotes.shared.client(for: item.url), token: token, meter: meter
                        )
                        return local
                    }
                }.value
                switch result {
                case .success(let local):
                    edits.track(remote: item.url, local: local)
                    open([local], in: application)
                case .failure(let error):
                    operation.note(error, for: item.name)
                }
                operation.completed += 1
            }
            sampling.cancel()
            finish(operation, outcome: "opened")
        }
    }

    /// Sends a saved copy of a server file back to where it came from.
    private func saveToServer(_ local: URL, _ remote: URL) async -> String? {
        let operation = FileOperation(verb: "Saving", symbol: "arrow.up.circle.fill", total: 1)
        operation.currentName = "\(remote.lastPathComponent)” to “\(Remotes.shared.name(for: remote.connectionID))"
        operations.append(operation)
        let token = operation.token
        let meter = operation.meter
        let sampling = follow(operation)
        let message = await Task.detached { () -> String? in
            do {
                try Remotes.shared.client(for: remote).upload(local, to: remote.remotePath, token: token, meter: meter)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
        sampling.cancel()
        operations.removeAll { $0.id == operation.id }
        reloadTabs(touching: [remote.parentLocation])
        return message
    }

    /// Sends back copies that were saved in the last moments before quitting. Blocks until done.
    /// A copy that cannot be sent is kept on this Mac, and the user is told where.
    func sendUnsavedEditsBeforeQuitting() {
        var kept: [String] = []
        for (local, remote) in edits.unsent() {
            do {
                try Remotes.shared.client(for: remote).upload(local, to: remote.remotePath, token: nil, meter: nil)
            } catch {
                let rescue = Self.unsentFolder
                try? FileManager.default.createDirectory(at: rescue, withIntermediateDirectories: true)
                let target = FileOps.freeURL(for: rescue.appendingPathComponent(local.lastPathComponent))
                if (try? FileManager.default.moveItem(at: local, to: target)) != nil {
                    kept.append("\(target.lastPathComponent) (for \(Remotes.shared.name(for: remote.connectionID)): \(remote.remotePath))")
                }
            }
        }
        if !kept.isEmpty {
            Dialogs.error(
                "Some changes could not be saved to their server",
                "Your edited copies were kept in:\n\(Self.unsentFolder.path)\n\n" + kept.joined(separator: "\n")
            )
        }
    }

    /// Where edited copies go when their server cannot be reached at quitting time.
    private static var unsentFolder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Twofold/Unsent changes", isDirectory: true)
    }

    /// Keeps an operation's byte count and speed up to date while it runs. Cancel the task when done.
    private func follow(_ operation: FileOperation) -> Task<Void, Never> {
        Task { [weak operation] in
            var gauge = SpeedGauge()
            while !Task.isCancelled, let operation {
                let bytes = operation.meter.bytes
                gauge.update(bytes: bytes)
                operation.bytesDone = bytes
                operation.bytesPerSecond = gauge.bytesPerSecond
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    /// Shows work that is not a file action (installing an update) in the progress card.
    func beginOperation(verb: String, symbol: String, name: String, total: Int) -> FileOperation {
        let operation = FileOperation(verb: verb, symbol: symbol, total: total)
        operation.currentName = name
        operations.append(operation)
        return operation
    }

    func endOperation(_ operation: FileOperation) {
        operations.removeAll { $0.id == operation.id }
    }

    /// Takes a finished operation off the screen and reports what went wrong, if anything.
    private func finish(_ operation: FileOperation, outcome: String) {
        operations.removeAll { $0.id == operation.id }
        guard !operation.errors.isEmpty else { return }
        Dialogs.error(
            "\(operation.errors.count) of \(operation.total) items could not be \(outcome)",
            operation.errors.prefix(8).joined(separator: "\n")
        )
    }

    func goHome() { open(Self.home) }

    func goToFolder() {
        let tab = activePane.tab
        if let id = tab.url.connectionID {
            guard let input = Dialogs.prompt(
                title: "Go to Folder",
                message: "Type a path on “\(Remotes.shared.name(for: id))”, for example /var/www.",
                initial: tab.url.remotePath,
                confirm: "Go"
            ) else { return }
            let path = input.hasPrefix("/") ? input : RemoteURL.join(tab.url.remotePath, input)
            open(RemoteURL.make(id, path: path, isDirectory: true))
            return
        }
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

    /// Shows the active pane's tab number `number`, counted from 1 as on the keyboard.
    func showTab(_ number: Int) {
        if activePane.selectTab(at: number - 1) {
            focus(activeSide)
        } else {
            NSSound.beep()
        }
    }

    /// The numbers appear after a short hold, so a quick ⌘C or ⌘T does not make them flash.
    private func commandKeyChanged(heldAlone: Bool) {
        #if DEBUG
        if pinsTabNumbers { return }
        #endif
        commandHold?.cancel()
        commandHold = nil
        guard heldAlone else {
            showsTabNumbers = false
            return
        }
        guard !showsTabNumbers else { return }
        commandHold = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.showsTabNumbers = true
        }
    }

    func showNeighbourTab(_ offset: Int) {
        activePane.selectTab(offset: offset)
        focus(activeSide)
    }

    /// Opens the filter field of the active pane and puts the cursor in it.
    func showFilter() {
        activePane.tab.isFilterShown = true
        filterFocusRequest += 1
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
        if tab.isRemote {
            let target = tab.url.child(name, isDirectory: true)
            runOnServer(failure: "Could not create the folder", in: tab, selecting: target) {
                try Remotes.shared.client(for: target).makeDirectory(target.remotePath)
            }
            return
        }
        let url = tab.url.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            tab.reload(selecting: url)
        } catch {
            Dialogs.error("Could not create the folder", error.localizedDescription)
        }
    }

    /// One item selected: its name becomes editable in the list. Several: the rename sheet opens.
    func renameSelection() {
        let selected = selectedItems()
        if selected.count == 1 {
            renameRequest += 1
        } else if selected.count > 1 {
            let tab = activePane.tab
            let chosen = Set(selected.map(\.name))
            renaming = BatchRenameRequest(
                folder: tab.url,
                items: selected,
                others: Set(tab.allListedItems.map(\.name)).subtracting(chosen)
            )
        }
    }

    /// Gives one item a new name, as typed into the list.
    func rename(_ item: FileItem, to name: String) {
        guard name != item.name, !name.isEmpty else { return }
        guard isValidName(name) else { return }
        if activePane.tab.isRemote {
            let tab = activePane.tab
            let source = item.url
            let folder = tab.url
            let target = folder.child(name, isDirectory: source.hasDirectoryPath)
            runOnServer(
                failure: "Could not rename “\(item.name)”", in: tab, selecting: target,
                onSuccess: { [weak self] in self?.remember(.rename, [(now: target, was: source)]) }
            ) {
                // Servers replace an existing item without asking, so look first.
                if try Transfers.remoteNames(in: folder)[name] != nil {
                    throw OperationError(message: "“\(name)” already exists in this folder.")
                }
                try Remotes.shared.client(for: source).rename(source.remotePath, to: target.remotePath)
            }
            return
        }
        let target = item.url.deletingLastPathComponent().appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: item.url, to: target)
            remember(.rename, [(now: target, was: item.url)])
            activePane.tab.reload(selecting: target)
        } catch {
            Dialogs.error("Could not rename “\(item.name)”", error.localizedDescription)
        }
    }

    /// Gives several items in one folder their new names, as worked out in the rename sheet.
    func rename(_ items: [FileItem], to names: [String], in folder: URL) {
        let steps = BatchRename.steps(old: items.map(\.name), new: names, caseSensitive: folder.isRemote)
        guard !steps.isEmpty else { return }
        let operation = FileOperation(verb: "Renaming", symbol: "pencil.circle.fill", total: steps.count)
        operations.append(operation)
        Task {
            var done: [(now: URL, was: URL)] = []
            for step in steps {
                if operation.isCancelled { break }
                operation.currentName = step.from
                let result = await Task.detached {
                    Result {
                        if folder.isRemote {
                            try Remotes.shared.client(for: folder).rename(
                                RemoteURL.join(folder.remotePath, step.from), to: RemoteURL.join(folder.remotePath, step.to)
                            )
                        } else {
                            try FileManager.default.moveItem(
                                at: folder.appendingPathComponent(step.from), to: folder.appendingPathComponent(step.to)
                            )
                        }
                    }
                }.value
                switch result {
                case .success:
                    done.append((now: folder.child(step.to, isDirectory: false), was: folder.child(step.from, isDirectory: false)))
                case .failure(let error):
                    operation.note(error, for: step.from)
                }
                operation.completed += 1
            }
            remember(.rename, done)
            reloadTabs(touching: [folder])
            finish(operation, outcome: "renamed")
        }
    }

    /// Runs one quick change on a server in the background, then shows the folder again.
    private func runOnServer(
        failure: String,
        in tab: TabState,
        selecting: URL?,
        onSuccess: (@MainActor () -> Void)? = nil,
        _ work: @escaping @Sendable () throws -> Void
    ) {
        Task {
            let message = await Task.detached { () -> String? in
                do {
                    try work()
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let message { Dialogs.error(failure, message) } else { onSuccess?() }
            tab.reload(selecting: selecting)
        }
    }

    /// ⌘I: shows the details and permissions of the selected items.
    func showInfo() {
        let selected = selectedItems()
        guard !selected.isEmpty else {
            NSSound.beep()
            return
        }
        info = InfoRequest(items: selected)
    }

    /// Gives items new permissions, as chosen in the Info sheet.
    func setPermissions(_ mode: Int, of items: [FileItem], recursive: Bool) {
        guard !items.isEmpty else { return }
        let operation = FileOperation(verb: "Changing permissions of", symbol: "lock.fill", total: items.count)
        operations.append(operation)
        let token = operation.token
        Task {
            for item in items {
                if operation.isCancelled { break }
                operation.currentName = item.name
                let result = await Task.detached {
                    Result { try Permissions.apply(mode, to: item.url, recursive: recursive && item.isDirectory, token: token) }
                }.value
                if case .failure(let error) = result { operation.note(error, for: item.name) }
                operation.completed += 1
            }
            reloadTabs(touching: items.map(\.url.parentLocation))
            finish(operation, outcome: "changed")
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
        // ⌘⌫ while typing in a field (the filter, a name being edited) belongs to the text, not to the files.
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
            editor.deleteToBeginningOfLine(nil)
            return
        }
        let urls = selectedItems().map(\.url)
        guard !urls.isEmpty else { return }
        if activePane.tab.isRemote {
            deleteOnServer(urls, in: activePane.tab)
            return
        }
        NSWorkspace.shared.recycle(urls) { trashed, error in
            // Where each item went in the Trash, so that ⌘Z can bring it back.
            let steps = urls.compactMap { url in trashed[url].map { (now: $0, was: url) } }
            Task { @MainActor in
                if let error {
                    Dialogs.error("Could not move to the Trash", error.localizedDescription)
                }
                self.remember(.trash, steps)
                self.reloadAll()
            }
        }
    }

    /// Servers have no Trash, so this asks first and then deletes for good.
    private func deleteOnServer(_ urls: [URL], in tab: TabState) {
        let server = Remotes.shared.name(for: tab.url.connectionID)
        let title = urls.count == 1
            ? "Delete “\(urls[0].lastPathComponent)” from “\(server)”?"
            : "Delete \(urls.count) items from “\(server)”?"
        guard Dialogs.confirm(
            title: title,
            detail: "Servers have no Trash. This cannot be undone.",
            confirm: "Delete"
        ) else { return }

        let operation = FileOperation(verb: "Deleting", symbol: "trash.fill", total: urls.count)
        operations.append(operation)
        let token = operation.token
        Task {
            for url in urls {
                if operation.isCancelled { break }
                operation.currentName = url.lastPathComponent
                let result = await Task.detached {
                    Result { try Transfers.delete(url, token: token) }
                }.value
                if case .failure(let error) = result { operation.note(error, for: url.lastPathComponent) }
                operation.completed += 1
            }
            reloadTabs(touching: [tab.url])
            finish(operation, outcome: "deleted")
        }
    }

    func copyToPasteboard() {
        let urls = selectedItems().map(\.url)
        guard !urls.isEmpty else { return }
        guard !activePane.tab.isRemote else {
            // The clipboard can only carry files that exist on this Mac.
            NSSound.beep()
            return
        }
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
        let tab = activePane.tab
        let paths = selected.isEmpty
            ? [tab.isRemote ? tab.url.remotePath : tab.url.path]
            : selected.map { $0.url.isRemote ? $0.url.remotePath : $0.url.path }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(paths.joined(separator: "\n"), forType: .string)
    }

    /// Copies or moves items into a folder, one item at a time, with progress.
    /// Sources and destination can each be on this Mac or on a server.
    func start(_ kind: OperationKind, _ urls: [URL], to directory: URL) {
        var sources = urls
        if kind == .move {
            sources.removeAll { FileOps.sameFolder($0.parentLocation, directory) }
        }
        guard !sources.isEmpty else { return }

        Task {
            // What a server folder already holds has to be fetched before conflicts can be spotted.
            var taken: [String: Bool] = [:]
            if directory.isRemote {
                let listing = await Task.detached {
                    Result { try Transfers.remoteNames(in: directory) }
                }.value
                switch listing {
                case .success(let names):
                    taken = names
                case .failure(let error):
                    Dialogs.error("Could not read the destination folder", error.localizedDescription)
                    return
                }
            }

            let conflicts = sources.filter { Transfers.hasConflict($0, in: directory, taken: taken) }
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
            let token = operation.token
            let meter = operation.meter
            let knownSizes = sizesOfListedItems()
            let allSources = sources
            operation.bytesTotal = await Task.detached {
                Transfers.totalBytes(allSources, into: directory, knownSizes: knownSizes)
            }.value
            let sampling = follow(operation)
            defer { sampling.cancel() }
            var done: [(now: URL, was: URL)] = []
            for source in sources {
                if operation.isCancelled { break }
                operation.currentName = source.lastPathComponent
                let names = taken
                let result = await Task.detached {
                    Result {
                        try Transfers.perform(
                            kind, source: source, into: directory, policy: policy, taken: names, token: token, meter: meter
                        )
                    }
                }.value
                switch result {
                case .success(let name):
                    if let name {
                        taken[name] = source.hasDirectoryPath
                        done.append((now: directory.child(name, isDirectory: source.hasDirectoryPath), was: source))
                    }
                case .failure(let error):
                    operation.note(error, for: source.lastPathComponent)
                }
                operation.completed += 1
            }
            remember(kind == .copy ? .copy : .move, done)
            reloadTabs(touching: [directory] + sources.map(\.parentLocation))
            finish(operation, outcome: kind == .copy ? "copied" : "moved")
        }
    }

    // MARK: Undo

    /// "Undo Move of 3 Items", or plain "Undo" when there is nothing to take back.
    var undoTitle: String { undoStack.last.map { "Undo \($0.title)" } ?? "Undo" }

    private func remember(_ kind: UndoRecord.Kind, _ steps: [(now: URL, was: URL)]) {
        guard !steps.isEmpty else { return }
        undoStack.append(UndoRecord(kind: kind, steps: steps))
        if undoStack.count > 30 { undoStack.removeFirst(undoStack.count - 30) }
    }

    /// ⌘Z: takes back the latest rename, move, copy or move to the Trash.
    /// While text is being typed (a name, the filter), it undoes the typing instead.
    func undo() {
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
            editor.undoManager?.undo()
            return
        }
        guard let record = undoStack.popLast() else {
            NSSound.beep()
            return
        }
        if record.kind == .copy {
            removeCopies(record)
        } else {
            putBack(record)
        }
    }

    /// ⇧⌘Z only ever applies to text: file actions are not redone.
    func redo() {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else {
            NSSound.beep()
            return
        }
        editor.undoManager?.redo()
    }

    /// Moves or renames the items of a record back, latest step first.
    private func putBack(_ record: UndoRecord) {
        let steps = Array(record.steps.reversed())
        let operation = FileOperation(verb: "Putting back", symbol: "arrow.uturn.backward.circle.fill", total: steps.count)
        operations.append(operation)
        let token = operation.token
        Task {
            for step in steps {
                if operation.isCancelled { break }
                operation.currentName = step.was.lastPathComponent
                let result = await Task.detached {
                    Result { try Undoing.putBack(step.now, to: step.was, token: token) }
                }.value
                if case .failure(let error) = result { operation.note(error, for: step.was.lastPathComponent) }
                operation.completed += 1
            }
            reloadTabs(touching: steps.flatMap { [$0.now.parentLocation, $0.was.parentLocation] })
            if let last = steps.last?.was {
                for tab in allTabs where FileOps.sameFolder(tab.url, last.parentLocation) {
                    tab.selection = Set(steps.map(\.was))
                }
            }
            operations.removeAll { $0.id == operation.id }
            guard !operation.errors.isEmpty else { return }
            var detail = operation.errors.prefix(8).joined(separator: "\n")
            if record.kind == .trash {
                detail += "\n\nYou can also open the Trash in Finder, select the items and choose File › Put Back."
            }
            Dialogs.error("\(operation.errors.count) of \(operation.total) items could not be put back", detail)
        }
    }

    /// Undoing a copy removes the copies: into the Trash on this Mac, for good on a server (after asking).
    private func removeCopies(_ record: UndoRecord) {
        let copies = record.steps.map(\.now)
        guard let first = copies.first else { return }
        if !first.isRemote {
            NSWorkspace.shared.recycle(copies) { _, error in
                Task { @MainActor in
                    if let error { Dialogs.error("Could not move the copies to the Trash", error.localizedDescription) }
                    self.reloadAll()
                }
            }
            return
        }
        let server = Remotes.shared.name(for: first.connectionID)
        guard Dialogs.confirm(
            title: copies.count == 1
                ? "Delete the copy “\(first.lastPathComponent)” from “\(server)”?"
                : "Delete the \(copies.count) copies from “\(server)”?",
            detail: "Undoing a copy removes what was copied. Servers have no Trash, so this cannot be undone.",
            confirm: "Delete"
        ) else {
            undoStack.append(record)
            return
        }
        let operation = FileOperation(verb: "Deleting", symbol: "trash.fill", total: copies.count)
        operations.append(operation)
        let token = operation.token
        Task {
            for url in copies {
                if operation.isCancelled { break }
                operation.currentName = url.lastPathComponent
                let result = await Task.detached {
                    Result { try Transfers.delete(url, token: token) }
                }.value
                if case .failure(let error) = result { operation.note(error, for: url.lastPathComponent) }
                operation.completed += 1
            }
            reloadTabs(touching: [first.parentLocation])
            finish(operation, outcome: "deleted")
        }
    }

    // MARK: Archives

    private static let localOnly = "Archives are made and unpacked on this Mac. Copy the items to a folder on this Mac first."

    /// Zips the selected items into one archive next to them.
    func compressSelection() {
        let tab = activePane.tab
        let urls = selectedItems().map(\.url)
        guard !urls.isEmpty else { return }
        guard !tab.isRemote else {
            Dialogs.error("This folder is on a server", Self.localOnly)
            return
        }
        let folder = tab.url
        let operation = FileOperation(verb: "Compressing", symbol: "archivebox.fill", total: 1)
        operation.currentName = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items"
        operations.append(operation)
        let token = operation.token
        let meter = operation.meter
        let sampling = follow(operation)
        Task {
            operation.bytesTotal = await Task.detached { urls.map(SizeProbe.size(of:)).reduce(0, +) }.value
            let result = await Task.detached {
                Result { try Archives.compress(urls, into: folder, token: token, meter: meter) }
            }.value
            sampling.cancel()
            operation.completed = 1
            switch result {
            case .success(let archive): tab.reload(selecting: archive)
            case .failure(let error): operation.note(error, for: operation.currentName)
            }
            finish(operation, outcome: "compressed")
        }
    }

    /// Unpacks the selected archives, next to themselves or into the other pane's folder.
    func extractSelection(toOtherPane: Bool) {
        let tab = activePane.tab
        let destinationTab = toOtherPane ? otherPane.tab : tab
        let archives = selectedItems().filter { !$0.isDirectory && Archives.isArchive($0.name) }.map(\.url)
        guard !archives.isEmpty else {
            NSSound.beep()
            return
        }
        guard !tab.isRemote, !destinationTab.isRemote else {
            Dialogs.error("One of the folders is on a server", Self.localOnly)
            return
        }
        let folder = destinationTab.url
        let operation = FileOperation(verb: "Unpacking", symbol: "shippingbox.fill", total: archives.count)
        operations.append(operation)
        let token = operation.token
        let meter = operation.meter
        let sampling = follow(operation)
        Task {
            var last: URL?
            for archive in archives {
                if operation.isCancelled { break }
                operation.currentName = archive.lastPathComponent
                let result = await Task.detached {
                    Result { () -> URL in
                        defer { meter.finishPart() }
                        return try Archives.extract(archive, into: folder, token: token, meter: meter)
                    }
                }.value
                switch result {
                case .success(let made): last = made
                case .failure(let error): operation.note(error, for: archive.lastPathComponent)
                }
                operation.completed += 1
            }
            sampling.cancel()
            destinationTab.reload(selecting: last)
            finish(operation, outcome: "unpacked")
        }
    }

    /// Whether the selection holds an archive that can be unpacked.
    var selectionHasArchive: Bool {
        selectedItems().contains { !$0.isDirectory && Archives.isArchive($0.name) }
    }

    // MARK: Terminal

    /// Opens Terminal in a folder: on this Mac directly, on an SFTP server through ssh.
    /// `folder` nil opens the server where it starts.
    func openTerminal(at place: URL) {
        guard let id = place.connectionID else {
            // Both Terminal and iTerm open a folder handed to them in a new window.
            guard let application = terminalApplication() else { return }
            NSWorkspace.shared.open([place], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        guard let connection = Remotes.shared.connection(id) else { return }
        openTerminal(on: connection, folder: place.remotePath)
    }

    func openTerminal(on connection: Connection, folder: String?) {
        guard connection.kind == .sftp else {
            Dialogs.error(
                "“\(connection.displayName)” has no terminal",
                "A terminal needs an SFTP connection. FTP servers only move files."
            )
            return
        }
        // Terminal runs a small script; it holds the ssh command only, never a password.
        let script = TerminalScript.ssh(to: connection, folder: folder)
        let directory = Remotes.openedFilesFolder
        let file = directory.appendingPathComponent("ssh-\(UUID().uuidString.prefix(8)).command")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(script.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch {
            Dialogs.error("Could not open a terminal", error.localizedDescription)
            return
        }
        guard let application = terminalApplication() else { return }
        if terminal == .iterm {
            if let problem = ExternalApps.runInITerm(file.path) {
                Dialogs.error("Could not open iTerm", problem)
            }
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
    }

    /// The chosen terminal app; says so when it has been removed.
    private func terminalApplication() -> URL? {
        if let url = terminal.url { return url }
        Dialogs.error("\(terminal.name) is not installed", "Choose another terminal in Twofold › Settings.")
        return nil
    }

    // MARK: Comparing the two panes

    /// Compares the folders of the two panes, through their subfolders, and shows what differs.
    func compareFolders() {
        let left = self.left.tab.url, right = self.right.tab.url
        guard !FileOps.sameFolder(left, right) else {
            Dialogs.error("Both panes show the same folder", "Open the folder to compare with in the other pane first.")
            return
        }
        let comparison = FolderComparison(left: left, right: right)
        self.comparison = comparison
        let token = comparison.token
        let includeHidden = showHidden
        Task {
            let result = await Task.detached {
                Result {
                    try FolderCompare.compare(left: left, right: right, includeHidden: includeHidden, token: token) { folder in
                        Task { @MainActor in
                            if case .reading = comparison.phase { comparison.phase = .reading(folder) }
                        }
                    }
                }
            }.value
            switch result {
            case .success(let items):
                comparison.items = items
                comparison.phase = .ready
            case .failure(let error):
                comparison.phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Copies the chosen differences across, each to the same place below the other folder.
    func copyDifferences(_ steps: [(item: ComparedItem, toRight: Bool)], left: URL, right: URL) {
        guard !steps.isEmpty else { return }
        let operation = FileOperation(kind: .copy, total: steps.count)
        // Known when every step is a file; a whole folder would have to be measured first.
        let sizes = steps.map { $0.item.isDirectory ? nil : ($0.toRight ? $0.item.leftSize : $0.item.rightSize) }
        operation.bytesTotal = sizes.allSatisfy { $0 != nil } ? sizes.compactMap { $0 }.reduce(0, +) : nil
        operations.append(operation)
        let token = operation.token
        let meter = operation.meter
        let sampling = follow(operation)
        Task {
            for step in steps {
                if operation.isCancelled { break }
                operation.currentName = step.item.path
                let result = await Task.detached {
                    Result {
                        try FolderCompare.copy(
                            step.item, toRight: step.toRight, left: left, right: right, token: token, meter: meter
                        )
                    }
                }.value
                if case .failure(let error) = result { operation.note(error, for: step.item.path) }
                operation.completed += 1
            }
            sampling.cancel()
            reloadTabs(touching: [left, right])
            finish(operation, outcome: "copied")
        }
    }

    /// File sizes as the open tabs list them: the only cheap way to know how big a file on a server is.
    private func sizesOfListedItems() -> [URL: Int64] {
        var sizes: [URL: Int64] = [:]
        for tab in allTabs where tab.isRemote {
            for item in tab.allListedItems {
                if let size = item.size { sizes[item.url] = size }
            }
        }
        return sizes
    }

    /// Shows fresh listings after an action. Local folders are cheap to read again;
    /// a folder on a server is only read again when the action touched it.
    private func reloadTabs(touching places: [URL]) {
        let touched = Set(places.filter(\.isRemote).map(\.locationKey))
        for tab in allTabs where !tab.isRemote || touched.contains(tab.url.locationKey) {
            tab.reload()
        }
    }

    // MARK: Favourites

    func isFavorite(_ url: URL) -> Bool {
        favorites.contains { FileOps.sameFolder($0, url) }
    }

    func addFavorites(_ urls: [URL]) {
        for url in urls where !isFavorite(url) {
            if url.isRemote {
                // A folder on a server; the pane only offers folders, so there is nothing to check.
                favorites.append(url.asLocation)
                continue
            }
            var isDirectory: ObjCBool = false
            guard url.isFileURL, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            favorites.append(url)
        }
        saveFavorites()
    }

    /// A folder as it is written into the settings: a path, or the full address of a folder on a server.
    nonisolated static func text(for place: URL) -> String {
        place.isRemote ? place.asLocation.absoluteString : place.path
    }

    /// Reads a folder back from the settings. Folders on servers that are no longer saved are dropped.
    nonisolated static func place(from text: String, connections: Set<UUID>) -> URL? {
        guard text.hasPrefix(RemoteURL.scheme + "://") else {
            return URL(fileURLWithPath: text, isDirectory: true)
        }
        guard let url = URL(string: text), let id = url.connectionID, connections.contains(id) else { return nil }
        return url.asLocation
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
        UserDefaults.standard.set(favorites.map(Self.text(for:)), forKey: Keys.favorites)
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

    // MARK: Connections

    enum OpenTarget {
        case activePane, newTab, otherPane
    }

    func newConnection() {
        editingConnection = Connection()
    }

    /// Adds a connection or updates the one with the same id.
    /// A nil or empty password leaves whatever is saved in the Keychain as it is.
    func saveConnection(_ connection: Connection, password: String?) {
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        persistConnections()
        if let password, !password.isEmpty {
            Remotes.shared.savePassword(password, for: connection.id)
        }
    }

    func deleteConnection(_ connection: Connection) {
        guard Dialogs.confirm(
            title: "Remove the connection “\(connection.displayName)”?",
            detail: "Its saved password is removed too. Nothing on the server changes.",
            confirm: "Remove"
        ) else { return }
        leave(connection.id)
        connections.removeAll { $0.id == connection.id }
        persistConnections()
        favorites.removeAll { $0.connectionID == connection.id }
        saveFavorites()
        Remotes.shared.forgetSecrets(connection.id)
    }

    func disconnect(_ connection: Connection) {
        leave(connection.id)
        Remotes.shared.disconnect(connection.id)
    }

    func isShowing(_ connection: Connection) -> Bool {
        allTabs.contains { $0.url.connectionID == connection.id }
    }

    /// Sends every tab that shows this server back to the home folder.
    private func leave(_ id: UUID) {
        for tab in allTabs where tab.url.connectionID == id {
            tab.navigate(to: Self.home)
        }
    }

    private func persistConnections() {
        if let data = try? JSONEncoder().encode(connections) {
            UserDefaults.standard.set(data, forKey: Keys.connections)
        }
        Remotes.shared.setConnections(connections)
    }

    /// Logs in to a server and shows its start folder.
    func connect(_ connection: Connection, in target: OpenTarget = .activePane) {
        guard connectingID == nil else { return }
        connectingID = connection.id
        let id = connection.id
        let start = connection.startPath.trimmingCharacters(in: .whitespaces)
        Task {
            let result = await Task.detached { () -> Result<String, Error> in
                Result {
                    // Asking for the start folder also logs in, so a wrong password shows up here.
                    let home = try Remotes.shared.client(for: id).homeDirectory()
                    if start.isEmpty || start == "~" { return home }
                    if start.hasPrefix("/") { return start }
                    return RemoteURL.join(home, start.hasPrefix("~/") ? String(start.dropFirst(2)) : start)
                }
            }.value
            connectingID = nil
            switch result {
            case .success(let path):
                let url = RemoteURL.make(id, path: path, isDirectory: true)
                switch target {
                case .activePane: open(url)
                case .newTab: openInNewTab(url)
                case .otherPane: openInOtherPane(url)
                }
            case .failure(let error):
                Dialogs.error("Could not connect to “\(connection.displayName)”", error.localizedDescription)
            }
        }
    }

    // MARK: Session

    private static func savedTabs(_ side: Side, connections: Set<UUID>) -> [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: Keys.tabs(side)) ?? []
        let urls = paths.compactMap { path -> URL? in
            if path.hasPrefix(RemoteURL.scheme + "://") {
                return place(from: path, connections: connections)
            }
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
            // Tabs on servers come back too; each logs in only when it is first looked at.
            let pane = pane(side)
            defaults.set(pane.tabs.map { Self.text(for: $0.url) }, forKey: Keys.tabs(side))
            defaults.set(pane.activeIndex, forKey: Keys.activeTab(side))
        }
        defaults.set(activeSide.rawValue, forKey: Keys.activeSide)
    }
}

#if DEBUG
extension AppState {
    /// Shows a half-finished progress card, for `--snapshot --demo`.
    func debugShowTabNumbers() {
        pinsTabNumbers = true
        showsTabNumbers = true
    }

    func debugShowSampleOperation() {
        let operation = FileOperation(kind: .copy, total: 12)
        operation.completed = 5
        operation.currentName = "Holiday photos 2026"
        operation.bytesDone = 48_600_000
        operation.bytesTotal = 126_000_000
        operation.bytesPerSecond = 2_150_000
        operations.append(operation)
    }

    /// Adds an anonymous FTP server on this Mac for this run only (nothing is saved).
    func debugAddFTPConnection(port: Int) -> Connection {
        var server = Connection()
        server.name = "Local FTP"
        server.kind = .ftp
        server.host = "127.0.0.1"
        server.port = port
        connections.append(server)
        Remotes.shared.setConnections(connections)
        return server
    }

    /// Adds sample servers for this run only (nothing is saved), for `--snapshot --demo-remote`.
    /// The first one really works: it shows this Mac through the system's sftp server program.
    func debugAddSampleConnections() -> Connection {
        var demo = Connection()
        demo.name = "Web server"
        demo.host = "example.com"
        demo.user = "deploy"
        var ftp = Connection()
        ftp.name = "Old FTP archive"
        ftp.kind = .ftp
        ftp.host = "ftp.example.com"
        connections += [demo, ftp]
        Remotes.shared.setConnections(connections)
        Remotes.shared.setClient(SFTPClient(transport: .direct(server: "/usr/libexec/sftp-server")), for: demo.id)
        return demo
    }
}
#endif
