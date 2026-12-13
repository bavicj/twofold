#if DEBUG
import AppKit
import SwiftUI

/// Development aid, compiled into debug builds only:
///
///     .build/debug/Twofold --snapshot <file.png> [--demo] [--demo-remote <folder>]
///                          [--demo-ftp <port> --upload <file>] [--editor] [--light]
///
/// saves a picture of the window and quits. `--demo` first opens a second tab,
/// selects a few files and shows a sample progress card; `--demo-remote` adds sample
/// servers and shows <folder> in the right pane as if it were on one; `--demo-ftp` connects
/// to an FTP server on this Mac's <port> and uploads <file> to it; `--editor` opens
/// the connection sheet (saved next to the picture as <file>-sheet.png); `--light`
/// forces light mode.
@MainActor
enum DebugSnapshot {
    static func runIfRequested() {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--snapshot"), arguments.indices.contains(index + 1) else { return }
        let path = arguments[index + 1]

        if arguments.contains("--light") {
            NSApp.appearance = NSAppearance(named: .aqua)
        }
        if arguments.contains("--dark") {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        if arguments.contains("--demo") {
            let app = AppState.shared
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                app.left.addTab(url: URL(fileURLWithPath: "/Applications"), showHidden: false)
                app.left.activeIndex = 0
                app.right.tab.navigate(to: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                let tab = app.left.tab
                tab.selection = Set(tab.items.dropFirst(2).prefix(3).map(\.url))
                app.focus(.left)
                app.debugShowSampleOperation()
            }
        }
        if let flag = arguments.firstIndex(of: "--demo-remote"), arguments.indices.contains(flag + 1) {
            let app = AppState.shared
            let folder = arguments[flag + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let server = app.debugAddSampleConnections()
                app.right.tab.navigate(to: RemoteURL.make(server.id, path: folder, isDirectory: true))
                app.focus(.right)
            }
        }
        // Every value follows its own flag: AppKit takes a bare path as "open this file" and quits.
        if let flag = arguments.firstIndex(of: "--demo-ftp"), arguments.indices.contains(flag + 1),
           let port = Int(arguments[flag + 1]),
           let file = arguments.firstIndex(of: "--upload"), arguments.indices.contains(file + 1) {
            // Goes the whole way the app does: saved connection → log in → show → upload a file.
            let app = AppState.shared
            let upload = URL(fileURLWithPath: arguments[file + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let server = app.debugAddFTPConnection(port: port)
                app.focus(.right)
                app.connect(server)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                app.start(.copy, [upload], to: app.right.tab.url)
            }
        }
        // --left <folder> / --right <folder> show folders; --filter <text> filters the left pane;
        // --compare opens the comparison of both panes; --batch-rename and --inline-rename
        // select items in the left pane and start renaming them.
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        let app = AppState.shared
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if let left = value("--left") { app.left.tab.navigate(to: URL(fileURLWithPath: left)) }
            if let right = value("--right") { app.right.tab.navigate(to: URL(fileURLWithPath: right)) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            if let text = value("--filter") {
                app.focus(.left)
                app.showFilter()
                app.left.tab.setFilter(text)
            }
            if arguments.contains("--tab-numbers") {
                // Just before the picture: losing the keyboard to another app hides the numbers again.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { app.debugShowTabNumbers() }
            }
            if arguments.contains("--compare") { app.compareFolders() }
            // --info <n> selects the first n items of the active pane and shows their details.
            if let count = value("--info").flatMap({ Int($0) }) {
                let tab = app.activePane.tab
                tab.selection = Set(tab.items.prefix(count).map(\.url))
                app.showInfo()
            }
            if arguments.contains("--batch-rename") {
                app.focus(.left)
                app.left.tab.selection = Set(app.left.tab.items.prefix(5).map(\.url))
                app.renameSelection()
            }
            if arguments.contains("--inline-rename") {
                app.focus(.left)
                app.left.tab.selection = Set(app.left.tab.items.dropFirst(2).prefix(1).map(\.url))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { app.renameSelection() }
            }
        }
        // --latest-release <owner/repo> asks GitHub for that repository's newest release and
        // prints what Twofold would offer; --update-dialog shows the "new version" dialog.
        if let repository = value("--latest-release") {
            Task {
                do {
                    if let release = try await UpdateCheck.fetchLatest(repository: repository) {
                        print("version \(release.version)\npage \(release.page)\ndownload \(release.download?.absoluteString ?? "none")\nnotes \(release.notes.count) characters")
                    } else {
                        print("no release published")
                    }
                } catch {
                    print("error: \(error.localizedDescription)")
                }
                exit(0)
            }
        }
        if arguments.contains("--update-dialog") {
            // Timers, not the main queue: the queue stands still while a dialog is up.
            let snap = Timer(timeInterval: 2.4, repeats: false) { _ in
                MainActor.assumeIsolated {
                    if let dialog = NSApp.modalWindow, let png = capture(dialog) {
                        try? png.write(to: URL(fileURLWithPath: (path as NSString).deletingPathExtension + "-dialog.png"))
                    }
                    exit(0)
                }
            }
            RunLoop.main.add(snap, forMode: .common)
            let show = Timer(timeInterval: 1.2, repeats: false) { _ in
                MainActor.assumeIsolated {
                    _ = Dialogs.update(
                        version: "0.5.0", current: "0.4.0",
                        notes: "New in this version\n\n• Search through subfolders\n• Faster listing of large server folders\n• Fixes for renaming on FTP servers",
                        obstacle: arguments.contains("--cannot-install") ? "Twofold may not change the folder it is in (/Applications)." : nil
                    )
                }
            }
            RunLoop.main.add(show, forMode: .common)
        }
        if arguments.contains("--settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let hosting = NSHostingController(rootView: SettingsView().environment(AppState.shared))
                let window = NSWindow(contentViewController: hosting)
                window.title = "Settings"
                window.styleMask = [.titled, .closable]
                window.isReleasedWhenClosed = false
                window.center()
                window.makeKeyAndOrderFront(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    if let png = capture(window) {
                        try? png.write(to: URL(fileURLWithPath: (path as NSString).deletingPathExtension + "-settings.png"))
                    }
                }
            }
        }
        if arguments.contains("--editor") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                AppState.shared.newConnection()
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            // --menus <file> writes every menu item that has a keyboard shortcut, one per line.
            if let file = value("--menus") {
                var lines: [String] = []
                func walk(_ menu: NSMenu, _ path: String) {
                    for item in menu.items {
                        let here = path.isEmpty ? item.title : path + " > " + item.title
                        if item.keyEquivalent.isEmpty, arguments.contains("--all-items"), !item.isSeparatorItem, item.submenu == nil {
                            // --all-items lists the items without a shortcut too.
                            lines.append("\t\(here)")
                        }
                        if !item.keyEquivalent.isEmpty {
                            let flags = item.keyEquivalentModifierMask
                            let keys = (flags.contains(.control) ? "ctrl+" : "") + (flags.contains(.option) ? "opt+" : "")
                                + (flags.contains(.shift) ? "shift+" : "") + (flags.contains(.command) ? "cmd+" : "")
                            let key = item.keyEquivalent.unicodeScalars.map { $0.value < 0x20 || $0.value > 0x7E ? "U+\(String($0.value, radix: 16))" : String($0) }.joined()
                            lines.append("\(keys)\(key)\t\(here)")
                        }
                        if let submenu = item.submenu {
                            // SwiftUI fills a menu in when it is about to open.
                            submenu.delegate?.menuNeedsUpdate?(submenu)
                            walk(submenu, here)
                        }
                    }
                }
                if let main = NSApp.mainMenu {
                    walk(main, "")
                    // The app menu in full, shortcuts or not.
                    if let appMenu = main.items.first?.submenu {
                        lines += appMenu.items.filter { !$0.isSeparatorItem }.map { "app menu\t\($0.title)" }
                    }
                }
                try? lines.joined(separator: "\n").write(toFile: file, atomically: true, encoding: .utf8)
            }
            if let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
               let png = capture(window) {
                do {
                    try png.write(to: URL(fileURLWithPath: path))
                } catch {
                    FileHandle.standardError.write(Data("snapshot not written: \(error.localizedDescription)\n".utf8))
                }
                if let sheet = window.attachedSheet, let sheetPNG = capture(sheet) {
                    let base = (path as NSString).deletingPathExtension
                    try? sheetPNG.write(to: URL(fileURLWithPath: base + "-sheet.png"))
                }
            }
            else {
                let windows = NSApp.windows.map { "\($0.className) visible=\($0.isVisible)" }.joined(separator: ", ")
                FileHandle.standardError.write(Data("snapshot: no window to capture (\(windows))\n".utf8))
            }
            exit(0)
        }
    }

    /// Captures this app's own window as the window server draws it (including the
    /// translucent sidebar and toolbar), falling back to asking the views to draw themselves.
    private static func capture(_ window: NSWindow) -> Data? {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") {
            let createImage = unsafeBitCast(symbol, to: CreateImage.self)
            let includingWindow: UInt32 = 1 << 3
            let ignoreFraming: UInt32 = 1 << 0
            if let image = createImage(.null, includingWindow, UInt32(window.windowNumber), ignoreFraming)?.takeRetainedValue() {
                return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            }
        }
        guard let view = window.contentView?.superview ?? window.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}
#endif
