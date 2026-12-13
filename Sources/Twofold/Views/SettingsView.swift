import AppKit
import SwiftUI

/// The Settings window (⌘,): which terminal and editor Twofold hands work to, and the update check.
struct SettingsView: View {
    @Environment(AppState.self) private var app
    @State private var editors: [URL] = []

    var body: some View {
        @Bindable var app = app

        Form {
            Section {
                Picker("Terminal", selection: $app.terminal) {
                    ForEach(ExternalApps.Terminal.installed) { terminal in
                        Text(terminal.name).tag(terminal)
                    }
                }
                Text("Used by Open in Terminal (⌥⌘T), on this Mac and on SFTP servers.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Editor", selection: $app.editor) {
                    Text("Each file’s usual app").tag(URL?.none)
                    Divider()
                    ForEach(choices, id: \.self) { editor in
                        Label {
                            Text(ExternalApps.name(of: editor))
                        } icon: {
                            Image(nsImage: ExternalApps.icon(of: editor))
                        }
                        .tag(URL?.some(editor))
                    }
                }
                HStack {
                    Text("Opens the selected files when you press F4, also from a server.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Other…", action: chooseEditor)
                        .controlSize(.small)
                }
            }

            Section {
                Toggle("Check for updates automatically", isOn: $app.checksForUpdates)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { editors = ExternalApps.editors() }
    }

    /// The apps that can open text, plus the chosen one when it is not among them.
    private var choices: [URL] {
        guard let editor = app.editor, !editors.contains(editor) else { return editors }
        return editors + [editor]
    }

    private func chooseEditor() {
        let panel = NSOpenPanel()
        panel.title = "Choose an Editor"
        panel.prompt = "Choose"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            app.editor = url.standardizedFileURL
        }
    }
}
