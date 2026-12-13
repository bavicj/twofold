import AppKit
import SwiftUI

/// The sheet for adding or changing a saved server.
struct ConnectionEditor: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var draft: Connection
    @State private var portText: String
    @State private var password = ""
    private let isNew: Bool
    private let hasSavedPassword: Bool

    init(connection: Connection) {
        _draft = State(initialValue: connection)
        _portText = State(initialValue: connection.port.map(String.init) ?? "")
        isNew = connection.host.isEmpty
        hasSavedPassword = !connection.host.isEmpty && Remotes.shared.hasSavedPassword(connection.id)
    }

    private var port: Int? {
        let text = portText.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : Int(text)
    }

    private var portIsValid: Bool {
        portText.trimmingCharacters(in: .whitespaces).isEmpty || (port.map { (1...65535).contains($0) } ?? false)
    }

    private var canSave: Bool {
        !draft.host.trimmingCharacters(in: .whitespaces).isEmpty && portIsValid
    }

    private var passwordHint: String {
        if hasSavedPassword { return "A password is saved in your Keychain. Type a new one to replace it." }
        switch draft.kind {
        case .sftp: return "Saved in your Keychain. Leave empty to log in with an SSH key, or to be asked when connecting."
        case .ftp, .ftps: return "Saved in your Keychain. Leave empty to be asked when connecting."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "New Connection" : "Edit Connection")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 20)
                .padding(.top, 18)

            Form {
                Section {
                    Picker("Type", selection: $draft.kind) {
                        ForEach(RemoteProtocol.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    TextField("Name", text: $draft.name, prompt: Text("Shown in the sidebar (optional)"))
                }

                Section {
                    TextField("Server", text: $draft.host, prompt: Text("example.com"))
                        .autocorrectionDisabled()
                    TextField("Port", text: $portText, prompt: Text("\(String(draft.kind.defaultPort)) (standard)"))
                    TextField("User", text: $draft.user, prompt: Text(draft.kind == .sftp ? "Your user name on the server" : "Empty for anonymous"))
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password, prompt: Text(hasSavedPassword ? "••••••••" : "Optional"))
                    Text(passwordHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    TextField("Start folder", text: $draft.startPath, prompt: Text("Where the server puts you (optional)"))
                        .autocorrectionDisabled()
                    if draft.kind == .sftp {
                        HStack {
                            TextField("SSH key", text: $draft.keyFile, prompt: Text("Chosen automatically (optional)"))
                                .autocorrectionDisabled()
                            Button("Choose…", action: chooseKey)
                        }
                    }
                    if draft.kind == .ftp {
                        Label("Plain FTP sends the password and files unprotected. Prefer SFTP or FTP with TLS when the server offers it.", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.title = "Choose an SSH private key"
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if panel.runModal() == .OK, let url = panel.url {
            draft.keyFile = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }

    private func save() {
        var connection = draft
        connection.name = connection.name.trimmingCharacters(in: .whitespaces)
        connection.host = connection.host.trimmingCharacters(in: .whitespaces)
        connection.user = connection.user.trimmingCharacters(in: .whitespaces)
        connection.startPath = connection.startPath.trimmingCharacters(in: .whitespaces)
        connection.keyFile = connection.kind == .sftp ? connection.keyFile.trimmingCharacters(in: .whitespaces) : ""
        connection.port = port
        app.saveConnection(connection, password: password)
        dismiss()
    }
}
