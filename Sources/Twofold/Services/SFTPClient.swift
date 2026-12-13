import Foundation

/// SFTP through the `sftp` program that ships with macOS. Each call runs one short batch of
/// sftp commands; a shared background ssh connection keeps the calls after the first fast.
/// Because it is the system's own ssh, keys, the ssh agent and ~/.ssh/config all apply.
final class SFTPClient: RemoteClient, @unchecked Sendable {
    enum Transport {
        /// `port` nil leaves the choice to ssh (22, or what ~/.ssh/config says).
        case ssh(host: String, port: Int?, user: String, keyFile: String)
        /// Talks straight to an sftp server program on this Mac, without ssh. For tests.
        case direct(server: String)
    }

    struct Asking {
        let server: AskpassServer
        /// The program ssh starts to ask a question: Twofold itself.
        let helper: String
        let handler: AuthHandler
    }

    private let transport: Transport
    /// Where the shared background connection keeps its socket; nil turns sharing off.
    private let controlPath: String?
    private let asking: Asking?
    private let extraOptions: [String]

    private let connectLock = NSLock()
    private let stateLock = NSLock()
    private var connected = false

    init(transport: Transport, controlPath: String? = nil, asking: Asking? = nil, extraOptions: [String] = []) {
        self.transport = transport
        self.controlPath = controlPath
        self.asking = asking
        self.extraOptions = extraOptions
    }

    // MARK: Running sftp

    private var destination: String? {
        guard case .ssh(let host, _, _, _) = transport else { return nil }
        return host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    }

    private func sshOptions() -> [String] {
        guard case .ssh(_, let port, let user, let keyFile) = transport else { return [] }
        // BatchMode=no must come before -b, which would otherwise forbid every question.
        var options = ["-oBatchMode=no", "-oConnectTimeout=15", "-oServerAliveInterval=20", "-oServerAliveCountMax=3"]
        if let controlPath {
            options += ["-oControlMaster=auto", "-oControlPath=\(controlPath)", "-oControlPersist=120"]
        }
        options += extraOptions.map { "-o\($0)" }
        if !user.isEmpty { options.append("-oUser=\(user)") }
        if let port { options.append("-oPort=\(port)") }
        if !keyFile.isEmpty {
            options.append("-oIdentityFile=\((keyFile as NSString).expandingTildeInPath)")
        }
        return options
    }

    /// Runs sftp commands and returns what they printed. Throws on the first command that fails.
    @discardableResult
    private func run(
        _ commands: [String],
        token: CancelToken? = nil,
        onOutput: (@Sendable (String) -> Void)? = nil
    ) throws -> String {
        stateLock.lock()
        let isConnected = connected
        stateLock.unlock()
        // The first call logs in; later ones wait for it instead of asking for the password twice.
        let waitsForLogin = !isConnected
        if waitsForLogin { connectLock.lock() }
        defer { if waitsForLogin { connectLock.unlock() } }

        var arguments = ["-q"]
        switch transport {
        case .direct(let server): arguments += ["-D", server]
        case .ssh: arguments += sshOptions()
        }
        arguments += ["-b", "-"]
        if let destination { arguments.append(destination) }

        var environment = ["LC_ALL": "en_US.UTF-8"]
        var ticket: String?
        if let asking, destination != nil {
            let counter = PromptCounter()
            let handler = asking.handler
            let token = asking.server.register { question in
                Self.answer(question, counter: counter, handler: handler)
            }
            ticket = token
            environment.merge(asking.server.environment(token: token, helper: asking.helper)) { _, new in new }
        }
        defer { if let ticket { asking?.server.unregister(ticket) } }

        let output = try Subprocess.run(
            "/usr/bin/sftp",
            arguments,
            input: commands.joined(separator: "\n") + "\n",
            environment: environment,
            token: token,
            onStdout: onOutput
        )
        guard output.status == 0 else {
            throw RemoteError(message: Self.describe(output.stderr, status: output.status))
        }
        stateLock.lock()
        connected = true
        stateLock.unlock()
        return output.stdout
    }

    private final class PromptCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]

        /// How often this kind of question was asked before, during the same login.
        func next(_ kind: String) -> Int {
            lock.lock()
            defer { lock.unlock() }
            let count = counts[kind, default: 0]
            counts[kind] = count + 1
            return count
        }
    }

    private static func answer(_ question: String, counter: PromptCounter, handler: AuthHandler) -> String? {
        let lower = question.lowercased()
        if lower.contains("continue connecting") {
            return handler(.hostKey(question))
        }
        if lower.contains("passphrase") {
            return handler(.passphrase(question, retry: counter.next("passphrase") > 0))
        }
        if lower.contains("password") {
            return handler(.password(question, retry: counter.next("password") > 0))
        }
        return handler(.other(question))
    }

    private static func describe(_ stderr: String, status: Int32) -> String {
        let lines = stderr
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("sftp>") && !$0.hasPrefix("Warning: Permanently added") }
        if lines.contains(where: { $0.contains("Permission denied (") }) {
            return "The server did not accept the login. Check the user name, password or key."
        }
        // The last line is usually sftp saying the connection closed; the reason is just before it.
        let useful = lines.filter { $0 != "Connection closed" && $0 != "Connection closed." }
        let chosen = useful.isEmpty ? lines : useful
        if chosen.isEmpty { return "The connection to the server failed (code \(status))." }
        return chosen.suffix(3).joined(separator: "\n")
    }

    /// Writes a path the way sftp's command line wants it: every special character escaped,
    /// so spaces, quotes and wildcard characters in names are taken literally.
    static func quote(_ path: String) throws -> String {
        var result = ""
        for scalar in path.unicodeScalars {
            if scalar == "\n" || scalar == "\r" || scalar.value == 0 {
                throw RemoteError(message: "Names with line breaks are not supported.")
            }
            let plain = !scalar.isASCII
                || CharacterSet.alphanumerics.contains(scalar)
                || "/._-".unicodeScalars.contains(scalar)
            if !plain { result.unicodeScalars.append("\\") }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    private static func workingDirectories(in output: String) -> [String] {
        let marker = "Remote working directory: "
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            line.hasPrefix(marker) ? String(line.dropFirst(marker.count)) : nil
        }
    }

    // MARK: RemoteClient

    func homeDirectory() throws -> String {
        guard let home = Self.workingDirectories(in: try run(["pwd"])).first else {
            throw RemoteError(message: "The server did not say which folder it starts in.")
        }
        return home
    }

    func list(_ path: String) throws -> [RemoteEntry] {
        var entries = try rawList(path)
        let links = entries.indices.filter { entries[$0].isSymlink }.prefix(200)
        guard !links.isEmpty else { return entries }

        // A link may point at a folder. Try to step into each one and see whether that worked.
        let folder = try Self.quote(path)
        var commands = ["cd \(folder)", "pwd"]
        for index in links {
            let target = try Self.quote(RemoteURL.join(path, entries[index].name))
            commands += ["-cd \(target)", "pwd", "cd \(folder)"]
        }
        if let output = try? run(commands) {
            let places = Self.workingDirectories(in: output)
            if places.count == links.count + 1 {
                for (offset, index) in links.enumerated() where places[offset + 1] != places[0] {
                    entries[index].isDirectory = true
                    entries[index].size = nil
                }
            }
        }
        return entries
    }

    /// The folder's entries as they are, links not followed.
    private func rawList(_ path: String) throws -> [RemoteEntry] {
        let output = try run(["cd \(try Self.quote(path))", "ls -lan"])
        let listing = output
            .split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("sftp> ") }
            .joined(separator: "\n")
        return ListingParser.list(listing)
    }

    func download(_ path: String, isDirectory: Bool, to local: URL, token: CancelToken?) throws {
        // -r also works for a single file; -p keeps the modification dates.
        try run(["get -rp \(try Self.quote(path)) \(try Self.quote(local.path))"], token: token)
    }

    func upload(_ local: URL, to path: String, token: CancelToken?, meter: TransferMeter?) throws {
        // One command per folder and file, so that sftp's echo of each command says how far it is.
        var commands: [String] = []
        var files: [(path: String, size: Int64)] = []
        try LocalTree.walk(local, to: path, token: token) { folder in
            commands.append("mkdir \(try Self.quote(folder))")
        } file: { source, remote, size in
            commands.append("put \(try Self.quote(source.path)) \(try Self.quote(remote))")
            files.append((remote, size))
        }
        guard let meter, !files.isEmpty else {
            try run(commands, token: token)
            return
        }
        let tracker = UploadTracker(files: files, meter: meter) { [weak self] remote in
            self?.remoteSize(remote)
        }
        defer { tracker.stop() }
        try run(commands, token: token, onOutput: { tracker.feed($0) })
        tracker.complete()
    }

    /// The size of a file on the server right now, to see how far a large upload has come.
    private func remoteSize(_ path: String) -> Int64? {
        guard let quoted = try? Self.quote(path), let output = try? run(["ls -lan \(quoted)"]) else { return nil }
        return ListingParser.list(output).first?.size
    }

    /// Follows an upload: sftp repeats each command as it starts it, which tells which file is
    /// under way; for a large file the server is asked now and then how much has arrived.
    private final class UploadTracker: @unchecked Sendable {
        private let files: [(path: String, size: Int64)]
        private let meter: TransferMeter
        private let remoteSize: @Sendable (String) -> Int64?
        private let lock = NSLock()
        private var buffer = ""
        private var started = 0
        private var finishedBytes: Int64 = 0
        private let timer: DispatchSourceTimer
        private static let worthAsking: Int64 = 16 * 1024 * 1024

        init(files: [(path: String, size: Int64)], meter: TransferMeter, remoteSize: @escaping @Sendable (String) -> Int64?) {
            self.files = files
            self.meter = meter
            self.remoteSize = remoteSize
            timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + 2, repeating: 2)
            timer.setEventHandler { [weak self] in self?.askServer() }
            timer.resume()
        }

        func feed(_ chunk: String) {
            lock.lock()
            buffer += chunk
            while let end = buffer.firstIndex(of: "\n") {
                if buffer[..<end].hasPrefix("sftp> put ") {
                    if started > 0, started <= files.count { finishedBytes += files[started - 1].size }
                    started += 1
                }
                buffer.removeSubrange(...end)
            }
            let bytes = finishedBytes
            lock.unlock()
            meter.setCurrent(bytes)
        }

        private func askServer() {
            lock.lock()
            let index = started - 1
            let base = finishedBytes
            lock.unlock()
            guard files.indices.contains(index), files[index].size >= Self.worthAsking,
                  let arrived = remoteSize(files[index].path) else { return }
            meter.setCurrent(base + min(arrived, files[index].size))
        }

        func complete() {
            meter.setCurrent(files.reduce(0) { $0 + $1.size })
        }

        func stop() {
            timer.cancel()
        }
    }

    func remove(_ path: String, isDirectory: Bool, token: CancelToken?) throws {
        guard isDirectory else {
            try run(["rm \(try Self.quote(path))"], token: token)
            return
        }
        // sftp has no "delete folder with contents", so collect everything inside first.
        var commands: [String] = []
        func walk(_ folder: String) throws {
            if token?.isCancelled == true { throw CancelledError() }
            for entry in try rawList(folder) {
                let child = RemoteURL.join(folder, entry.name)
                if entry.isDirectory {
                    try walk(child)
                } else {
                    commands.append("rm \(try Self.quote(child))")
                }
            }
            commands.append("rmdir \(try Self.quote(folder))")
        }
        try walk(path)
        var start = 0
        while start < commands.count {
            let end = min(start + 400, commands.count)
            try run(Array(commands[start..<end]), token: token)
            start = end
        }
    }

    func rename(_ path: String, to newPath: String) throws {
        try run(["rename \(try Self.quote(path)) \(try Self.quote(newPath))"])
    }

    func makeDirectory(_ path: String) throws {
        try run(["mkdir \(try Self.quote(path))"])
    }

    func setPermissions(_ changes: [(path: String, mode: Int)], token: CancelToken?) throws {
        let commands = try changes.map { "chmod \(Permissions.octal($0.mode)) \(try Self.quote($0.path))" }
        var start = 0
        while start < commands.count {
            if token?.isCancelled == true { throw CancelledError() }
            let end = min(start + 400, commands.count)
            try run(Array(commands[start..<end]), token: token)
            start = end
        }
    }

    func disconnect() {
        stateLock.lock()
        connected = false
        stateLock.unlock()
        guard let controlPath, let destination, FileManager.default.fileExists(atPath: controlPath) else { return }
        _ = try? Subprocess.run("/usr/bin/ssh", ["-oControlPath=\(controlPath)", "-O", "exit", destination])
    }
}
