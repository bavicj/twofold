import Foundation

/// Unix file permissions: reading them from listings, showing them, and changing them
/// on this Mac and on servers.
enum Permissions {
    /// The nine everyday bits, row by row as `ls` shows them: owner, group, everyone else.
    static let bits: [[Int]] = [
        [0o400, 0o200, 0o100],
        [0o040, 0o020, 0o010],
        [0o004, 0o002, 0o001],
    ]

    /// "rwxr-xr-x" as a listing shows it (after the type letter) → 0o755. Nil when it is not nine such letters.
    static func mode(fromListing text: String) -> Int? {
        let letters = Array(text)
        guard letters.count == 9 else { return nil }
        var mode = 0
        let all = bits.flatMap { $0 }
        for (index, letter) in letters.enumerated() {
            let isExecutePlace = index % 3 == 2
            switch letter {
            case "r" where index % 3 == 0, "w" where index % 3 == 1, "x" where isExecutePlace:
                mode |= all[index]
            case "s" where isExecutePlace && index < 8, "t" where index == 8:
                mode |= all[index] | special(at: index)
            case "S" where isExecutePlace && index < 8, "T" where index == 8:
                mode |= special(at: index)
            case "-":
                break
            default:
                return nil
            }
        }
        return mode
    }

    /// Set-user-ID, set-group-ID and the sticky bit sit in the execute places of a listing.
    private static func special(at index: Int) -> Int {
        index == 2 ? 0o4000 : (index == 5 ? 0o2000 : 0o1000)
    }

    /// 0o755 → "rwxr-xr-x"
    static func text(_ mode: Int) -> String {
        var result = ""
        let all = bits.flatMap { $0 }
        for index in 0..<9 {
            let on = mode & all[index] != 0
            if index % 3 == 2 {
                let extra = mode & special(at: index) != 0
                let letter: Character = index == 8 ? "t" : "s"
                result.append(extra ? (on ? letter : Character(letter.uppercased())) : (on ? "x" : "-"))
            } else {
                result.append(on ? (index % 3 == 0 ? "r" : "w") : "-")
            }
        }
        return result
    }

    /// 0o755 → "755"; four digits only when a special bit is set.
    static func octal(_ mode: Int) -> String {
        let value = mode & 0o7777
        let digits = String(value, radix: 8)
        return String(repeating: "0", count: max(0, 3 - digits.count)) + digits
    }

    /// "755", "0644", "4755" → the mode. Nil for anything else.
    static func parseOctal(_ text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard (3...4).contains(text.count), text.allSatisfy({ ("0"..."7").contains($0) }) else { return nil }
        return Int(text, radix: 8)
    }

    /// What an item inside a folder gets when the folder's permissions are applied to everything in it.
    /// Folders take them as they are. Files take them without "execute", unless the file can already
    /// be run by someone: otherwise every document would turn into a program.
    static func forEnclosed(_ mode: Int, isDirectory: Bool, current: Int?) -> Int {
        if isDirectory { return mode }
        let wasExecutable = (current ?? 0) & 0o111 != 0
        return wasExecutable ? mode & 0o777 : mode & 0o666
    }

    // MARK: Changing

    /// Changes the permissions of an item on this Mac or on a server. With `recursive`,
    /// everything inside a folder follows, by the rule of `forEnclosed`. Links are left alone. Blocks.
    static func apply(_ mode: Int, to url: URL, recursive: Bool, token: CancelToken? = nil) throws {
        if url.isRemote {
            let client = try Remotes.shared.client(for: url)
            var changes = [(path: url.remotePath, mode: mode)]
            if recursive, url.hasDirectoryPath {
                try collect(in: url.remotePath, mode: mode, client: client, token: token, into: &changes)
            }
            try client.setPermissions(changes, token: token)
            return
        }

        let fileManager = FileManager.default
        func set(_ value: Int, _ path: String) throws {
            try fileManager.setAttributes([.posixPermissions: NSNumber(value: value)], ofItemAtPath: path)
        }
        var failures: [String] = []
        let isLink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
        if recursive, !isLink, url.hasDirectoryPath || isFolder(url) {
            // Inside first: taking "read" away from a folder would hide what is in it.
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
            if let walker = fileManager.enumerator(at: url, includingPropertiesForKeys: keys, options: []) {
                for case let item as URL in walker {
                    if token?.isCancelled == true { throw CancelledError() }
                    let values = try? item.resourceValues(forKeys: Set(keys))
                    if values?.isSymbolicLink == true { continue }
                    let current = (try? fileManager.attributesOfItem(atPath: item.path)[.posixPermissions] as? NSNumber)?.intValue
                    let value = forEnclosed(mode, isDirectory: values?.isDirectory == true, current: current)
                    do { try set(value, item.path) } catch { failures.append(item.lastPathComponent) }
                }
            }
        }
        try set(mode, url.path)
        if !failures.isEmpty {
            let sample = failures.prefix(3).joined(separator: ", ")
            throw OperationError(message: "\(failures.count) items inside could not be changed (\(sample)\(failures.count > 3 ? ", …" : "")).")
        }
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Everything inside a folder on a server, each with the permissions it should get.
    private static func collect(
        in folder: String, mode: Int, client: RemoteClient, token: CancelToken?,
        into changes: inout [(path: String, mode: Int)]
    ) throws {
        if token?.isCancelled == true { throw CancelledError() }
        for entry in try client.list(folder) where !entry.isSymlink {
            let path = RemoteURL.join(folder, entry.name)
            changes.append((path, forEnclosed(mode, isDirectory: entry.isDirectory, current: entry.permissions)))
            if entry.isDirectory {
                try collect(in: path, mode: mode, client: client, token: token, into: &changes)
            }
        }
    }
}
