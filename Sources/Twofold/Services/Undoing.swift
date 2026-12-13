import Foundation

/// A finished action that ⌘Z can take back.
struct UndoRecord {
    enum Kind {
        case rename, move, copy, trash
    }

    let kind: Kind
    /// In the order they happened. `now` is where an item is after the action, `was` where it was
    /// before. For a copy `now` is the copy; its original was never touched.
    var steps: [(now: URL, was: URL)]

    /// "Move of 3 Items", as it follows "Undo" in the menu.
    var title: String {
        let count = steps.count == 1 ? "" : " of \(steps.count) Items"
        switch kind {
        case .rename: return "Rename" + count
        case .move: return "Move" + count
        case .copy: return "Copy" + count
        case .trash: return "Move to Trash" + count
        }
    }
}

/// Takes actions back. Everything here blocks, so call it from a background thread.
enum Undoing {
    /// Puts one item back where it was, under the name it had there. Nothing is overwritten:
    /// when something else has taken the old place since, this throws and leaves the item alone.
    static func putBack(_ now: URL, to was: URL, token: CancelToken? = nil) throws {
        let fileManager = FileManager.default
        let name = was.lastPathComponent
        let folder = was.parentLocation

        // Is the item still where the action left it, and is its old place still free?
        var taken: [String: Bool] = [:]
        if folder.isRemote {
            taken = try Transfers.remoteNames(in: folder)
            if taken[name] != nil { throw occupied(name) }
        } else if exists(was) {
            throw occupied(name)
        }
        if !now.isRemote, !exists(now) {
            throw OperationError(message: "It is no longer where it was put.")
        }

        if !now.isRemote, !was.isRemote {
            try fileManager.moveItem(at: now, to: was)
            return
        }
        if now.isRemote, was.isRemote, now.connectionID == was.connectionID {
            try Remotes.shared.client(for: now).rename(now.remotePath, to: was.remotePath)
            return
        }
        // Between this Mac and a server, or two servers: carry it over, then give it its old name back.
        guard let arrived = try Transfers.perform(
            .move, source: now, into: folder, policy: .keepBoth, taken: taken, token: token
        ) else { return }
        guard arrived != name else { return }
        if folder.isRemote {
            try Remotes.shared.client(for: folder).rename(
                RemoteURL.join(folder.remotePath, arrived), to: RemoteURL.join(folder.remotePath, name)
            )
        } else {
            try fileManager.moveItem(at: folder.appendingPathComponent(arrived), to: folder.appendingPathComponent(name))
        }
    }

    /// True for anything at that path, a link with a missing target included.
    private static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    private static func occupied(_ name: String) -> OperationError {
        OperationError(message: "Something else named “\(name)” is in its old place now.")
    }
}
