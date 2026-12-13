import AppKit

/// Hands out the client for each saved connection and answers their login questions.
/// Safe to use from any thread.
final class Remotes: @unchecked Sendable {
    static let shared = Remotes()

    private let lock = NSLock()
    private var connections: [UUID: Connection] = [:]
    private var clients: [UUID: RemoteClient] = [:]
    /// Passwords and passphrases typed during this run of the app.
    private var secrets: [String: String] = [:]
    private var workDirectory: URL?
    private var askpass: AskpassServer?

    // MARK: Connections

    func setConnections(_ list: [Connection]) {
        lock.lock()
        let previous = connections
        connections = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var outdated: [RemoteClient] = []
        for (id, client) in clients where connections[id] != previous[id] {
            outdated.append(client)
            clients[id] = nil
        }
        lock.unlock()
        closeInBackground(outdated)
    }

    func connection(_ id: UUID) -> Connection? {
        lock.lock()
        defer { lock.unlock() }
        return connections[id]
    }

    func name(for id: UUID?) -> String {
        id.flatMap(connection)?.displayName ?? "Server"
    }

    /// Uses the given client for a connection id. For tests.
    func setClient(_ client: RemoteClient?, for id: UUID) {
        lock.lock()
        clients[id] = client
        lock.unlock()
    }

    // MARK: Clients

    func client(for url: URL) throws -> RemoteClient {
        guard let id = url.connectionID else {
            throw RemoteError(message: "This is not a folder on a server.")
        }
        return try client(for: id)
    }

    func client(for id: UUID) throws -> RemoteClient {
        lock.lock()
        defer { lock.unlock() }
        if let existing = clients[id] { return existing }
        guard let connection = connections[id] else {
            throw RemoteError(message: "This connection no longer exists.")
        }
        let handler: AuthHandler = { [weak self] prompt in self?.answer(prompt, for: connection) }
        let client: RemoteClient
        switch connection.kind {
        case .sftp:
            let folder = preparedWorkDirectory()
            var asking: SFTPClient.Asking?
            if let folder, let helper = Bundle.main.executablePath {
                if askpass == nil { askpass = AskpassServer(directory: folder) }
                if let askpass { asking = SFTPClient.Asking(server: askpass, helper: helper, handler: handler) }
            }
            // ssh needs room for a temporary suffix, and socket paths are short by nature.
            let control = folder?.appendingPathComponent("c" + id.uuidString.prefix(8).lowercased()).path
            client = SFTPClient(
                transport: .ssh(host: connection.host, port: connection.port, user: connection.user, keyFile: connection.keyFile),
                controlPath: control.flatMap { $0.utf8.count <= 80 ? $0 : nil },
                asking: asking
            )
        case .ftp, .ftps:
            client = FTPClient(
                host: connection.host,
                port: connection.port ?? connection.kind.defaultPort,
                user: connection.user,
                useTLS: connection.kind == .ftps,
                handler: handler
            )
        }
        clients[id] = client
        return client
    }

    /// A private folder with a short path for the sockets ssh and the login helper use.
    private func preparedWorkDirectory() -> URL? {
        if let workDirectory { return workDirectory }
        var folder = FileManager.default.temporaryDirectory.appendingPathComponent("tf\(getpid())", isDirectory: true)
        if folder.path.utf8.count > 64 {
            folder = URL(fileURLWithPath: "/tmp/twofold-\(getuid())-\(getpid())", isDirectory: true)
        }
        do {
            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return nil
        }
        workDirectory = folder
        return folder
    }

    func items(in url: URL) throws -> [FileItem] {
        try client(for: url).list(url.remotePath).map { FileItem(entry: $0, in: url) }
    }

    func disconnect(_ id: UUID) {
        lock.lock()
        let client = clients.removeValue(forKey: id)
        lock.unlock()
        closeInBackground(client.map { [$0] } ?? [])
    }

    private func closeInBackground(_ clients: [RemoteClient]) {
        guard !clients.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            for client in clients { client.disconnect() }
        }
    }

    /// Closes every connection and removes the temporary files. Call when the app quits.
    func shutdown() {
        lock.lock()
        let open = Array(clients.values)
        clients = [:]
        let folder = workDirectory
        workDirectory = nil
        let server = askpass
        askpass = nil
        lock.unlock()
        for client in open { client.disconnect() }
        server?.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.removeItem(at: Self.openedFilesFolder)
    }

    /// Where files from a server are put when they are opened with a double-click.
    /// Each running copy of Twofold has a folder of its own, named after its process.
    static var openedFilesFolder: URL {
        openedFilesBase.appendingPathComponent(String(ProcessInfo.processInfo.processIdentifier), isDirectory: true)
    }

    private static var openedFilesBase: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Twofold-opened", isDirectory: true)
    }

    /// Removes the opened copies that earlier runs left behind. The folder of a copy of
    /// Twofold that is still running is left alone: its files may be open in an editor.
    static func removeStaleOpenedFiles(isRunning: (pid_t) -> Bool = { kill($0, 0) == 0 || errno == EPERM }) {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: openedFilesBase.path)) ?? []
        for name in names {
            if let pid = pid_t(name), pid != ProcessInfo.processInfo.processIdentifier, isRunning(pid) { continue }
            try? fileManager.removeItem(at: openedFilesBase.appendingPathComponent(name))
        }
    }

    // MARK: Passwords

    static func passwordAccount(_ id: UUID) -> String { id.uuidString }
    private static func passphraseAccount(_ id: UUID) -> String { id.uuidString + ".passphrase" }

    func hasSavedPassword(_ id: UUID) -> Bool {
        Keychain.hasPassword(for: Self.passwordAccount(id))
    }

    func savePassword(_ password: String, for id: UUID) {
        Keychain.setPassword(password, for: Self.passwordAccount(id))
        lock.lock()
        secrets[Self.passwordAccount(id)] = password
        lock.unlock()
    }

    /// Removes everything saved for a connection.
    func forgetSecrets(_ id: UUID) {
        for account in [Self.passwordAccount(id), Self.passphraseAccount(id)] {
            Keychain.removePassword(for: account)
            lock.lock()
            secrets[account] = nil
            lock.unlock()
        }
    }

    private func answer(_ prompt: AuthPrompt, for connection: Connection) -> String? {
        let name = connection.displayName
        switch prompt {
        case .hostKey(let details):
            return onMain { Dialogs.trustServer(name: name, details: details) } ? "yes" : "no"
        case .password(_, let retry):
            let who = connection.user.isEmpty ? connection.host : "\(connection.user)@\(connection.host)"
            return secret(
                account: Self.passwordAccount(connection.id),
                title: "Password for “\(name)”",
                detail: "Enter the password for \(who).",
                retry: retry
            )
        case .passphrase(let question, let retry):
            return secret(
                account: Self.passphraseAccount(connection.id),
                title: "Passphrase for the SSH key",
                detail: question,
                retry: retry
            )
        case .other(let question):
            return onMain { Dialogs.secret(title: name, detail: question, retry: false, canRemember: false) }?.value
        }
    }

    private func secret(account: String, title: String, detail: String, retry: Bool) -> String? {
        if !retry {
            lock.lock()
            let known = secrets[account]
            lock.unlock()
            if let known { return known }
            if let saved = Keychain.password(for: account) {
                lock.lock()
                secrets[account] = saved
                lock.unlock()
                return saved
            }
        }
        guard let entered = onMain({ Dialogs.secret(title: title, detail: detail, retry: retry, canRemember: true) }) else {
            return nil
        }
        lock.lock()
        secrets[account] = entered.value
        lock.unlock()
        if entered.remember { Keychain.setPassword(entered.value, for: account) }
        return entered.value
    }

    /// Login questions arrive on background threads; windows belong to the main thread.
    private func onMain<T>(_ body: @MainActor () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(body) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
    }
}
