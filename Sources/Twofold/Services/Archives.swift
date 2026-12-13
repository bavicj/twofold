import Foundation

/// Makes zip archives and unpacks archives, with the programs macOS ships (`zip`, `ditto`, `tar`).
/// Everything here blocks, so call it from a background thread.
enum Archives {
    /// Endings of the archives that can be unpacked, longest first so ".tar.gz" wins over ".gz".
    private static let endings = [
        ".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tgz", ".tbz2", ".tbz", ".txz", ".tar", ".zip", ".7z",
    ]

    private static func ending(of name: String) -> String? {
        let lower = name.lowercased()
        return endings.first { lower.hasSuffix($0) && lower.count > $0.count }
    }

    static func isArchive(_ name: String) -> Bool { ending(of: name) != nil }

    /// "site-backup.tar.gz" → "site-backup".
    static func stem(of name: String) -> String {
        ending(of: name).map { String(name.dropLast($0.count)) } ?? name
    }

    /// The name of the archive made from these items: "report.pdf.zip" for one, "Archive.zip" for several.
    static func archiveName(for items: [URL]) -> String {
        items.count == 1 ? items[0].lastPathComponent + ".zip" : "Archive.zip"
    }

    /// Zips items that sit in one folder into a new archive in `folder`. Returns the archive.
    static func compress(_ items: [URL], into folder: URL, token: CancelToken?, meter: TransferMeter?) throws -> URL {
        guard let parent = items.first?.deletingLastPathComponent() else {
            throw OperationError(message: "Nothing was selected.")
        }
        let archive = FileOps.freeURL(for: folder.appendingPathComponent(archiveName(for: items)))
        // "./" keeps a name that starts with a dash from being read as an option;
        // -nw keeps brackets and stars in names from being read as patterns; -y stores links as links.
        let names = items.map { "./" + $0.lastPathComponent }
        let progress = ZipProgress(folder: parent, meter: meter)
        do {
            var listener: (@Sendable (String) -> Void)?
            if meter != nil { listener = { progress.feed($0) } }
            let output = try Subprocess.run(
                "/usr/bin/zip", ["-r", "-y", "-nw", archive.path] + names,
                currentDirectory: parent, token: token, onStdout: listener
            )
            guard output.status == 0 else {
                throw OperationError(message: lastLine(of: output.stderr + output.stdout) ?? "The archive could not be made.")
            }
        } catch {
            try? FileManager.default.removeItem(at: archive)
            // zip writes to a temporary file next to the archive and leaves it behind when stopped.
            removeLeftovers(in: folder)
            throw error
        }
        return archive
    }

    /// Unpacks an archive into `folder`. One item inside comes out as itself; several come out
    /// in a folder named after the archive. Returns what was made.
    static func extract(_ archive: URL, into folder: URL, token: CancelToken?, meter: TransferMeter?) throws -> URL {
        let fileManager = FileManager.default
        let name = archive.lastPathComponent
        guard isArchive(name) else {
            throw OperationError(message: "“\(name)” is not an archive Twofold can unpack.")
        }
        let holding = folder.appendingPathComponent(".twofold-extract-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fileManager.createDirectory(at: holding, withIntermediateDirectories: false)
        do {
            let isZip = name.lowercased().hasSuffix(".zip")
            let output = try SizeProbe.poll(meter, sample: { SizeProbe.size(of: holding) }) {
                isZip
                    ? try Subprocess.run("/usr/bin/ditto", ["-x", "-k", archive.path, holding.path], token: token)
                    : try Subprocess.run("/usr/bin/tar", ["-xf", archive.path, "-C", holding.path], token: token)
            }
            guard output.status == 0 else {
                throw OperationError(message: lastLine(of: output.stderr) ?? "The archive could not be unpacked.")
            }
            let contents = try fileManager.contentsOfDirectory(at: holding, includingPropertiesForKeys: nil)
            if contents.count == 1, let only = contents.first {
                let target = FileOps.freeURL(for: folder.appendingPathComponent(only.lastPathComponent))
                try fileManager.moveItem(at: only, to: target)
                try fileManager.removeItem(at: holding)
                return target
            }
            let target = FileOps.freeURL(for: folder.appendingPathComponent(stem(of: name), isDirectory: true))
            try fileManager.moveItem(at: holding, to: target)
            return target
        } catch {
            try? fileManager.removeItem(at: holding)
            throw error
        }
    }

    private static func lastLine(of text: String) -> String? {
        text.split(whereSeparator: \.isNewline).last.map { String($0).trimmingCharacters(in: .whitespaces) }
    }

    private static func removeLeftovers(in folder: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        // zip's temporary files are named "zi" plus six random characters.
        for name in names where name.hasPrefix("zi") && name.count == 8 && !name.contains(".") {
            let url = folder.appendingPathComponent(name)
            let age = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate?.timeIntervalSinceNow ?? -3600
            if age > -600 { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Follows zip, which names each file as it finishes it: "  adding: ./folder/file (deflated 61%)".
    private final class ZipProgress: @unchecked Sendable {
        private let folder: URL
        private let meter: TransferMeter?
        private let lock = NSLock()
        private var pending = ""
        private var bytes: Int64 = 0

        init(folder: URL, meter: TransferMeter?) {
            self.folder = folder
            self.meter = meter
        }

        func feed(_ chunk: String) {
            lock.lock()
            pending += chunk
            var lines = pending.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            pending = String(lines.removeLast())
            for line in lines {
                guard let start = line.range(of: "adding: "), let end = line.range(of: " (", options: .backwards),
                      start.upperBound < end.lowerBound else { continue }
                let path = String(line[start.upperBound..<end.lowerBound])
                guard !path.hasSuffix("/") else { continue }
                let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(path).path)
                bytes += (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            }
            let total = bytes
            lock.unlock()
            meter?.setCurrent(total)
        }
    }
}
