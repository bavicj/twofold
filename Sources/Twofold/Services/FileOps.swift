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
    /// Copies or moves one item into `directory`. Returns where it ended up,
    /// or nil when nothing was put there (skipped, or already in place).
    /// `replace` moves the existing item to the Trash first, so nothing is lost for good.
    @discardableResult
    static func perform(
        _ kind: OperationKind, source: URL, into directory: URL, policy: ConflictPolicy, meter: TransferMeter? = nil
    ) throws -> URL? {
        let fileManager = FileManager.default
        let source = source.standardizedFileURL
        let directory = directory.standardizedFileURL
        var target = directory.appendingPathComponent(source.lastPathComponent)

        if isInside(directory, ancestor: source) {
            throw OperationError(message: "A folder cannot be copied or moved into itself.")
        }

        if sameFolder(source.deletingLastPathComponent(), directory) {
            // Same folder: moving is a no-op, copying makes a duplicate.
            guard kind == .copy else { return nil }
            target = uniqueURL(for: target)
        } else if fileManager.fileExists(atPath: target.path) {
            switch policy {
            case .skip:
                return nil
            case .keepBoth:
                target = uniqueURL(for: target)
            case .replace:
                try fileManager.trashItem(at: target, resultingItemURL: nil)
            }
        }

        // The system does not say how far a copy is, so the growing result is weighed instead.
        let destination = target
        try SizeProbe.poll(meter, sample: { SizeProbe.size(of: destination) }) {
            switch kind {
            case .copy: try fileManager.copyItem(at: source, to: destination)
            case .move: try fileManager.moveItem(at: source, to: destination)
            }
        }
        return destination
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

    /// The URL itself when nothing is there yet, otherwise the next free numbered name.
    static func freeURL(for url: URL) -> URL {
        FileManager.default.fileExists(atPath: url.path) ? uniqueURL(for: url) : url
    }

    /// True when `url` is `ancestor` itself or lies somewhere below it.
    static func isInside(_ url: URL, ancestor: URL) -> Bool {
        guard url.isRemote == ancestor.isRemote else { return false }
        if url.isRemote {
            guard url.connectionID == ancestor.connectionID else { return false }
            let path = url.remotePath, base = ancestor.remotePath
            return path == base || path.hasPrefix(base == "/" ? "/" : base + "/")
        }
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
        if url.isRemote { return url.locationKey }
        return url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// The real path of an item without following the item itself, in case it is a link.
    private static func itemPath(_ url: URL) -> String {
        let url = url.standardizedFileURL
        guard url.path != "/" else { return "/" }
        let parent = canonicalPath(url.deletingLastPathComponent())
        return (parent == "/" ? "" : parent) + "/" + url.lastPathComponent
    }
}

/// A running copy, move, delete or download, shown in the progress card at the bottom of the window.
@MainActor @Observable
final class FileOperation: Identifiable {
    let id = UUID()
    /// "Copying", "Moving", …
    let verb: String
    let symbol: String
    let total: Int
    var completed = 0
    var currentName = ""
    private(set) var isCancelled = false
    var errors: [String] = []
    /// Stops a transfer with a server right away instead of after the current item.
    let token = CancelToken()
    /// Where the work reports the bytes it has moved.
    let meter = TransferMeter()
    var bytesDone: Int64 = 0
    /// Nil when the size is not known up front, as for a folder on a server.
    var bytesTotal: Int64?
    var bytesPerSecond: Double = 0

    /// How far along, from 0 to 1: by bytes when the size is known, otherwise by items.
    var fraction: Double {
        if let bytesTotal, bytesTotal > 0, bytesDone > 0 {
            return min(Double(bytesDone) / Double(bytesTotal), 1)
        }
        return Double(completed) / Double(max(total, 1))
    }

    /// "3 of 12 · 45 MB of 120 MB · 2,1 MB/s · about 40 s left"
    var detail: String {
        var parts = ["\(completed) of \(total)"]
        guard bytesDone > 0 else { return parts[0] }
        let known = bytesTotal.flatMap { $0 >= bytesDone ? $0 : nil }
        parts.append(known.map { "\(ProgressText.bytes(bytesDone)) of \(ProgressText.bytes($0))" } ?? ProgressText.bytes(bytesDone))
        if bytesPerSecond >= 1 {
            parts.append("\(ProgressText.bytes(Int64(bytesPerSecond)))/s")
            if let known, known > bytesDone {
                parts.append("\(ProgressText.duration(Double(known - bytesDone) / bytesPerSecond)) left")
            }
        }
        return parts.joined(separator: " · ")
    }

    init(verb: String, symbol: String, total: Int) {
        self.verb = verb
        self.symbol = symbol
        self.total = total
    }

    convenience init(kind: OperationKind, total: Int) {
        self.init(
            verb: kind == .copy ? "Copying" : "Moving",
            symbol: kind == .copy ? "doc.on.doc.fill" : "arrowshape.turn.up.right.fill",
            total: total
        )
    }

    func cancel() {
        isCancelled = true
        token.cancel()
    }

    /// Records a failure for the summary shown at the end. Stopping on purpose is not a failure.
    func note(_ error: Error, for name: String) {
        guard !(error is CancelledError) else { return }
        errors.append("\(name): \(error.localizedDescription)")
    }
}
