import XCTest
@testable import Twofold

/// Copy, move and delete between this Mac and "servers" (the system's sftp server program
/// looking at scratch folders), including what happens when a name is already taken.
final class TransfersTests: XCTestCase {
    private let sftpServer = "/usr/libexec/sftp-server"
    private var scratch: Scratch!
    private var serverID: UUID!
    private var otherID: UUID!

    override func setUpWithError() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: sftpServer), "no sftp server program on this Mac")
        scratch = try Scratch()
        serverID = UUID()
        otherID = UUID()
        Remotes.shared.setClient(SFTPClient(transport: .direct(server: sftpServer)), for: serverID)
        Remotes.shared.setClient(SFTPClient(transport: .direct(server: sftpServer)), for: otherID)
    }

    override func tearDown() {
        if let serverID { Remotes.shared.setClient(nil, for: serverID) }
        if let otherID { Remotes.shared.setClient(nil, for: otherID) }
        scratch = nil
    }

    /// The address of a scratch path as seen through a server.
    private func remote(_ path: String, isDirectory: Bool, on id: UUID? = nil) -> URL {
        RemoteURL.make(id ?? serverID, path: scratch.url.appendingPathComponent(path).path, isDirectory: isDirectory)
    }

    private func send(
        _ kind: OperationKind, _ source: URL, into directory: URL, policy: ConflictPolicy = .keepBoth
    ) throws -> String? {
        try Transfers.perform(
            kind, source: source, into: directory, policy: policy,
            taken: try Transfers.remoteNames(in: directory)
        )
    }

    func testUploadAndNameConflicts() throws {
        let local = try scratch.write("new", to: "mac/report.txt")
        try scratch.write("old", to: "server/report.txt")
        let destination = remote("server", isDirectory: true)

        XCTAssertTrue(Transfers.hasConflict(local, in: destination, taken: try Transfers.remoteNames(in: destination)))

        XCTAssertNil(try send(.copy, local, into: destination, policy: .skip))
        XCTAssertEqual(scratch.read("server/report.txt"), "old")

        XCTAssertEqual(try send(.copy, local, into: destination, policy: .keepBoth), "report 2.txt")
        XCTAssertEqual(scratch.read("server/report.txt"), "old")
        XCTAssertEqual(scratch.read("server/report 2.txt"), "new")

        XCTAssertEqual(try send(.copy, local, into: destination, policy: .replace), "report.txt")
        XCTAssertEqual(scratch.read("server/report.txt"), "new")
        XCTAssertEqual(scratch.read("mac/report.txt"), "new", "copying leaves the original alone")
    }

    func testReplacingAFolderOnTheServer() throws {
        try scratch.write("fresh", to: "mac/site/index.html")
        try scratch.write("stale", to: "server/site/old.html")
        let source = scratch.url.appendingPathComponent("mac/site", isDirectory: true)

        XCTAssertEqual(try send(.copy, source, into: remote("server", isDirectory: true), policy: .replace), "site")
        XCTAssertEqual(scratch.read("server/site/index.html"), "fresh")
        XCTAssertFalse(scratch.exists("server/site/old.html"))
    }

    func testDownloadAndMoveToThisMac() throws {
        try scratch.write("one", to: "server/a.txt")
        try scratch.write("inner", to: "server/folder/deep/b.txt")
        try scratch.write("mine", to: "mac/a.txt")
        let mac = try scratch.folder("mac")

        XCTAssertTrue(Transfers.hasConflict(remote("server/a.txt", isDirectory: false), in: mac, taken: [:]))
        XCTAssertEqual(try send(.copy, remote("server/a.txt", isDirectory: false), into: mac), "a 2.txt")
        XCTAssertEqual(scratch.read("mac/a.txt"), "mine")
        XCTAssertEqual(scratch.read("mac/a 2.txt"), "one")
        XCTAssertTrue(scratch.exists("server/a.txt"))

        // Moving fetches the folder and then removes it from the server.
        XCTAssertEqual(try send(.move, remote("server/folder", isDirectory: true), into: mac), "folder")
        XCTAssertEqual(scratch.read("mac/folder/deep/b.txt"), "inner")
        XCTAssertFalse(scratch.exists("server/folder"))
    }

    func testMoveAndCopyWithinOneServer() throws {
        try scratch.write("data", to: "server/in/file.txt")
        _ = try scratch.folder("server/out")
        let file = remote("server/in/file.txt", isDirectory: false)

        // Copying into the same folder makes a duplicate; moving there does nothing.
        XCTAssertEqual(try send(.copy, file, into: remote("server/in", isDirectory: true)), "file 2.txt")
        XCTAssertEqual(scratch.read("server/in/file 2.txt"), "data")
        XCTAssertNil(try send(.move, file, into: remote("server/in", isDirectory: true)))
        XCTAssertTrue(scratch.exists("server/in/file.txt"))

        XCTAssertEqual(try send(.move, file, into: remote("server/out", isDirectory: true)), "file.txt")
        XCTAssertFalse(scratch.exists("server/in/file.txt"))
        XCTAssertEqual(scratch.read("server/out/file.txt"), "data")

        // A folder cannot go into itself.
        XCTAssertThrowsError(try send(.copy, remote("server", isDirectory: true), into: remote("server/out", isDirectory: true)))
    }

    func testCopyAndMoveBetweenTwoServers() throws {
        try scratch.write("x", to: "first/album/photo.jpg")
        _ = try scratch.folder("second")
        let album = remote("first/album", isDirectory: true)
        let destination = remote("second", isDirectory: true, on: otherID)

        XCTAssertEqual(try send(.copy, album, into: destination), "album")
        XCTAssertEqual(scratch.read("second/album/photo.jpg"), "x")
        XCTAssertTrue(scratch.exists("first/album/photo.jpg"))

        XCTAssertEqual(try send(.move, album, into: destination, policy: .keepBoth), "album 2")
        XCTAssertEqual(scratch.read("second/album 2/photo.jpg"), "x")
        XCTAssertFalse(scratch.exists("first/album"))
    }

    func testDeleteOnServer() throws {
        try scratch.write("a", to: "server/folder/a.txt")
        try scratch.write("b", to: "server/folder/sub/b.txt")
        try scratch.write("keep", to: "server/keep.txt")

        try Transfers.delete(remote("server/folder", isDirectory: true))
        XCTAssertFalse(scratch.exists("server/folder"))
        try Transfers.delete(remote("server/keep.txt", isDirectory: false))
        XCTAssertFalse(scratch.exists("server/keep.txt"))
        XCTAssertTrue(scratch.exists("server"))
    }

    func testByteCountsForDownloadsAndLocalCopies() throws {
        let big = String(repeating: "0123456789", count: 20_000) // 200 kB
        try scratch.write(big, to: "server/big.txt")
        try scratch.write(big, to: "server/folder/one.txt")
        try scratch.write("tiny", to: "server/folder/two.txt")
        let mac = try scratch.folder("mac")
        let copies = try scratch.folder("copies")

        let file = remote("server/big.txt", isDirectory: false)
        let folder = remote("server/folder", isDirectory: true)
        XCTAssertEqual(Transfers.totalBytes([file], into: mac, knownSizes: [file: 200_000]), 200_000)
        XCTAssertNil(Transfers.totalBytes([file], into: mac, knownSizes: [:]), "size of a server file is unknown unless listed")
        XCTAssertNil(Transfers.totalBytes([file, folder], into: mac, knownSizes: [file: 200_000]), "a server folder's size is unknown")

        // Each item adds its bytes to the running count.
        let meter = TransferMeter()
        try Transfers.perform(.copy, source: file, into: mac, policy: .keepBoth, meter: meter)
        XCTAssertEqual(meter.bytes, 200_000)
        try Transfers.perform(.copy, source: folder, into: mac, policy: .keepBoth, meter: meter)
        XCTAssertEqual(meter.bytes, 400_004)

        let local = scratch.url.appendingPathComponent("mac/folder", isDirectory: true)
        XCTAssertEqual(Transfers.totalBytes([local], into: copies, knownSizes: [:]), 200_004)
        let localMeter = TransferMeter()
        try Transfers.perform(.copy, source: local, into: copies, policy: .keepBoth, meter: localMeter)
        XCTAssertEqual(localMeter.bytes, 200_004)

        // Uploading to a server counts too.
        let upMeter = TransferMeter()
        _ = try scratch.folder("server/inbox")
        try Transfers.perform(.copy, source: local, into: remote("server/inbox", isDirectory: true), policy: .keepBoth, meter: upMeter)
        XCTAssertEqual(upMeter.bytes, 200_004)
        XCTAssertEqual(scratch.read("server/inbox/folder/two.txt"), "tiny")
    }

    func testProgressWording() {
        let operation = MainActor.assumeIsolated { FileOperation(kind: .copy, total: 12) }
        MainActor.assumeIsolated {
            XCTAssertEqual(operation.detail, "0 of 12")
            XCTAssertEqual(operation.fraction, 0)

            operation.completed = 3
            operation.bytesDone = 50_000_000
            operation.bytesTotal = 200_000_000
            operation.bytesPerSecond = 5_000_000
            XCTAssertEqual(operation.fraction, 0.25)
            XCTAssertTrue(operation.detail.hasPrefix("3 of 12 · "), operation.detail)
            XCTAssertTrue(operation.detail.hasSuffix("/s · about 30 s left"), operation.detail)

            // Size unknown: bytes and speed still show, the bar goes by items.
            operation.bytesTotal = nil
            XCTAssertEqual(operation.fraction, 0.25)
            XCTAssertFalse(operation.detail.contains("left"))
            XCTAssertTrue(operation.detail.contains("/s"))
        }
        XCTAssertEqual(ProgressText.duration(45), "about 45 s")
        XCTAssertEqual(ProgressText.duration(200), "about 3 min")
        XCTAssertEqual(ProgressText.duration(5400), "about 1.5 h")
    }

    @MainActor
    func testEditedCopyIsSentBackOncePerSave() async throws {
        let copy = try scratch.write("first", to: "opened/notes.txt")
        let address = remote("server/notes.txt", isDirectory: false)
        let uploads = Counter()
        let failures = Counter()
        let edits = RemoteEdits(
            upload: { _, _ in uploads.increment() == 2 ? "server said no" : nil },
            failed: { _, _, _ in failures.increment() }
        )
        edits.track(remote: address, local: copy)

        // Nothing changed: nothing is sent, however often we look.
        edits.check()
        edits.check()
        XCTAssertEqual(uploads.value, 0)

        // A save is sent once it has stopped changing: seen at one look, sent at the next.
        try Data("second version".utf8).write(to: copy)
        XCTAssertEqual(edits.unsent().count, 1)
        edits.check()
        XCTAssertEqual(uploads.value, 0)
        edits.check()
        try await waitUntil { uploads.value == 1 }
        await Task.yield()
        edits.check()
        edits.check()
        XCTAssertEqual(uploads.value, 1, "one save, one upload")
        XCTAssertTrue(edits.unsent().isEmpty)

        // A failed upload is reported and not retried until the next save.
        try Data("third version, longer".utf8).write(to: copy)
        edits.check()
        edits.check()
        try await waitUntil { failures.value == 1 }
        edits.check()
        edits.check()
        XCTAssertEqual(uploads.value, 2)
    }

    func testUniqueNames() {
        XCTAssertEqual(Transfers.uniqueName("a.txt", taken: ["a.txt"]), "a 2.txt")
        XCTAssertEqual(Transfers.uniqueName("a.txt", taken: ["a.txt", "a 2.txt", "a 3.txt"]), "a 4.txt")
        XCTAssertEqual(Transfers.uniqueName("folder", taken: ["folder"]), "folder 2")
        XCTAssertEqual(Transfers.uniqueName("archive.tar.gz", taken: ["archive.tar.gz"]), "archive.tar 2.gz")
    }

    @MainActor
    func testTabShowsAServerFolder() async throws {
        try scratch.write("abc", to: "server/docs/readme.md")
        try scratch.write("x", to: "server/.secret")
        let tab = TabState(url: remote("server", isDirectory: true), showHidden: false)
        try await waitUntil { !tab.isLoading }

        XCTAssertTrue(tab.isRemote)
        XCTAssertNil(tab.errorMessage)
        XCTAssertEqual(tab.items.map(\.name), ["docs"])
        XCTAssertTrue(tab.items[0].isBrowsable)

        tab.navigate(to: tab.items[0].url)
        try await waitUntil { !tab.isLoading }
        XCTAssertEqual(tab.items.map(\.name), ["readme.md"])
        XCTAssertEqual(tab.items[0].size, 3)
        XCTAssertFalse(tab.items[0].isBrowsable)
        XCTAssertEqual(tab.title, "docs")

        // Going up selects the folder we came from, as it does for local folders.
        tab.goUp()
        try await waitUntil { !tab.isLoading }
        XCTAssertEqual(tab.selection, [tab.items[0].url])

        tab.setShowHidden(true)
        XCTAssertEqual(Set(tab.items.map(\.name)), ["docs", ".secret"])

        tab.navigate(to: remote("server/missing", isDirectory: true))
        try await waitUntil { !tab.isLoading }
        XCTAssertNotNil(tab.errorMessage)
        XCTAssertTrue(tab.items.isEmpty)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("timed out")
    }
}
