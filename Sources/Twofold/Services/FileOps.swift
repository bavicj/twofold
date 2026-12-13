import Foundation
import Observation

enum OperationKind {
    case copy, move
}

/// What to do when the destination already holds an item with the same name.
enum ConflictPolicy {
    case keepBoth, replace, skip
}

struct OperationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum FileOps {
    /// Copies or moves one item into `directory`.
    /// `replace` moves the existing item to the Trash first, so nothing is lost for good.
    static func perform(_ kind: OperationKind, source: URL, into directory: URL, policy: ConflictPolicy) throws {
        let fileManager = FileManager.default
        let source = source.standardizedFileURL
        let directory = directory.standardizedFileURL
        var target = directory.appendingPathComponent(source.lastPathComponent)

        if isInside(directory, ancestor: source) {
            throw OperationError(message: "A folder cannot be copied or moved into itself.")
        }

        if sameFolder(source.deletingLastPathComponent(), directory) {
            // Same folder: moving is a no-op, copying makes a duplicate.
            guard kind == .copy else { return }
            target = uniqueURL(for: target)
        } else if fileManager.fileExists(atPath: target.path) {
            switch policy {
            case .skip:
                return
            case .keepBoth:
                target = uniqueURL(for: target)
            case .replace:
                try fileManager.trashItem(at: target, resultingItemURL: nil)
            }
        }

        switch kind {
        case .copy: try fileManager.copyItem(at: source, to: target)
        case .move: try fileManager.moveItem(at: source, to: target)
        }
    }

    /// "report.pdf" → "report 2.pdf", "report 3.pdf", … until the name is free.
    static func uniqueURL(for url: URL) -> URL {
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        var number = 2
        while true {
            let name = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            let candidate = directory.appendingPathComponent(name)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    /// True when `url` is `ancestor` itself or lies somewhere below it.
    static func isInside(_ url: URL, ancestor: URL) -> Bool {
        let path = canonicalPath(url)
        let base = itemPath(ancestor)
        return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    static func sameFolder(_ a: URL, _ b: URL) -> Bool {
        canonicalPath(a) == canonicalPath(b)
    }

    /// The real path of a folder, with symbolic links resolved, so that
    /// "/var/x" and "/private/var/x" compare as the same place.
    static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// The real path of an item without following the item itself, in case it is a link.
    private static func itemPath(_ url: URL) -> String {
        let url = url.standardizedFileURL
        guard url.path != "/" else { return "/" }
        let parent = canonicalPath(url.deletingLastPathComponent())
        return (parent == "/" ? "" : parent) + "/" + url.lastPathComponent
    }
}

/// A running copy or move, shown in the progress bar at the bottom of the window.
@MainActor @Observable
final class FileOperation: Identifiable {
    let id = UUID()
    let kind: OperationKind
    let total: Int
    var completed = 0
    var currentName = ""
    var isCancelled = false
    var errors: [String] = []

    init(kind: OperationKind, total: Int) {
        self.kind = kind
        self.total = total
    }
}
