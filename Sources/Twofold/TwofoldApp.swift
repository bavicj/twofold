import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Copies of server files opened last time are no longer needed.
        Remotes.removeStaleOpenedFiles()
        Updater.checkAtLaunch()
        #if DEBUG
        DebugSnapshot.runIfRequested()
        if CommandLine.arguments.contains("--install-latest") { Updater.debugInstallLatest() }
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.saveSession()
        AppState.shared.sendUnsavedEditsBeforeQuitting()
        Remotes.shared.shutdown()
    }
}

@main
enum Launcher {
    static func main() {
        // ssh starts a second copy of this program to ask for passwords; that copy
        // only passes the question on to the running app and never opens a window.
        AskpassHelper.runIfRequested()
        TwofoldApp.main()
    }
}

struct TwofoldApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let app = AppState.shared

    var body: some Scene {
        Window("Twofold", id: "main") {
            ContentView()
                .environment(app)
                .frame(minWidth: 900, minHeight: 480)
        }
        .defaultSize(width: 1280, height: 760)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()

            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Updater.check(manual: true) }
                Toggle("Check for Updates Automatically", isOn: Binding(
                    get: { app.checksForUpdates },
                    set: { app.checksForUpdates = $0 }
                ))
            }

            CommandGroup(replacing: .newItem) {
                Button("New Tab") { app.newTab() }
                    .keyboardShortcut("t")
                Button("New Folder…") { app.newFolder() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New Connection…") { app.newConnection() }
                    .keyboardShortcut("k")
                Divider()
                Button("Open") { app.openSelection() }
                    .keyboardShortcut(.downArrow)
                Button(app.editor.map { "Edit in \(ExternalApps.name(of: $0))" } ?? "Edit") { app.editSelection() }
                    .keyboardShortcut(functionKey(NSF4FunctionKey), modifiers: [])
                Button("Rename") { app.renameSelection() }
                    .keyboardShortcut(functionKey(NSF2FunctionKey), modifiers: [])
                Button("Get Info") { app.showInfo() }
                    .keyboardShortcut("i")
                Button("Copy to Other Pane") { app.copyToOtherPane() }
                    .keyboardShortcut(functionKey(NSF5FunctionKey), modifiers: [])
                Button("Move to Other Pane") { app.moveToOtherPane() }
                    .keyboardShortcut(functionKey(NSF6FunctionKey), modifiers: [])
                Button(app.activePane.tab.isRemote ? "Delete from Server…" : "Move to Trash") { app.trashSelection() }
                    .keyboardShortcut(.delete)
                Divider()
                Button("Compress") { app.compressSelection() }
                Button("Extract Here") { app.extractSelection(toOtherPane: false) }
                Button("Extract to Other Pane") { app.extractSelection(toOtherPane: true) }
                Divider()
                Button("Compare Folders…") { app.compareFolders() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
            }

            CommandGroup(replacing: .undoRedo) {
                Button(app.undoTitle) { app.undo() }
                    .keyboardShortcut("z")
                Button("Redo") { app.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }

            CommandGroup(after: .toolbar) {
                Toggle("Show Hidden Files", isOn: Binding(
                    get: { app.showHidden },
                    set: { _ in app.toggleHidden() }
                ))
                .keyboardShortcut(".", modifiers: [.command, .shift])
                Button("Reload") { app.reloadAll() }
                    .keyboardShortcut("r")
                Button("Filter by Name") { app.showFilter() }
                    .keyboardShortcut("f")
                Divider()
            }

            CommandMenu("Go") {
                Button("Back") { app.activePane.tab.goBack() }
                    .keyboardShortcut("[")
                Button("Forward") { app.activePane.tab.goForward() }
                    .keyboardShortcut("]")
                Button("Enclosing Folder") { app.activePane.tab.goUp() }
                    .keyboardShortcut(.upArrow)
                Divider()
                Button("Home") { app.goHome() }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Go to Folder…") { app.goToFolder() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Open in Terminal") { app.openTerminal(at: app.activePane.tab.url) }
                    .keyboardShortcut("t", modifiers: [.command, .option])
                Divider()
                Button("Show Next Tab") { app.showNeighbourTab(1) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Show Previous Tab") { app.showNeighbourTab(-1) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                Menu("Show Tab") {
                    ForEach(1...9, id: \.self) { number in
                        Button("Tab \(number)") { app.showTab(number) }
                            .keyboardShortcut(KeyEquivalent(Character("\(number)")))
                    }
                }
                Divider()
                Button("Switch Pane") { app.focus(app.activeSide.other) }
                Button("Show Same Folder in Other Pane") { app.openInOtherPane(app.activePane.tab.url) }
            }

            // In place of "Twofold Help", which has no help book to open.
            CommandGroup(replacing: .help) {
                Button("Twofold Website") { NSWorkspace.shared.open(Links.website) }
                Button("Guide and Keyboard Shortcuts") { NSWorkspace.shared.open(Links.guide) }
                Button("Report a Problem…") { NSWorkspace.shared.open(Links.issues) }
                Divider()
                Button("Support Twofold…") { NSWorkspace.shared.open(Links.support) }
            }
        }

        Settings {
            SettingsView()
                .environment(app)
        }
    }

    private func functionKey(_ code: Int) -> KeyEquivalent {
        KeyEquivalent(Character(UnicodeScalar(code)!))
    }
}

/// Pages the Help menu opens in the browser.
enum Links {
    static let website = URL(string: "https://bavicj.github.io/twofold/")!
    static let guide = URL(string: "https://github.com/\(UpdateCheck.repository)#readme")!
    static let issues = URL(string: "https://github.com/\(UpdateCheck.repository)/issues")!
    /// Where people who want to say thanks can leave a tip.
    static let support = URL(string: "https://ko-fi.com/twofoldapp")!
}
