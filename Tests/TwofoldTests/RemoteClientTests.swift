import XCTest
@testable import Twofold

/// Runs the same list / download / upload / rename / delete round trip against real servers
/// on this Mac: the system's sftp server program, and the small FTP server in Support/.
final class RemoteClientTests: XCTestCase {
    private let sftpServer = "/usr/libexec/sftp-server"

    /// `root` is the server's view of `serverFolder`.
    private func exercise(_ client: RemoteClient, root: String, serverFolder: URL, scratch: Scratch) throws {
        let fileManager = FileManager.default
        func remote(_ parts: String...) -> String {
            parts.reduce(root) { RemoteURL.join($0, $1) }
        }
        func onServer(_ path: String) -> URL { serverFolder.appendingPathComponent(path) }
        func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

        // What the server holds to begin with.
        let folder = onServer("dir one")
        try fileManager.createDirectory(at: folder.appendingPathComponent("sub folder/deep"), withIntermediateDirectories: true)
        for name in awkwardNames {
            try Data("content of \(name)".utf8).write(to: folder.appendingPathComponent(name))
        }
        try Data("inner".utf8).write(to: folder.appendingPathComponent("sub folder/deep/inner.txt"))
        try fileManager.createSymbolicLink(atPath: folder.appendingPathComponent("link to folder").path, withDestinationPath: "sub folder")
        try fileManager.createSymbolicLink(atPath: folder.appendingPathComponent("link to file").path, withDestinationPath: "plain.txt")

        // Listing: every name survives, folders and links are told apart.
        let entries = try client.list(remote("dir one"))
        XCTAssertEqual(
            Set(entries.map(\.name)),
            Set(awkwardNames + ["sub folder", "link to folder", "link to file"])
        )
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        XCTAssertEqual(byName["sub folder"]?.isDirectory, true)
        XCTAssertEqual(byName["sub folder"]?.isSymlink, false)
        XCTAssertEqual(byName["link to folder"]?.isSymlink, true)
        XCTAssertEqual(byName["link to folder"]?.isDirectory, true, "a link to a folder opens like a folder")
        XCTAssertEqual(byName["link to file"]?.isSymlink, true)
        XCTAssertEqual(byName["link to file"]?.isDirectory, false)
        XCTAssertEqual(byName["plain.txt"]?.size, Int64("content of plain.txt".utf8.count))
        let modified = try XCTUnwrap(byName["plain.txt"]?.modified)
        XCTAssertLessThan(abs(modified.timeIntervalSinceNow), 180)

        // Download every awkward name, then a whole folder.
        let downloads = try scratch.folder("downloads")
        for name in awkwardNames {
            let target = downloads.appendingPathComponent(name)
            try client.download(remote("dir one", name), isDirectory: false, to: target, token: nil)
            XCTAssertEqual(text(target), "content of \(name)", name)
        }
        let fetched = downloads.appendingPathComponent("fetched folder")
        try client.download(remote("dir one", "sub folder"), isDirectory: true, to: fetched, token: nil)
        XCTAssertEqual(text(fetched.appendingPathComponent("deep/inner.txt")), "inner")

        // Upload every awkward name into a new folder, then a whole folder.
        try client.makeDirectory(remote("up load"))
        for name in awkwardNames {
            try client.upload(downloads.appendingPathComponent(name), to: remote("up load", name), token: nil)
            XCTAssertEqual(text(onServer("up load/\(name)")), "content of \(name)", name)
        }
        let tree = try scratch.folder("tree")
        for name in awkwardNames {
            try Data("tree \(name)".utf8).write(to: tree.appendingPathComponent(name))
        }
        try fileManager.createDirectory(at: tree.appendingPathComponent("nested/empty"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: tree.appendingPathComponent("nested/x.txt"))
        try client.upload(tree, to: remote("up load", "tree copy"), token: nil)
        for name in awkwardNames {
            XCTAssertEqual(text(onServer("up load/tree copy/\(name)")), "tree \(name)", name)
        }
        XCTAssertEqual(text(onServer("up load/tree copy/nested/x.txt")), "x")
        var isFolder: ObjCBool = false
        XCTAssertTrue(fileManager.fileExists(atPath: onServer("up load/tree copy/nested/empty").path, isDirectory: &isFolder))
        XCTAssertTrue(isFolder.boolValue)

        // Uploading counts the bytes it sends, and a file replaces the one already there.
        let meter = TransferMeter()
        try client.upload(tree, to: remote("up load", "metered copy"), token: nil, meter: meter)
        XCTAssertEqual(meter.bytes, SizeProbe.size(of: tree))
        XCTAssertGreaterThan(meter.bytes, 0)
        let edited = try scratch.write("a newer, longer version", to: "edited.txt")
        try client.upload(edited, to: remote("up load", "plain.txt"), token: nil, meter: meter)
        XCTAssertEqual(text(onServer("up load/plain.txt")), "a newer, longer version")

        // Rename.
        try client.rename(remote("up load", "two words.txt"), to: remote("up load", "renamed [x].txt"))
        XCTAssertFalse(fileManager.fileExists(atPath: onServer("up load/two words.txt").path))
        XCTAssertEqual(text(onServer("up load/renamed [x].txt")), "content of two words.txt")

        // Deleting a name full of wildcard characters removes that one file only.
        try client.remove(remote("up load", "we*ird [1]?.txt"), isDirectory: false, token: nil)
        XCTAssertFalse(fileManager.fileExists(atPath: onServer("up load/we*ird [1]?.txt").path))
        XCTAssertTrue(fileManager.fileExists(atPath: onServer("up load/plain.txt").path))
        XCTAssertTrue(fileManager.fileExists(atPath: onServer("up load/renamed [x].txt").path))

        // Deleting a link removes the link, never what it points at.
        try client.remove(remote("dir one", "link to folder"), isDirectory: false, token: nil)
        XCTAssertNil(try? fileManager.destinationOfSymbolicLink(atPath: folder.appendingPathComponent("link to folder").path))
        XCTAssertEqual(text(folder.appendingPathComponent("sub folder/deep/inner.txt")), "inner")

        // Deleting a folder takes everything inside with it.
        try client.remove(remote("up load"), isDirectory: true, token: nil)
        XCTAssertFalse(fileManager.fileExists(atPath: onServer("up load").path))
        XCTAssertTrue(fileManager.fileExists(atPath: folder.appendingPathComponent("plain.txt").path))

        // Failures are reported, not swallowed.
        XCTAssertThrowsError(try client.list(remote("no such folder")))
        XCTAssertThrowsError(try client.download(
            remote("dir one", "missing.txt"), isDirectory: false,
            to: downloads.appendingPathComponent("missing.txt"), token: nil
        ))
        XCTAssertThrowsError(try client.makeDirectory(remote("dir one")))
    }

    // MARK: SFTP

    func testSFTPRoundTrip() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: sftpServer), "no sftp server program on this Mac")
        let scratch = try Scratch()
        let serverFolder = try scratch.folder("server")
        let client = SFTPClient(transport: .direct(server: sftpServer))
        XCTAssertFalse(try client.homeDirectory().isEmpty)
        try exercise(client, root: serverFolder.path, serverFolder: serverFolder, scratch: scratch)
    }

    func testCurlProgressLine() {
        let line: Substring = "100 1536k    0     0  100 1536k      0  1024k  0:00:01  0:00:01 --:--:-- 1024k"
        XCTAssertEqual(CurlMeter.uploaded(in: line), 1536 * 1024)
        XCTAssertEqual(CurlMeter.uploaded(in: " 12  2.5M    0     0   12  320k      0   300k  0:00:08  0:00:01  0:00:07  310k"), 320 * 1024)
        XCTAssertEqual(CurlMeter.uploaded(in: "  0   900    0     0    0   512      0      0 --:--:-- --:--:-- --:--:--     0"), 512)
        XCTAssertNil(CurlMeter.uploaded(in: "  % Total    % Received % Xferd  Average Speed   Time    Time     Time  Current"))
        XCTAssertNil(CurlMeter.uploaded(in: "curl: (67) Access denied: 530"))
    }

    func testSFTPQuoting() throws {
        XCTAssertEqual(try SFTPClient.quote("/srv/plain-file_1.txt"), "/srv/plain-file_1.txt")
        XCTAssertEqual(try SFTPClient.quote("/a b/we*ird [1]?.txt"), #"/a\ b/we\*ird\ \[1\]\?.txt"#)
        XCTAssertEqual(try SFTPClient.quote(##"it's "x" \ #"##), ##"it\'s\ \"x\"\ \\\ \#"##)
        XCTAssertEqual(try SFTPClient.quote("ž ü"), #"ž\ ü"#)
        XCTAssertThrowsError(try SFTPClient.quote("two\nlines"))
    }

    func testCancelledTransferStops() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: sftpServer), "no sftp server program on this Mac")
        let scratch = try Scratch()
        let file = try scratch.write("data", to: "server/file.txt")
        let client = SFTPClient(transport: .direct(server: sftpServer))
        let token = CancelToken()
        token.cancel()
        let target = scratch.url.appendingPathComponent("never.txt")
        XCTAssertThrowsError(try client.download(file.path, isDirectory: false, to: target, token: token)) { error in
            XCTAssertTrue(error is CancelledError)
        }
        XCTAssertFalse(scratch.exists("never.txt"))
    }

    // MARK: FTP

    func testFTPRoundTripWithPasswordRetry() throws {
        let scratch = try Scratch()
        let serverFolder = try scratch.folder("server")
        let secret = #"s3"c\ret pw"#
        let server = try MiniFTPServer(root: serverFolder, user: "tester", password: secret)

        // The first answer is wrong; the client must ask again and say that it is a retry.
        let asked = Counter()
        let client = FTPClient(host: "127.0.0.1", port: server.port, user: "tester", useTLS: false) { prompt in
            guard case .password(_, let retry) = prompt else { return nil }
            let count = asked.increment()
            XCTAssertEqual(retry, count > 1)
            return count == 1 ? "wrong" : secret
        }
        XCTAssertEqual(try client.homeDirectory(), "/")
        XCTAssertEqual(asked.value, 2)

        try exercise(client, root: "/", serverFolder: serverFolder, scratch: scratch)
        XCTAssertEqual(asked.value, 2, "the accepted password is kept for the following calls")
    }

    func testFTPWithoutMachineListing() throws {
        let scratch = try Scratch()
        let serverFolder = try scratch.folder("server")
        try scratch.write("12345", to: "server/files/.hidden")
        try scratch.write("abc", to: "server/files/two words.txt")
        _ = try scratch.folder("server/files/inner folder")
        let server = try MiniFTPServer(root: serverFolder, mlsd: false)

        let client = FTPClient(host: "127.0.0.1", port: server.port, user: "", useTLS: false, handler: nil)
        for _ in 0..<2 { // the second round uses the listing style remembered from the first
            let entries = try client.list("/files")
            XCTAssertEqual(Set(entries.map(\.name)), [".hidden", "two words.txt", "inner folder"])
            let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
            XCTAssertEqual(byName["inner folder"]?.isDirectory, true)
            XCTAssertEqual(byName["two words.txt"]?.size, 3)
        }
        XCTAssertEqual(try client.list("/files/inner folder"), [])
    }

    func testFTPWrongPasswordFails() throws {
        let scratch = try Scratch()
        let server = try MiniFTPServer(root: try scratch.folder("server"), user: "tester", password: "right")
        let client = FTPClient(host: "127.0.0.1", port: server.port, user: "tester", useTLS: false) { _ in "wrong" }
        XCTAssertThrowsError(try client.list("/")) { error in
            XCTAssertTrue(error.localizedDescription.contains("password"), error.localizedDescription)
        }
    }

    func testFTPServerThatIsNotThere() throws {
        // Port 1 on this Mac: nothing listens there.
        let client = FTPClient(host: "127.0.0.1", port: 1, user: "", useTLS: false, handler: nil)
        XCTAssertThrowsError(try client.list("/")) { error in
            XCTAssertTrue(error.localizedDescription.contains("Could not connect"), error.localizedDescription)
        }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}
