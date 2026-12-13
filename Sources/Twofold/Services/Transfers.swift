import Foundation

/// Copies and moves between any two places: this Mac and folders on servers.
/// Everything here blocks, so call it from a background thread.
enum Transfers {
    /// The names already in a folder on a server, each with whether it is a real folder.
    /// Empty for a local folder, where the file system is asked directly instead.
    static func remoteNames(in directory: URL) throws -> [String: Bool] {
        guard directory.isRemote else { return [:] }
        let entries = try Remotes.shared.client(for: directory).list(directory.remotePath)
        return Dictionary(
            entries.map { ($0.name, $0.isDirectory && !$0.isSymlink) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// Whether `source` would land on an existing item in `directory`.
    static func hasConflict(_ source: URL, in directory: URL, taken: [String: Bool]) -> Bool {
        if FileOps.sameFolder(source.parentLocation, directory) { return false }
        if directory.isRemote { return taken[source.lastPathComponent] != nil }
        return FileManager.default.fileExists(atPath: directory.appendingPathComponent(source.lastPathComponent).path)
    }

    /// "report.pdf" → "report 2.pdf", "report 3.pdf", … until the name is free.
    static func uniqueName(_ name: String, taken: Set<String>) -> String {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var number = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            if !taken.contains(candidate) { return candidate }
            number += 1
        }
    }

    /// Copies or moves one item into `directory`. Returns the name it got there,
    /// or nil when nothing was put there (skipped, or already in place).
    @discardableResult
    static func perform(
        _ kind: OperationKind,
        source: URL,
        into directory: URL,
        policy: ConflictPolicy,
        taken: [String: Bool] = [:],
        token: CancelToken? = nil,
        meter: TransferMeter? = nil
    ) throws -> String? {
        // Whatever happens, the next item starts counting from where this one stopped.
        defer { meter?.finishPart() }
        if !source.isRemote, !directory.isRemote {
            return try FileOps.perform(kind, source: source, into: directory, policy: policy, meter: meter)?.lastPathComponent
        }
        if FileOps.isInside(directory, ancestor: source) {
            throw OperationError(message: "A folder cannot be copied or moved into itself.")
        }
        return directory.isRemote
            ? try send(kind, source: source, into: directory, policy: policy, taken: taken, token: token, meter: meter)
            : try fetch(kind, source: source, into: directory, policy: policy, token: token, meter: meter)
    }

    /// How many bytes a transfer will move, when that can be known without asking a server
    /// about every folder: nil as soon as a folder on a server, or a file of unknown size, is involved.
    static func totalBytes(_ sources: [URL], into directory: URL, knownSizes: [URL: Int64]) -> Int64? {
        var total: Int64 = 0
        for source in sources {
            if source.isRemote {
                guard !directory.isRemote, !source.hasDirectoryPath, let size = knownSizes[source] else { return nil }
                total += size
            } else {
                total += SizeProbe.size(of: source)
            }
        }
        return total
    }

    /// Downloads while weighing what has arrived, since the programs doing it do not report it.
    static func download(
        _ source: URL, to local: URL, client: RemoteClient, token: CancelToken?, meter: TransferMeter?
    ) throws {
        try SizeProbe.poll(meter, sample: { SizeProbe.size(of: local) }) {
            try client.download(source.remotePath, isDirectory: source.hasDirectoryPath, to: local, token: token)
        }
    }

    /// Server → this Mac.
    private static func fetch(
        _ kind: OperationKind, source: URL, into directory: URL, policy: ConflictPolicy,
        token: CancelToken?, meter: TransferMeter?
    ) throws -> String? {
        let fileManager = FileManager.default
        let client = try Remotes.shared.client(for: source)
        var target = directory.appendingPathComponent(source.lastPathComponent)
        if fileManager.fileExists(atPath: target.path) {
            switch policy {
            case .skip: return nil
            case .keepBoth: target = FileOps.uniqueURL(for: target)
            case .replace: try fileManager.trashItem(at: target, resultingItemURL: nil)
            }
        }
        try download(source, to: target, client: client, token: token, meter: meter)
        if kind == .move {
            try client.remove(source.remotePath, isDirectory: source.hasDirectoryPath, token: token)
        }
        return target.lastPathComponent
    }

    /// This Mac or a server → a server.
    private static func send(
        _ kind: OperationKind, source: URL, into directory: URL, policy: ConflictPolicy,
        taken: [String: Bool], token: CancelToken?, meter: TransferMeter?
    ) throws -> String? {
        let client = try Remotes.shared.client(for: directory)
        let folder = directory.remotePath
        var name = source.lastPathComponent

        if FileOps.sameFolder(source.parentLocation, directory) {
            // Same folder: moving is a no-op, copying makes a duplicate.
            guard kind == .copy else { return nil }
            name = uniqueName(name, taken: Set(taken.keys))
        } else if let existingIsFolder = taken[name] {
            switch policy {
            case .skip: return nil
            case .keepBoth: name = uniqueName(name, taken: Set(taken.keys))
            case .replace: try client.remove(RemoteURL.join(folder, name), isDirectory: existingIsFolder, token: token)
            }
        }
        let target = RemoteURL.join(folder, name)

        guard source.isRemote else {
            try client.upload(source, to: target, token: token, meter: meter)
            if kind == .move {
                try FileManager.default.trashItem(at: source, resultingItemURL: nil)
            }
            return name
        }

        let origin = try Remotes.shared.client(for: source)
        if kind == .move, source.connectionID == directory.connectionID {
            try client.rename(source.remotePath, to: target)
            return name
        }
        // Servers cannot copy by themselves: fetch the item to this Mac, then send it on.
        let holding = FileManager.default.temporaryDirectory
            .appendingPathComponent("Twofold-transfer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: holding, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: holding) }
        let local = holding.appendingPathComponent(source.lastPathComponent)
        try download(source, to: local, client: origin, token: token, meter: meter)
        meter?.finishPart()
        try client.upload(local, to: target, token: token, meter: meter)
        if kind == .move {
            try origin.remove(source.remotePath, isDirectory: source.hasDirectoryPath, token: token)
        }
        return name
    }

    /// Deletes an item on a server for good.
    static func delete(_ url: URL, token: CancelToken? = nil) throws {
        try Remotes.shared.client(for: url).remove(url.remotePath, isDirectory: url.hasDirectoryPath, token: token)
    }
}
