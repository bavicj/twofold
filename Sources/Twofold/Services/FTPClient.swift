import Foundation

/// FTP (plain or with TLS) through the `curl` program that ships with macOS.
/// Every call is one curl run; the settings, including the password, go to curl
/// on its standard input, so they never show up in the list of running programs.
final class FTPClient: RemoteClient, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let user: String
    private let useTLS: Bool
    private let handler: AuthHandler?

    private enum ListMode { case mlsd, listAll, list }

    private let lock = NSLock()
    private let passwordLock = NSLock()
    private var password: String?
    private var listMode = ListMode.mlsd

    init(host: String, port: Int, user: String, useTLS: Bool, handler: AuthHandler?) {
        self.host = host
        self.port = port
        self.user = user
        self.useTLS = useTLS
        self.handler = handler
    }

    // MARK: Running curl

    private struct CurlError: Error {
        let code: Int32
        let message: String
    }

    /// A value in curl's settings format: in double quotes, with quotes and backslashes escaped.
    private static func quote(_ value: String) throws -> String {
        if value.contains(where: { $0.isNewline }) {
            throw RemoteError(message: "Names with line breaks are not supported.")
        }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// The address of a path on the server. The doubled slash makes the path absolute.
    private func url(_ path: String, directory: Bool) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let parts = path.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0)
        }
        let server = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        var text = "ftp://\(server):\(port)//" + parts.joined(separator: "/")
        if directory, !parts.isEmpty { text += "/" }
        return text
    }

    private func currentPassword(retry: Bool) throws -> String {
        // One question at a time, so two panes loading at once do not both ask.
        passwordLock.lock()
        defer { passwordLock.unlock() }
        lock.lock()
        let known = password
        lock.unlock()
        if let known, !retry { return known }
        guard let answer = handler?(.password("Password for “\(user)” on \(host)", retry: retry)) else {
            throw RemoteError(message: "No password was given.")
        }
        lock.lock()
        password = answer
        lock.unlock()
        return answer
    }

    /// Runs curl with the given settings lines. Asks again when the server refuses the password.
    @discardableResult
    private func curl(
        _ settings: [String], token: CancelToken? = nil, progress: UploadProgress? = nil
    ) throws -> Subprocess.Output {
        var attempt = 0
        while true {
            // "globoff": brackets and braces in names are just characters, not patterns.
            // Without "silent" curl reports its progress, which is how uploads are followed.
            var lines = ["globoff", "connect-timeout = 15"]
            if progress == nil { lines += ["silent", "show-error"] }
            if useTLS { lines.append("ssl-reqd") }
            if !user.isEmpty {
                let secret = try currentPassword(retry: attempt > 0)
                lines.append("user = \(try Self.quote(user + ":" + secret))")
            }
            lines += settings
            var onStdout: (@Sendable (String) -> Void)?
            var onStderr: (@Sendable (String) -> Void)?
            if let progress {
                onStdout = { progress.stdout($0) }
                onStderr = { progress.stderr($0) }
            }
            let output = try Subprocess.run(
                "/usr/bin/curl",
                progress == nil ? ["--config", "-"] : ["--config", "-", "--write-out", UploadProgress.marker + "\\n"],
                input: lines.joined(separator: "\n") + "\n",
                token: token,
                onStdout: onStdout,
                onStderr: onStderr
            )
            if output.status == 0 { return output }
            if output.status == 67, !user.isEmpty, handler != nil, attempt < 2 {
                attempt += 1
                continue
            }
            throw CurlError(code: output.status, message: output.stderr)
        }
    }

    /// Like `curl`, with the failure turned into a message for the user.
    @discardableResult
    private func perform(
        _ settings: [String], token: CancelToken? = nil, progress: UploadProgress? = nil
    ) throws -> Subprocess.Output {
        do {
            return try curl(settings, token: token, progress: progress)
        } catch let error as CurlError {
            throw RemoteError(message: describe(error))
        }
    }

    private func describe(_ error: CurlError) -> String {
        switch error.code {
        case 6: return "The server “\(host)” could not be found."
        case 7: return "Could not connect to \(host) on port \(port)."
        case 28: return "The server took too long to answer."
        case 67: return "The server did not accept the user name or password."
        case 9: return "The folder does not exist on the server, or it cannot be opened."
        case 78: return "The file does not exist on the server."
        default:
            // "curl: (19) RETR response: 550" → "RETR response: 550"
            // Only curl's own verdict counts; progress figures may share the output.
            let lines = error.message.split(whereSeparator: \.isNewline).compactMap { line -> String? in
                guard let start = line.range(of: "curl: ("),
                      let close = line[start.upperBound...].firstIndex(of: ")") else { return nil }
                return line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            }
            return lines.last ?? "The transfer failed (code \(error.code))."
        }
    }

    /// Runs settings in groups, so one curl run never gets an endless list.
    private func performInChunks(_ items: [[String]], common: [String], size: Int, token: CancelToken?) throws {
        var start = 0
        while start < items.count {
            if token?.isCancelled == true { throw CancelledError() }
            let end = min(start + size, items.count)
            try perform(common + items[start..<end].flatMap { $0 }, token: token)
            start = end
        }
    }

    /// Runs FTP commands such as "MKD /folder" on the server.
    private func commands(_ list: [String], token: CancelToken? = nil) throws {
        let quotes = try list.map { ["quote = \(try Self.quote($0))"] }
        try performInChunks(quotes, common: ["head", "url = \(try Self.quote(url("/", directory: true)))"], size: 100, token: token)
    }

    // MARK: RemoteClient

    func homeDirectory() throws -> String {
        // A plain address (no doubled slash) stays in the folder the server starts in; curl
        // asks the server for that folder's name and "verbose" shows the reply: 257 "/home/me".
        let server = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let output = try perform(["verbose", "head", "url = \(try Self.quote("ftp://\(server):\(port)/"))"])
        for line in output.stderr.split(whereSeparator: \.isNewline) where line.hasPrefix("< 257 \"") {
            let rest = line.dropFirst("< 257 \"".count)
            if let end = rest.lastIndex(of: "\"") {
                let path = rest[..<end].replacingOccurrences(of: "\"\"", with: "\"")
                if path.hasPrefix("/") { return path }
            }
        }
        return "/"
    }

    func list(_ path: String) throws -> [RemoteEntry] {
        var entries = try rawList(path)
        // A link may point at a folder; ask the server for the first few.
        for index in entries.indices.filter({ entries[$0].isSymlink }).prefix(8) {
            let target = url(RemoteURL.join(path, entries[index].name), directory: true)
            if (try? curl(["head", "url = \(try Self.quote(target))"])) != nil {
                entries[index].isDirectory = true
                entries[index].size = nil
            }
        }
        return entries
    }

    /// The folder's entries as they are, links not followed.
    private func rawList(_ path: String) throws -> [RemoteEntry] {
        let address = "url = \(try Self.quote(url(path, directory: true)))"
        lock.lock()
        let mode = listMode
        lock.unlock()

        if mode == .mlsd {
            do {
                return ListingParser.mlsd(try curl(["request = \"MLSD\"", address]).stdout)
            } catch let error as CurlError {
                // Login, network and "no such folder" problems are real; anything else
                // most likely means this server does not know the MLSD command.
                if [6, 7, 9, 28, 35, 60, 67].contains(error.code) {
                    throw RemoteError(message: describe(error))
                }
            }
        }
        if mode != .list {
            if let output = try? curl(["request = \"LIST -a\"", address]) {
                let entries = ListingParser.list(output.stdout)
                if !entries.isEmpty {
                    setListMode(.listAll)
                    return entries
                }
            }
        }
        let entries = ListingParser.list(try perform([address]).stdout)
        if mode == .mlsd { setListMode(entries.isEmpty ? .listAll : .list) }
        return entries
    }

    private func setListMode(_ mode: ListMode) {
        lock.lock()
        listMode = mode
        lock.unlock()
    }

    func download(_ path: String, isDirectory: Bool, to local: URL, token: CancelToken?) throws {
        var files: [[String]] = []
        func add(_ remote: String, _ target: URL) throws {
            files.append([
                "url = \(try Self.quote(url(remote, directory: false)))",
                "output = \(try Self.quote(target.path))",
            ])
        }
        if isDirectory {
            // Walk the folder on the server, make the same folders here, then fetch the files.
            func walk(_ remote: String, _ target: URL) throws {
                if token?.isCancelled == true { throw CancelledError() }
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                for entry in try rawList(remote) where !entry.isSymlink {
                    let child = RemoteURL.join(remote, entry.name)
                    if entry.isDirectory {
                        try walk(child, target.appendingPathComponent(entry.name))
                    } else {
                        try add(child, target.appendingPathComponent(entry.name))
                    }
                }
            }
            try walk(path, local)
        } else {
            try add(path, local)
        }
        try performInChunks(files, common: ["fail-early", "remote-time"], size: 40, token: token)
    }

    func upload(_ local: URL, to path: String, token: CancelToken?, meter: TransferMeter?) throws {
        var folders: [String] = []
        var files: [[String]] = []
        var sizes: [Int64] = []
        try LocalTree.walk(local, to: path, token: token) { folder in
            folders.append("MKD \(folder)")
        } file: { source, remote, size in
            files.append([
                "upload-file = \(try Self.quote(source.path))",
                "url = \(try Self.quote(url(remote, directory: false)))",
            ])
            sizes.append(size)
        }
        if !folders.isEmpty { try commands(folders, token: token) }
        guard let meter else {
            try performInChunks(files, common: ["fail-early"], size: 40, token: token)
            return
        }
        var start = 0
        var sent: Int64 = 0
        while start < files.count {
            if token?.isCancelled == true { throw CancelledError() }
            let end = min(start + 40, files.count)
            let progress = UploadProgress(sizes: Array(sizes[start..<end]), base: sent, meter: meter)
            try perform(["fail-early"] + files[start..<end].flatMap { $0 }, token: token, progress: progress)
            sent += sizes[start..<end].reduce(0, +)
            meter.setCurrent(sent)
            start = end
        }
    }

    /// Follows one curl run that uploads several files in a row. curl prints a marker after
    /// each finished file and, about once a second, a line of figures for the file under way.
    private final class UploadProgress: @unchecked Sendable {
        static let marker = "##twofold-done##"

        private let sizes: [Int64]
        private let base: Int64
        private let meter: TransferMeter
        private let lock = NSLock()
        private var completed = 0
        private var pending = ""

        init(sizes: [Int64], base: Int64, meter: TransferMeter) {
            self.sizes = sizes
            self.base = base
            self.meter = meter
        }

        func stdout(_ chunk: String) {
            let count = chunk.components(separatedBy: Self.marker).count - 1
            guard count > 0 else { return }
            lock.lock()
            completed += count
            lock.unlock()
            report(partial: 0)
        }

        func stderr(_ chunk: String) {
            lock.lock()
            pending += chunk
            var lines = pending.split(omittingEmptySubsequences: false) { $0 == "\r" || $0 == "\n" }
            pending = String(lines.removeLast())
            lock.unlock()
            for line in lines {
                if let sent = CurlMeter.uploaded(in: line) { report(partial: sent) }
            }
        }

        private func report(partial: Int64) {
            lock.lock()
            let done = min(completed, sizes.count)
            let finished = sizes[..<done].reduce(0, +)
            let current = done < sizes.count ? min(partial, sizes[done]) : 0
            lock.unlock()
            meter.setCurrent(base + finished + current)
        }

    }

    func remove(_ path: String, isDirectory: Bool, token: CancelToken?) throws {
        guard isDirectory else {
            try commands(["DELE \(path)"], token: token)
            return
        }
        var list: [String] = []
        func walk(_ folder: String) throws {
            if token?.isCancelled == true { throw CancelledError() }
            for entry in try rawList(folder) {
                let child = RemoteURL.join(folder, entry.name)
                if entry.isDirectory {
                    try walk(child)
                } else {
                    list.append("DELE \(child)")
                }
            }
            list.append("RMD \(folder)")
        }
        try walk(path)
        try commands(list, token: token)
    }

    func rename(_ path: String, to newPath: String) throws {
        try commands(["RNFR \(path)", "RNTO \(newPath)"])
    }

    func makeDirectory(_ path: String) throws {
        try commands(["MKD \(path)"])
    }

    /// FTP itself knows no permissions; most Unix servers take them through "SITE CHMOD".
    func setPermissions(_ changes: [(path: String, mode: Int)], token: CancelToken?) throws {
        do {
            try commands(changes.map { "SITE CHMOD \(Permissions.octal($0.mode)) \($0.path)" }, token: token)
        } catch let error as RemoteError {
            throw RemoteError(message: "This server did not accept the change. Not every FTP server lets permissions be set.\n\(error.message)")
        }
    }

    func disconnect() {
        lock.lock()
        password = nil
        lock.unlock()
    }
}

enum CurlMeter {
    /// The "Xferd" column of curl's progress line: bytes sent so far, as "512", "64.0k", "1.2M", …
    static func uploaded(in line: Substring) -> Int64? {
        let columns = line.split(separator: " ")
        guard columns.count >= 12, Int(columns[0]) != nil else { return nil }
        var text = columns[5]
        var factor = 1.0
        if let unit = text.last, let power = ["k": 1, "M": 2, "G": 3, "T": 4, "P": 5][unit] {
            factor = pow(1024, Double(power))
            text = text.dropLast()
        }
        return Double(text).map { Int64($0 * factor) }
    }
}
