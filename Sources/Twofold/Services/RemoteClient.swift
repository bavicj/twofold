import Foundation

/// One item in a folder on a server.
struct RemoteEntry: Equatable {
    var name: String
    /// For a link: whether it points at a folder (once that is known).
    var isDirectory: Bool
    var isSymlink: Bool
    var size: Int64?
    var modified: Date?
    /// The Unix permission bits (0o644), when the server's listing shows them.
    var permissions: Int? = nil
    /// As the listing names them: a name, or a number when the server gives only that.
    var owner: String? = nil
    var group: String? = nil
}

struct RemoteError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Something only the person at the keyboard can answer while connecting.
enum AuthPrompt {
    /// The server is unknown; the text carries its key fingerprint. Answer "yes" or "no".
    case hostKey(String)
    case password(String, retry: Bool)
    case passphrase(String, retry: Bool)
    case other(String)
}

/// Returns the answer, or nil when the user cancelled.
typealias AuthHandler = @Sendable (AuthPrompt) -> String?

/// What Twofold needs from a server. Calls block, so they belong on a background thread.
protocol RemoteClient: AnyObject, Sendable {
    /// Connects if needed and returns the folder the server starts in.
    func homeDirectory() throws -> String
    func list(_ path: String) throws -> [RemoteEntry]
    /// Downloads a file or a whole folder to `local`, which must not exist yet.
    func download(_ path: String, isDirectory: Bool, to local: URL, token: CancelToken?) throws
    /// Uploads a file or a whole folder as `path`. A file replaces an existing file of that
    /// name; a folder must not exist yet. `meter`, when given, is told how many bytes have gone.
    func upload(_ local: URL, to path: String, token: CancelToken?, meter: TransferMeter?) throws
    /// Deletes for good. Folders go with everything inside them.
    func remove(_ path: String, isDirectory: Bool, token: CancelToken?) throws
    func rename(_ path: String, to newPath: String) throws
    func makeDirectory(_ path: String) throws
    /// Changes Unix permissions, one item after another; stops at the first that fails.
    func setPermissions(_ changes: [(path: String, mode: Int)], token: CancelToken?) throws
    func disconnect()
}

extension RemoteClient {
    func upload(_ local: URL, to path: String, token: CancelToken?) throws {
        try upload(local, to: path, token: token, meter: nil)
    }
}

/// Walks a file or folder on this Mac in the order an upload needs: each folder before
/// what is inside it. Links to files count as files; links to folders are left out.
enum LocalTree {
    static func walk(
        _ source: URL,
        to remote: String,
        token: CancelToken?,
        folder: (String) throws -> Void,
        file: (URL, String, Int64) throws -> Void
    ) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isFolder) else {
            throw RemoteError(message: "“\(source.lastPathComponent)” no longer exists.")
        }
        guard isFolder.boolValue else {
            try file(source, remote, size(of: source))
            return
        }
        if token?.isCancelled == true { throw CancelledError() }
        try folder(remote)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let children = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: keys)
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try child.resourceValues(forKeys: Set(keys))
            let target = RemoteURL.join(remote, child.lastPathComponent)
            if values.isSymbolicLink == true {
                var pointsAtFolder: ObjCBool = false
                if FileManager.default.fileExists(atPath: child.path, isDirectory: &pointsAtFolder), !pointsAtFolder.boolValue {
                    try file(child, target, size(of: child))
                }
            } else if values.isDirectory == true {
                try walk(child, to: target, token: token, folder: folder, file: file)
            } else {
                try file(child, target, size(of: child))
            }
        }
    }

    /// The size of a file; for a link, of the file it points at.
    private static func size(of url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }
}

/// Reads the folder listings that servers and the sftp program print.
enum ListingParser {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    private static let unixPattern = try! NSRegularExpression(
        pattern: #"^([bcdlps?-])([rwxsStT?-]{9})\S?\s+(.*?)\s(\d+)\s+(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+(\d{1,2})\s+(\d{1,2}:\d{2}|\d{4})\s(.+)$"#,
        options: [.caseInsensitive]
    )
    private static let dosPattern = try! NSRegularExpression(
        pattern: #"^(\d{2})-(\d{2})-(\d{2,4})\s+(\d{1,2}):(\d{2})\s*([AaPp][Mm])?\s+(<DIR>|\d+)\s+(.+)$"#
    )

    /// A whole `ls -l` style listing, as FTP's LIST and sftp's `ls -l` give it.
    static func list(_ text: String, now: Date = Date()) -> [RemoteEntry] {
        lines(text).compactMap { unixLine($0, now: now) ?? dosLine($0) }.filter(isRealEntry)
    }

    /// A whole MLSD listing (the machine-readable FTP listing).
    static func mlsd(_ text: String) -> [RemoteEntry] {
        lines(text).compactMap(mlsdLine).filter(isRealEntry)
    }

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { String($0) }
    }

    private static func isRealEntry(_ entry: RemoteEntry) -> Bool {
        entry.name != "." && entry.name != ".." && !entry.name.isEmpty
    }

    private static func groups(_ pattern: NSRegularExpression, _ line: String) -> [String]? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = pattern.firstMatch(in: line, range: range) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: line).map { String(line[$0]) } ?? ""
        }
    }

    /// `-rw-r--r--  1 owner group  1234 Dec 13 08:45 name`, or with a year instead of the time.
    static func unixLine(_ line: String, now: Date = Date()) -> RemoteEntry? {
        guard let all = groups(unixPattern, line) else { return nil }
        // Type letter, then what the rest of this function reads: size, month, day, time or year, name.
        let type = all[0]
        let parts = [type] + Array(all[3...])
        guard let month = months.firstIndex(of: parts[2].lowercased()),
              let day = Int(parts[3]) else { return nil }
        // Between the permissions and the size: link count, owner, group. Some servers leave the group out.
        let middle = all[2].split(separator: " ").map(String.init)
        let owner = middle.count >= 2 ? middle[1] : nil
        let group = middle.count >= 3 ? middle[2] : nil
        var name = parts[5]
        if type == "l", let arrow = name.range(of: " -> ") {
            name = String(name[..<arrow.lowerBound])
        }
        // sftp prints the whole path when asked about one; only the last part is the name.
        if let slash = name.lastIndex(of: "/") {
            name = String(name[name.index(after: slash)...])
        }

        let calendar = Calendar.current
        var components = DateComponents()
        components.month = month + 1
        components.day = day
        var modified: Date?
        if parts[4].contains(":") {
            let clock = parts[4].split(separator: ":")
            components.hour = Int(clock[0])
            components.minute = Int(clock[1])
            // No year means "within the last months": pick the latest year that is not in the future.
            let year = calendar.component(.year, from: now)
            components.year = year
            if let date = calendar.date(from: components), date > now.addingTimeInterval(86_400) {
                components.year = year - 1
            }
            modified = calendar.date(from: components)
        } else {
            components.year = Int(parts[4])
            modified = calendar.date(from: components)
        }

        return RemoteEntry(
            name: name,
            isDirectory: type == "d",
            isSymlink: type == "l",
            size: type == "d" ? nil : Int64(parts[1]),
            modified: modified,
            permissions: Permissions.mode(fromListing: all[1]),
            owner: owner,
            group: group
        )
    }

    /// `12-13-26  08:45AM  <DIR>  name`, the listing style of Windows servers.
    static func dosLine(_ line: String) -> RemoteEntry? {
        guard let parts = groups(dosPattern, line),
              let month = Int(parts[0]), let day = Int(parts[1]), var year = Int(parts[2]),
              var hour = Int(parts[3]), let minute = Int(parts[4]) else { return nil }
        if year < 100 { year += year < 70 ? 2000 : 1900 }
        let half = parts[5].lowercased()
        if half == "pm", hour < 12 { hour += 12 }
        if half == "am", hour == 12 { hour = 0 }
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        let isDirectory = parts[6] == "<DIR>"
        return RemoteEntry(
            name: parts[7],
            isDirectory: isDirectory,
            isSymlink: false,
            size: isDirectory ? nil : Int64(parts[6]),
            modified: Calendar.current.date(from: components)
        )
    }

    /// `type=file;size=1234;modify=20261213074500; name`
    static func mlsdLine(_ line: String) -> RemoteEntry? {
        guard let space = line.firstIndex(of: " ") else { return nil }
        let name = String(line[line.index(after: space)...])
        var facts: [String: String] = [:]
        for fact in line[..<space].split(separator: ";") {
            guard let equals = fact.firstIndex(of: "=") else { continue }
            facts[fact[..<equals].lowercased()] = String(fact[fact.index(after: equals)...])
        }
        let type = (facts["type"] ?? "file").lowercased()
        if type == "cdir" || type == "pdir" { return nil }
        let isDirectory = type == "dir"
        let isSymlink = type.contains("link")

        var modified: Date?
        if let stamp = facts["modify"], stamp.count >= 14 {
            let digits = Array(stamp.prefix(14))
            func number(_ from: Int, _ length: Int) -> Int? { Int(String(digits[from..<from + length])) }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            modified = calendar.date(from: DateComponents(
                year: number(0, 4), month: number(4, 2), day: number(6, 2),
                hour: number(8, 2), minute: number(10, 2), second: number(12, 2)
            ))
        }
        return RemoteEntry(
            name: name,
            isDirectory: isDirectory,
            isSymlink: isSymlink,
            size: isDirectory ? nil : facts["size"].flatMap { Int64($0) },
            modified: modified,
            permissions: facts["unix.mode"].flatMap { Int($0, radix: 8) }.map { $0 & 0o7777 },
            owner: facts["unix.owner"] ?? facts["unix.uid"],
            group: facts["unix.group"] ?? facts["unix.gid"]
        )
    }
}
