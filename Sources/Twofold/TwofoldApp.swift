import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        #if DEBUG
        DebugSnapshot.runIfRequested()
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.saveSession()
    }
}

@main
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

            CommandGroup(replacing: .newItem) {
                Button("New Tab") { app.newTab() }
                    .keyboardShortcut("t")
                Button("New Folder…") { app.newFolder() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Button("Open") { app.openSelection() }
                    .keyboardShortcut(.downArrow)
                Button("Rename…") { app.renameSelection() }
                    .keyboardShortcut(functionKey(NSF2FunctionKey), modifiers: [])
                Button("Copy to Other Pane") { app.copyToOtherPane() }
                    .keyboardShortcut(functionKey(NSF5FunctionKey), modifiers: [])
                Button("Move to Other Pane") { app.moveToOtherPane() }
                    .keyboardShortcut(functionKey(NSF6FunctionKey), modifiers: [])
                Button("Move to Trash") { app.trashSelection() }
                    .keyboardShortcut(.delete)
            }

            CommandGroup(after: .toolbar) {
                Toggle("Show Hidden Files", isOn: Binding(
                    get: { app.showHidden },
                    set: { _ in app.toggleHidden() }
                ))
                .keyboardShortcut(".", modifiers: [.command, .shift])
                Button("Reload") { app.reloadAll() }
                    .keyboardShortcut("r")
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
                Divider()
                Button("Switch Pane") { app.focus(app.activeSide.other) }
                Button("Show Same Folder in Other Pane") { app.openInOtherPane(app.activePane.tab.url) }
            }
        }
    }

    private func functionKey(_ code: Int) -> KeyEquivalent {
        KeyEquivalent(Character(UnicodeScalar(code)!))
    }
}
