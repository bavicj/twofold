import AppKit
import Quartz
import SwiftUI
import UniformTypeIdentifiers

extension NSPasteboard.PasteboardType {
    /// Items on a server being dragged between Twofold's panes. Other apps do not know this type.
    static let twofoldRemoteItem = NSPasteboard.PasteboardType("app.twofold.remote-item")
}

/// The file list of one pane. It wraps NSTableView for keyboard control,
/// type-to-select, drag and drop, and Quick Look.
struct FileTableView: NSViewRepresentable {
    let app: AppState
    let side: Side
    let tab: TabState
    let version: Int
    let selection: Set<URL>
    let sortKey: SortKey
    let ascending: Bool
    let isActive: Bool
    let focusRequest: Int
    let renameRequest: Int

    private static let columns: [(id: String, title: String, width: CGFloat, minWidth: CGFloat)] = [
        ("name", "Name", 260, 140),
        ("size", "Size", 76, 60),
        ("modified", "Date Modified", 128, 90),
        ("kind", "Kind", 120, 60),
    ]

    func makeCoordinator() -> Coordinator {
        Coordinator(app: app, side: side)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let table = PaneTableView()
        table.coordinator = context.coordinator
        context.coordinator.table = table

        table.style = .inset
        table.rowHeight = 26
        table.backgroundColor = .clear
        table.gridStyleMask = []
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle

        for spec in Self.columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(spec.id))
            column.title = spec.title
            column.width = spec.width
            column.minWidth = spec.minWidth
            column.sortDescriptorPrototype = NSSortDescriptor(key: spec.id, ascending: true)
            column.resizingMask = spec.id == "name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            if spec.id == "size" { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }

        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.doubleClicked(_:))
        table.registerForDraggedTypes([.fileURL, .twofoldRemoteItem])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask([.copy, .move, .link, .delete], forLocal: false)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        context.coordinator.observeResize(of: scroll)
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }
}

// MARK: - Coordinator

extension FileTableView {
    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate,
        @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate
    {
        let app: AppState
        let side: Side
        weak var table: PaneTableView?
        private(set) var isActiveSide = false

        private var tab: TabState?
        private var items: [FileItem] = []
        private var shownVersion = -1
        private var lastFocusRequest = -1
        private var lastRenameRequest: Int
        /// The name being edited in place, with the item it belongs to.
        private var editing: (item: FileItem, field: NSTextField)?
        private var editCancelled = false
        /// True while the table is being brought in line with the model, to ignore its callbacks.
        private var syncing = false
        private var fitting = false

        private static let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            formatter.doesRelativeDateFormatting = true
            return formatter
        }()

        init(app: AppState, side: Side) {
            self.app = app
            self.side = side
            lastRenameRequest = app.renameRequest
        }

        func update(_ view: FileTableView) {
            guard let table else { return }
            syncing = true
            defer { syncing = false }

            let tabChanged = tab?.id != view.tab.id
            if tabChanged, editing != nil {
                // Another tab takes over the list: what was being typed is dropped, not applied.
                editCancelled = true
                endRename(commit: false)
            }
            tab = view.tab
            // While a name is being typed the rows stay put; they catch up when the typing ends.
            if tabChanged || (shownVersion != view.version && editing == nil) {
                shownVersion = view.version
                items = view.tab.items
                table.reloadData()
                if tabChanged, !items.isEmpty { table.scrollRowToVisible(0) }
            }

            let current = table.sortDescriptors.first
            if current?.key != view.sortKey.rawValue || current?.ascending != view.ascending {
                table.sortDescriptors = [NSSortDescriptor(key: view.sortKey.rawValue, ascending: view.ascending)]
            }

            var wanted = IndexSet()
            if !view.selection.isEmpty {
                for (index, item) in items.enumerated() where view.selection.contains(item.url) {
                    wanted.insert(index)
                }
            }
            if table.selectedRowIndexes != wanted {
                table.selectRowIndexes(wanted, byExtendingSelection: false)
                if let first = wanted.first { table.scrollRowToVisible(first) }
            }

            isActiveSide = view.isActive
            if view.isActive, lastFocusRequest != view.focusRequest {
                DispatchQueue.main.async { [weak table] in
                    guard let table, table.window?.firstResponder !== table else { return }
                    table.window?.makeFirstResponder(table)
                }
            }
            lastFocusRequest = view.focusRequest

            if lastRenameRequest != view.renameRequest {
                lastRenameRequest = view.renameRequest
                if view.isActive {
                    DispatchQueue.main.async { [weak self] in self?.beginRename() }
                }
            }
        }

        // MARK: Renaming in place

        /// Turns the selected row's name into a text field, with the name selected up to its extension.
        func beginRename() {
            guard editing == nil, let table, table.selectedRowIndexes.count == 1 else { return }
            let row = table.selectedRow
            guard items.indices.contains(row),
                  let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView,
                  let field = cell.textField else { return }
            let item = items[row]
            table.scrollRowToVisible(row)

            field.isEditable = true
            field.delegate = self
            field.drawsBackground = true
            field.backgroundColor = .textBackgroundColor
            field.textColor = .labelColor
            field.lineBreakMode = .byClipping
            field.cell?.isScrollable = true
            editing = (item, field)
            editCancelled = false

            guard table.window?.makeFirstResponder(field) == true else {
                endRename(commit: false)
                return
            }
            let stem = item.isDirectory ? item.name : (item.name as NSString).deletingPathExtension
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
        }

        private func endRename(commit: Bool) {
            guard let (item, field) = editing else { return }
            editing = nil
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            field.isEditable = false
            field.delegate = nil
            field.drawsBackground = false
            field.lineBreakMode = .byTruncatingMiddle
            field.cell?.isScrollable = false
            // Until the folder is listed again the row shows the old name; a failed rename leaves it there.
            field.stringValue = item.name
            if commit, !name.isEmpty, name != item.name {
                activate()
                app.rename(item, to: name)
            }
            // Show what changed in the folder while the name was being typed.
            if let tab, let table, shownVersion != tab.version {
                let wasSyncing = syncing
                syncing = true
                shownVersion = tab.version
                items = tab.items
                table.reloadData()
                var wanted = IndexSet()
                for (index, item) in items.enumerated() where tab.selection.contains(item.url) { wanted.insert(index) }
                table.selectRowIndexes(wanted, byExtendingSelection: false)
                syncing = wasSyncing
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            let movement = notification.userInfo?["NSTextMovement"] as? Int
            endRename(commit: !editCancelled)
            // After Return, Tab or Esc the keyboard goes back to the list.
            if editCancelled || movement == NSTextMovement.return.rawValue || movement == NSTextMovement.tab.rawValue {
                DispatchQueue.main.async { [weak table] in
                    guard let table else { return }
                    table.window?.makeFirstResponder(table)
                }
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard editing != nil, selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            editCancelled = true
            table?.window?.makeFirstResponder(table)
            return true
        }

        // MARK: Column widths

        func observeResize(of scroll: NSScrollView) {
            scroll.contentView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(clipFrameChanged(_:)),
                name: NSView.frameDidChangeNotification,
                object: scroll.contentView
            )
        }

        @objc private func clipFrameChanged(_ notification: Notification) {
            fitColumns()
        }

        /// Keeps the columns inside the pane: the name column takes the spare width,
        /// and the Kind column steps aside when the pane is narrow.
        func fitColumns() {
            guard !fitting, let table, let width = table.enclosingScrollView?.contentSize.width, width > 0 else { return }
            fitting = true
            defer { fitting = false }
            if let kind = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("kind")) {
                let hide = width < 600
                if kind.isHidden != hide { kind.isHidden = hide }
            }
            table.sizeToFit()
        }

        /// Makes this pane the one that menu commands and shortcuts act on.
        func activate() {
            if app.activeSide != side { app.activeSide = side }
        }

        private var selectedItems: [FileItem] {
            guard let table else { return [] }
            return table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0] : nil }
        }

        // MARK: Rows

        func numberOfRows(in tableView: NSTableView) -> Int { items.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let column = tableColumn, items.indices.contains(row) else { return nil }
            let item = items[row]
            let id = column.identifier
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView) ?? Self.makeCell(id)
            switch id.rawValue {
            case "name":
                cell.textField?.stringValue = item.name
                cell.imageView?.image = Self.icon(for: item)
            case "size":
                cell.textField?.stringValue = item.size.map {
                    ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                } ?? "--"
            case "modified":
                cell.textField?.stringValue = item.modified.map(Self.dateFormatter.string(from:)) ?? "--"
            default:
                cell.textField?.stringValue = item.kind
            }
            cell.alphaValue = item.isHidden ? 0.5 : 1
            return cell
        }

        private static func icon(for item: FileItem) -> NSImage {
            guard item.url.isRemote else { return NSWorkspace.shared.icon(forFile: item.url.path) }
            // Nothing on this Mac to ask, so go by the kind of item and its extension.
            return NSWorkspace.shared.icon(for: item.isDirectory ? .folder : FileItem.type(forName: item.name))
        }

        private static func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = id
            let isName = id.rawValue == "name"

            let text = NSTextField(labelWithString: "")
            text.translatesAutoresizingMaskIntoConstraints = false
            text.lineBreakMode = isName ? .byTruncatingMiddle : .byTruncatingTail
            text.font = isName
                ? .systemFont(ofSize: 13)
                : .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            text.textColor = isName ? .labelColor : .secondaryLabelColor
            text.alignment = id.rawValue == "size" ? .right : .left
            cell.addSubview(text)
            cell.textField = text

            var constraints = [
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            ]
            if isName {
                let icon = NSImageView()
                icon.translatesAutoresizingMaskIntoConstraints = false
                icon.imageScaling = .scaleProportionallyUpOrDown
                cell.addSubview(icon)
                cell.imageView = icon
                constraints += [
                    icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    icon.widthAnchor.constraint(equalToConstant: 18),
                    icon.heightAnchor.constraint(equalToConstant: 18),
                    text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
                ]
            } else {
                constraints.append(text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4))
            }
            NSLayoutConstraint.activate(constraints)
            return cell
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            items.indices.contains(row) ? items[row].name : nil
        }

        // MARK: Selection and sorting

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let tab else { return }
            let selected = Set(selectedItems.map(\.url))
            if tab.selection != selected { tab.selection = selected }
            if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
                panel.reloadData()
            }
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !syncing, let tab,
                  let descriptor = tableView.sortDescriptors.first,
                  let key = descriptor.key.flatMap(SortKey.init(rawValue:)) else { return }
            tab.setSort(key, ascending: descriptor.ascending)
        }

        @objc func doubleClicked(_ sender: Any?) {
            guard let table, table.clickedRow >= 0 else { return }
            activate()
            app.openSelection()
        }

        // MARK: Keyboard

        /// Keys the list handles itself. Returns false to let the table do its default.
        func handleKey(_ event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let key = event.keyCode
            activate()

            if key == 48 { // Tab
                if flags.contains(.control) {
                    app.pane(side).selectTab(offset: flags.contains(.shift) ? -1 : 1)
                } else {
                    app.focus(side.other)
                }
                return true
            }
            if flags == .command, key == 51 { // Cmd-Backspace
                app.trashSelection()
                return true
            }
            guard flags.isEmpty else { return false }

            switch key {
            case 36, 76: app.openSelection()      // Return, Enter
            case 49: toggleQuickLook()            // Space
            case 51: tab?.goUp()                  // Backspace
            case 117: app.trashSelection()        // Forward delete
            case 120: app.renameSelection()       // F2
            case 118: app.editSelection()         // F4
            case 96: app.copyToOtherPane()        // F5
            case 97: app.moveToOtherPane()        // F6
            case 98: app.newFolder()              // F7
            case 100: app.trashSelection()        // F8
            case 53:                              // Esc ends filtering
                guard let tab, tab.isFilterShown else { return false }
                tab.clearFilter()
            default: return false
            }
            return true
        }

        func closeActiveTab() -> Bool {
            let pane = app.pane(side)
            return pane.closeTab(at: pane.activeIndex)
        }

        // MARK: Quick Look

        func toggleQuickLook() {
            // Quick Look needs the file on this Mac.
            guard tab?.isRemote != true else {
                NSSound.beep()
                return
            }
            guard let panel = QLPreviewPanel.shared() else { return }
            if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
                panel.orderOut(nil)
            } else if !selectedItems.isEmpty {
                panel.makeKeyAndOrderFront(nil)
            }
        }

        func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
            tab?.isRemote == true ? 0 : selectedItems.count
        }

        func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
            let selected = selectedItems
            return selected.indices.contains(index) ? selected[index].url as NSURL : nil
        }

        func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
            // Let the arrow keys keep moving the selection while the preview is open.
            guard event.type == .keyDown, let table else { return false }
            table.keyDown(with: event)
            return true
        }

        // MARK: Drag and drop

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard items.indices.contains(row) else { return nil }
            let url = items[row].url
            guard url.isRemote else { return url as NSURL }
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .twofoldRemoteItem)
            return item
        }

        private func droppedURLs(_ info: NSDraggingInfo) -> [URL] {
            let pasteboard = info.draggingPasteboard
            let remote = (pasteboard.pasteboardItems ?? [])
                .compactMap { $0.string(forType: .twofoldRemoteItem) }
                .compactMap { URL(string: $0) }
                .filter(\.isRemote)
            if !remote.isEmpty { return remote }
            let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
            return pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        }

        /// Where a drop would land and whether it copies or moves; nil when it makes no sense.
        private func dropPlan(_ info: NSDraggingInfo, row: Int, operation: NSTableView.DropOperation)
            -> (kind: OperationKind, urls: [URL], directory: URL, onRow: Bool)?
        {
            guard let tab else { return nil }
            let urls = droppedURLs(info)
            guard !urls.isEmpty else { return nil }

            var directory = tab.url
            var onRow = false
            if operation == .on, items.indices.contains(row), items[row].isBrowsable {
                directory = items[row].url
                onRow = true
            }
            // A folder cannot be dropped into itself or its own subfolders.
            if urls.contains(where: { FileOps.isInside(directory, ancestor: $0) }) { return nil }

            // Dragging moves within one disk or one server, and copies everywhere else.
            let sameVolume: Bool
            if urls[0].isRemote || directory.isRemote {
                sameVolume = urls[0].connectionID == directory.connectionID
            } else {
                sameVolume = Self.volumeID(urls[0]) == Self.volumeID(directory)
            }
            let mask = info.draggingSourceOperationMask
            let wantsCopy = NSEvent.modifierFlags.contains(.option) || !sameVolume || !mask.contains(.move)
            let kind: OperationKind = wantsCopy ? .copy : .move
            if kind == .move, urls.allSatisfy({ FileOps.sameFolder($0.parentLocation, directory) }) {
                return nil
            }
            return (kind, urls, directory, onRow)
        }

        private static func volumeID(_ url: URL) -> String {
            let values = try? url.resourceValues(forKeys: [.volumeURLKey])
            return values?.volume?.path ?? "/"
        }

        func tableView(
            _ tableView: NSTableView,
            validateDrop info: NSDraggingInfo,
            proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            guard let plan = dropPlan(info, row: row, operation: dropOperation) else { return [] }
            if !plan.onRow { tableView.setDropRow(-1, dropOperation: .on) }
            return plan.kind == .copy ? .copy : .move
        }

        func tableView(
            _ tableView: NSTableView,
            acceptDrop info: NSDraggingInfo,
            row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            guard let plan = dropPlan(info, row: row, operation: dropOperation) else { return false }
            // Start after the drag has finished, so a name-conflict dialog does not block it.
            DispatchQueue.main.async { [app] in
                app.start(plan.kind, plan.urls, to: plan.directory)
            }
            return true
        }

        // MARK: Context menu

        func buildMenu() -> NSMenu {
            let menu = NSMenu()
            guard let tab else { return menu }
            activate()
            let selected = selectedItems
            let single = selected.count == 1 ? selected.first : nil
            let singleFolder = single.flatMap { $0.isBrowsable ? $0 : nil }
            let app = self.app

            let isRemote = tab.isRemote

            if !selected.isEmpty {
                menu.addItem(ActionMenuItem("Open") { app.openSelection() })
                if selected.contains(where: { !$0.isDirectory }) {
                    menu.addItem(ActionMenuItem(app.editor.map { "Edit in \(ExternalApps.name(of: $0))" } ?? "Edit") {
                        app.editSelection()
                    })
                }
                if let folder = singleFolder {
                    menu.addItem(ActionMenuItem("Open in New Tab") { app.openInNewTab(folder.url) })
                    menu.addItem(ActionMenuItem("Open in Other Pane") { app.openInOtherPane(folder.url) })
                }
                if !isRemote {
                    menu.addItem(ActionMenuItem("Quick Look") { [weak self] in self?.toggleQuickLook() })
                }
                menu.addItem(.separator())
                menu.addItem(ActionMenuItem("Copy to Other Pane") { app.copyToOtherPane() })
                menu.addItem(ActionMenuItem("Move to Other Pane") { app.moveToOtherPane() })
                menu.addItem(ActionMenuItem(single != nil ? "Rename" : "Rename \(selected.count) Items…") {
                    app.renameSelection()
                })
                menu.addItem(ActionMenuItem(isRemote ? "Delete…" : "Move to Trash") { app.trashSelection() })
                menu.addItem(ActionMenuItem("Get Info") { app.showInfo() })
                if !isRemote {
                    menu.addItem(.separator())
                    menu.addItem(ActionMenuItem(single != nil ? "Compress" : "Compress \(selected.count) Items") {
                        app.compressSelection()
                    })
                    if app.selectionHasArchive {
                        menu.addItem(ActionMenuItem("Extract Here") { app.extractSelection(toOtherPane: false) })
                        if !app.otherPane.tab.isRemote {
                            menu.addItem(ActionMenuItem("Extract to Other Pane") { app.extractSelection(toOtherPane: true) })
                        }
                    }
                }
                menu.addItem(.separator())
                if !isRemote {
                    menu.addItem(ActionMenuItem("Copy") { app.copyToPasteboard() })
                }
            }
            menu.addItem(ActionMenuItem("Paste") { app.pasteFromPasteboard() })
            menu.addItem(ActionMenuItem(selected.count > 1 ? "Copy Paths" : "Copy Path") { app.copyPaths() })
            menu.addItem(.separator())

            if !isRemote {
                let revealTargets = selected.isEmpty ? [tab.url] : selected.map(\.url)
                menu.addItem(ActionMenuItem("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(revealTargets)
                })
            }
            let terminalFolder = singleFolder?.url ?? tab.url
            if !isRemote || Remotes.shared.connection(tab.url.connectionID ?? UUID())?.kind == .sftp {
                menu.addItem(ActionMenuItem("Open in Terminal") { app.openTerminal(at: terminalFolder) })
            }
            let favorite = singleFolder?.url ?? tab.url
            if !app.isFavorite(favorite) {
                menu.addItem(ActionMenuItem("Add to Favourites") { app.addFavorites([favorite]) })
                menu.addItem(.separator())
            } else if !isRemote {
                menu.addItem(.separator())
            }
            menu.addItem(ActionMenuItem("New Folder…") { app.newFolder() })
            return menu
        }
    }
}

// MARK: - Table view

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func run() { handler() }
}

final class PaneTableView: NSTableView {
    weak var coordinator: FileTableView.Coordinator?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { coordinator?.activate() }
        return accepted
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        if coordinator?.isActiveSide == true {
            window.makeFirstResponder(self)
        }
        DispatchQueue.main.async { [weak self] in self?.coordinator?.fitColumns() }
    }

    override func keyDown(with event: NSEvent) {
        if coordinator?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Cmd-W closes the active pane's tab; with one tab left it falls through and closes the window.
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command, event.charactersIgnoringModifiers == "w",
           let coordinator, coordinator.isActiveSide, coordinator.closeActiveTab() {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        window?.makeFirstResponder(self)
        if row >= 0 {
            if !selectedRowIndexes.contains(row) {
                selectRowIndexes([row], byExtendingSelection: false)
            }
        } else {
            deselectAll(nil)
        }
        return coordinator?.buildMenu()
    }

    // Edit menu: Copy and Paste work on files.
    @objc func copy(_ sender: Any?) {
        coordinator?.activate()
        coordinator?.app.copyToPasteboard()
    }

    @objc func paste(_ sender: Any?) {
        coordinator?.activate()
        coordinator?.app.pasteFromPasteboard()
    }

    @objc func toggleQuickLook(_ sender: Any?) {
        coordinator?.toggleQuickLook()
    }

    // Quick Look asks the focused view for the items to preview.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = coordinator
        panel.delegate = coordinator
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}
