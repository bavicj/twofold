import Foundation

/// How one name differs between the left and the right folder.
enum Difference: Equatable {
    case onlyLeft, onlyRight
    /// Both sides have the file, the contents differ, and this side was changed last.
    case leftNewer, rightNewer
    /// The contents differ but the dates do not say which side is newer.
    case differs
    /// A file on one side and a folder on the other.
    case mismatch
}

/// One difference found by comparing two folders. Items that are the same are not listed.
struct ComparedItem: Identifiable, Hashable {
    /// The path below both folders, such as "css/site.css".
    let path: String
    let isDirectory: Bool
    let difference: Difference
    var leftSize: Int64?
    var rightSize: Int64?
    var leftModified: Date?
    var rightModified: Date?

    var id: String { path }
}

enum SyncDirection: String, CaseIterable, Identifiable {
    case toRight, toLeft, bothWays

    var id: String { rawValue }
}

/// Compares two folders, on this Mac or on servers, through all the subfolders they share.
/// Everything here blocks, so call it from a background thread.
enum FolderCompare {
    /// What the comparison needs to know about one item.
    struct Node: Equatable {
        var name: String
        var isDirectory: Bool
        var size: Int64?
        var modified: Date?
    }

    /// The items of one folder. Links are left out: what they point at may not exist on the other side.
    static func nodes(in folder: URL, includeHidden: Bool) throws -> [Node] {
        var result: [Node] = []
        if folder.isRemote {
            for entry in try Remotes.shared.client(for: folder).list(folder.remotePath) where !entry.isSymlink {
                result.append(Node(
                    name: entry.name, isDirectory: entry.isDirectory,
                    size: entry.isDirectory ? nil : entry.size, modified: entry.modified
                ))
            }
        } else {
            let keys: [URLResourceKey] = [
                .nameKey, .isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey,
            ]
            for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) {
                let values = try url.resourceValues(forKeys: Set(keys))
                if values.isSymbolicLink == true { continue }
                if !includeHidden, values.isHidden == true { continue }
                let isDirectory = values.isDirectory ?? false
                result.append(Node(
                    name: values.name ?? url.lastPathComponent, isDirectory: isDirectory,
                    size: isDirectory ? nil : values.fileSize.map(Int64.init), modified: values.contentModificationDate
                ))
            }
        }
        return includeHidden ? result : result.filter { !$0.name.hasPrefix(".") }
    }

    /// Whether two files of the same name differ, and if so which one is newer. Nil means the same.
    ///
    /// Sizes decide. Dates are only trusted to tell a change when both folders are on this Mac:
    /// a server stamps a file with the time it was uploaded and lists old files by the day only,
    /// so there every copied file would look changed.
    static func judge(_ left: Node, _ right: Node, datesMatter: Bool) -> Difference? {
        let sameSize = left.size != nil && left.size == right.size
        var gap: TimeInterval = 0
        if let a = left.modified, let b = right.modified { gap = a.timeIntervalSince(b) }
        if sameSize, !datesMatter || abs(gap) <= 2 { return nil }
        if !datesMatter {
            // A server lists recent files by the minute and files older than about half a year
            // by the day only; a smaller gap does not say which side is newer.
            let longAgo = Date().addingTimeInterval(-150 * 86400)
            let byDayOnly = [left.modified, right.modified].contains { ($0 ?? .distantPast) < longAgo }
            if abs(gap) < (byDayOnly ? 86400 : 60) { return .differs }
        }
        if gap == 0 { return .differs }
        return gap > 0 ? .leftNewer : .rightNewer
    }

    /// Lists every difference between two folders, sorted by path.
    /// `progress` is told which subfolder is being read.
    static func compare(
        left: URL, right: URL, includeHidden: Bool,
        token: CancelToken? = nil,
        progress: (@Sendable (String) -> Void)? = nil
    ) throws -> [ComparedItem] {
        var found: [ComparedItem] = []
        let datesMatter = !left.isRemote && !right.isRemote
        try walk("", left: left, right: right, includeHidden: includeHidden, datesMatter: datesMatter,
                 token: token, progress: progress, into: &found)
        return found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private static func walk(
        _ prefix: String, left: URL, right: URL, includeHidden: Bool, datesMatter: Bool,
        token: CancelToken?, progress: (@Sendable (String) -> Void)?, into found: inout [ComparedItem]
    ) throws {
        if token?.isCancelled == true { throw CancelledError() }
        progress?(prefix)
        let leftNodes = Dictionary(
            try nodes(in: left, includeHidden: includeHidden).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a }
        )
        let rightNodes = Dictionary(
            try nodes(in: right, includeHidden: includeHidden).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a }
        )
        for name in Set(leftNodes.keys).union(rightNodes.keys).sorted() {
            let path = prefix.isEmpty ? name : prefix + "/" + name
            let a = leftNodes[name], b = rightNodes[name]
            func item(_ difference: Difference) -> ComparedItem {
                ComparedItem(
                    path: path, isDirectory: (a ?? b)?.isDirectory ?? false, difference: difference,
                    leftSize: a?.size, rightSize: b?.size, leftModified: a?.modified, rightModified: b?.modified
                )
            }
            switch (a, b) {
            case (.some, nil): found.append(item(.onlyLeft))
            case (nil, .some): found.append(item(.onlyRight))
            case let (.some(a), .some(b)):
                if a.isDirectory != b.isDirectory {
                    found.append(item(.mismatch))
                } else if a.isDirectory {
                    try walk(
                        path, left: left.child(name, isDirectory: true), right: right.child(name, isDirectory: true),
                        includeHidden: includeHidden, datesMatter: datesMatter,
                        token: token, progress: progress, into: &found
                    )
                } else if let difference = judge(a, b, datesMatter: datesMatter) {
                    found.append(item(difference))
                }
            case (nil, nil): break
            }
        }
    }

    /// Which way an item is copied under a direction: true means left → right, nil means it is left alone.
    /// Nothing is ever deleted, and a newer file is never overwritten by an older one.
    static func copiesToRight(_ item: ComparedItem, direction: SyncDirection) -> Bool? {
        switch (item.difference, direction) {
        case (.mismatch, _): return nil
        case (.onlyLeft, .toRight), (.onlyLeft, .bothWays): return true
        case (.leftNewer, .toRight), (.leftNewer, .bothWays): return true
        case (.onlyRight, .toLeft), (.onlyRight, .bothWays): return false
        case (.rightNewer, .toLeft), (.rightNewer, .bothWays): return false
        case (.differs, .toRight): return true
        case (.differs, .toLeft): return false
        default: return nil
        }
    }

    /// The address of a compared item below one of the two folders.
    static func place(_ path: String, in root: URL, isDirectory: Bool) -> URL {
        let parts = path.split(separator: "/").map(String.init)
        var url = root
        for (index, part) in parts.enumerated() {
            url = url.child(part, isDirectory: index < parts.count - 1 || isDirectory)
        }
        return url
    }

    /// Copies one item to the other side, replacing what is there.
    /// On this Mac the replaced file goes to the Trash; on a server it is overwritten.
    static func copy(
        _ item: ComparedItem, toRight: Bool, left: URL, right: URL, token: CancelToken?, meter: TransferMeter?
    ) throws {
        let source = place(item.path, in: toRight ? left : right, isDirectory: item.isDirectory)
        let target = place(item.path, in: toRight ? right : left, isDirectory: item.isDirectory)
        let existsThere = item.difference != .onlyLeft && item.difference != .onlyRight
        try Transfers.perform(
            .copy, source: source, into: target.parentLocation, policy: .replace,
            taken: existsThere ? [source.lastPathComponent: false] : [:],
            token: token, meter: meter
        )
    }
}
