import XCTest
@testable import Twofold

/// Taking actions back, and reading and changing permissions, on this Mac and on "servers"
/// (the system's sftp server program and the small FTP server, both looking at scratch folders).
final class UndoAndPermissionsTests: XCTestCase {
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

    private func remote(_ path: String, isDirectory: Bool, on id: UUID? = nil) -> URL {
        RemoteURL.make(id ?? serverID, path: scratch.url.appendingPathComponent(path).path, isDirectory: isDirectory)
    }

    private func mode(_ path: String) -> Int? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: scratch.url.appendingPathComponent(path).path)
        return (attributes?[.posixPermissions] as? NSNumber)?.intValue
    }

    // MARK: Undo

    func testPuttingBackOnThisMac() throws {
        let original = try scratch.write("text", to: "a/report.txt")
        let b = try scratch.folder("b")

        // A move reports where the item went; that is what Undo remembers.
        let moved = try XCTUnwrap(try FileOps.perform(.move, source: original, into: b, policy: .keepBoth))
        XCTAssertEqual(try Transfers.perform(.copy, source: moved, into: try scratch.folder("c"), policy: .keepBoth), "report.txt")
        XCTAssertFalse(scratch.exists("a/report.txt"))

        try Undoing.putBack(moved, to: original)
        XCTAssertEqual(scratch.read("a/report.txt"), "text")
        XCTAssertFalse(scratch.exists("b/report.txt"))

        // Nothing is overwritten: an old place that is taken again stops the undo.
        let second = try XCTUnwrap(try FileOps.perform(.move, source: original, into: b, policy: .keepBoth))
        try scratch.write("newcomer", to: "a/report.txt")
        XCTAssertThrowsError(try Undoing.putBack(second, to: original))
        XCTAssertEqual(scratch.read("a/report.txt"), "newcomer")
        XCTAssertEqual(scratch.read("b/report.txt"), "text", "the moved item stays where it is")

        // An item that has gone since cannot be put back either.
        XCTAssertThrowsError(try Undoing.putBack(b.appendingPathComponent("gone.txt"), to: scratch.url.appendingPathComponent("a/gone.txt")))
    }

    func testPuttingBackARenameWithSwappedNames() throws {
        try scratch.write("one", to: "f/a.txt")
        try scratch.write("two", to: "f/b.txt")
        let folder = scratch.url.appendingPathComponent("f", isDirectory: true)

        // a ↔ b needs a temporary name on the way; undoing walks the same steps backwards.
        let steps = BatchRename.steps(old: ["a.txt", "b.txt"], new: ["b.txt", "a.txt"], caseSensitive: false)
        var done: [(now: URL, was: URL)] = []
        for step in steps {
            try FileManager.default.moveItem(at: folder.appendingPathComponent(step.from), to: folder.appendingPathComponent(step.to))
            done.append((now: folder.appendingPathComponent(step.to), was: folder.appendingPathComponent(step.from)))
        }
        XCTAssertEqual(scratch.read("f/a.txt"), "two")
        XCTAssertEqual(scratch.read("f/b.txt"), "one")

        for step in done.reversed() { try Undoing.putBack(step.now, to: step.was) }
        XCTAssertEqual(scratch.read("f/a.txt"), "one")
        XCTAssertEqual(scratch.read("f/b.txt"), "two")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["a.txt", "b.txt"])
    }

    func testPuttingBackOnAndAcrossServers() throws {
        try scratch.write("page", to: "server/site/index.html")
        _ = try scratch.folder("server/archive")
        _ = try scratch.folder("mac")
        _ = try scratch.folder("other")

        // Renamed on the server.
        let page = remote("server/site/index.html", isDirectory: false)
        let renamed = remote("server/site/home.html", isDirectory: false)
        try Remotes.shared.client(for: page).rename(page.remotePath, to: renamed.remotePath)
        try Undoing.putBack(renamed, to: page)
        XCTAssertEqual(scratch.read("server/site/index.html"), "page")
        XCTAssertFalse(scratch.exists("server/site/home.html"))

        // Moved to another folder of the same server.
        let archive = remote("server/archive", isDirectory: true)
        let name = try XCTUnwrap(try Transfers.perform(.move, source: page, into: archive, policy: .keepBoth))
        try Undoing.putBack(archive.child(name, isDirectory: false), to: page)
        XCTAssertEqual(scratch.read("server/site/index.html"), "page")
        XCTAssertFalse(scratch.exists("server/archive/index.html"))

        // Moved from the server to this Mac, where the name was taken, so it arrived as "index 2.html".
        try scratch.write("local", to: "mac/index.html")
        let mac = scratch.url.appendingPathComponent("mac", isDirectory: true)
        let arrived = try XCTUnwrap(try Transfers.perform(.move, source: page, into: mac, policy: .keepBoth))
        XCTAssertEqual(arrived, "index 2.html")
        XCTAssertFalse(scratch.exists("server/site/index.html"))
        try Undoing.putBack(mac.appendingPathComponent(arrived), to: page)
        XCTAssertEqual(scratch.read("server/site/index.html"), "page", "back on the server under its old name")
        XCTAssertFalse(scratch.exists("mac/index 2.html"))
        XCTAssertEqual(scratch.read("mac/index.html"), "local")

        // Moved to a second server and back.
        let other = remote("other", isDirectory: true, on: otherID)
        let there = try XCTUnwrap(try Transfers.perform(.move, source: page, into: other, policy: .keepBoth))
        XCTAssertTrue(scratch.exists("other/index.html"))
        try Undoing.putBack(other.child(there, isDirectory: false), to: page)
        XCTAssertEqual(scratch.read("server/site/index.html"), "page")
        XCTAssertFalse(scratch.exists("other/index.html"))

        // The old place on the server is taken again: nothing moves.
        let again = try XCTUnwrap(try Transfers.perform(.move, source: page, into: archive, policy: .keepBoth))
        try scratch.write("newcomer", to: "server/site/index.html")
        XCTAssertThrowsError(try Undoing.putBack(archive.child(again, isDirectory: false), to: page))
        XCTAssertEqual(scratch.read("server/site/index.html"), "newcomer")
        XCTAssertEqual(scratch.read("server/archive/index.html"), "page")
    }

    func testPuttingBackFromTheTrash() throws {
        let file = try scratch.write("keep me", to: "docs/letter.txt")
        var trashed: NSURL?
        do {
            try FileManager.default.trashItem(at: file, resultingItemURL: &trashed)
        } catch {
            throw XCTSkip("this volume has no Trash to test with: \(error.localizedDescription)")
        }
        let inTrash = try XCTUnwrap(trashed as URL?)
        XCTAssertFalse(scratch.exists("docs/letter.txt"))
        defer { try? FileManager.default.removeItem(at: inTrash) }

        try Undoing.putBack(inTrash, to: file)
        XCTAssertEqual(scratch.read("docs/letter.txt"), "keep me")
    }

    func testUndoTitles() {
        let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b")
        XCTAssertEqual(UndoRecord(kind: .rename, steps: [(a, b)]).title, "Rename")
        XCTAssertEqual(UndoRecord(kind: .move, steps: [(a, b), (a, b), (a, b)]).title, "Move of 3 Items")
        XCTAssertEqual(UndoRecord(kind: .trash, steps: [(a, b)]).title, "Move to Trash")
        XCTAssertEqual(UndoRecord(kind: .copy, steps: [(a, b), (a, b)]).title, "Copy of 2 Items")
    }

    // MARK: Permissions

    func testReadingAndWritingPermissionText() {
        XCTAssertEqual(Permissions.mode(fromListing: "rwxr-xr-x"), 0o755)
        XCTAssertEqual(Permissions.mode(fromListing: "rw-r-----"), 0o640)
        XCTAssertEqual(Permissions.mode(fromListing: "---------"), 0)
        XCTAssertEqual(Permissions.mode(fromListing: "rwsr-sr-t"), 0o7755)
        XCTAssertEqual(Permissions.mode(fromListing: "rwSr-Sr-T"), 0o7644)
        XCTAssertNil(Permissions.mode(fromListing: "rwxr-xr"))
        XCTAssertNil(Permissions.mode(fromListing: "xwrr-xr-x"))
        XCTAssertNil(Permissions.mode(fromListing: "?????????"))

        for mode in [0o755, 0o640, 0, 0o777, 0o7755, 0o7644, 0o1777, 0o4711] {
            XCTAssertEqual(Permissions.mode(fromListing: Permissions.text(mode)), mode, Permissions.text(mode))
        }
        XCTAssertEqual(Permissions.text(0o644), "rw-r--r--")
        XCTAssertEqual(Permissions.text(0o1777), "rwxrwxrwt")

        XCTAssertEqual(Permissions.octal(0o644), "644")
        XCTAssertEqual(Permissions.octal(0o7), "007")
        XCTAssertEqual(Permissions.octal(0o4755), "4755")
        XCTAssertEqual(Permissions.parseOctal("755"), 0o755)
        XCTAssertEqual(Permissions.parseOctal(" 0644 "), 0o644)
        XCTAssertEqual(Permissions.parseOctal("4755"), 0o4755)
        XCTAssertNil(Permissions.parseOctal("75"))
        XCTAssertNil(Permissions.parseOctal("789"))
        XCTAssertNil(Permissions.parseOctal("rwx"))
        XCTAssertNil(Permissions.parseOctal("77777"))
    }

    func testWhatEnclosedItemsGet() {
        XCTAssertEqual(Permissions.forEnclosed(0o755, isDirectory: true, current: 0o700), 0o755)
        XCTAssertEqual(Permissions.forEnclosed(0o755, isDirectory: false, current: 0o644), 0o644, "a document does not become a program")
        XCTAssertEqual(Permissions.forEnclosed(0o755, isDirectory: false, current: 0o700), 0o755, "a script stays a script")
        XCTAssertEqual(Permissions.forEnclosed(0o750, isDirectory: false, current: nil), 0o640)
        XCTAssertEqual(Permissions.forEnclosed(0o2775, isDirectory: false, current: 0o644), 0o664, "special bits are for the folder only")
    }

    func testListingsCarryPermissionsAndOwners() throws {
        let line = try XCTUnwrap(ListingParser.unixLine("-rw-r-----   1 deploy   www-data     1234 Dec 13 08:45 notes.txt"))
        XCTAssertEqual(line.name, "notes.txt")
        XCTAssertEqual(line.size, 1234)
        XCTAssertEqual(line.permissions, 0o640)
        XCTAssertEqual(line.owner, "deploy")
        XCTAssertEqual(line.group, "www-data")

        let numeric = try XCTUnwrap(ListingParser.unixLine("drwxr-xr-x    5 1000     33           4096 Mar  2  2025 public html"))
        XCTAssertEqual(numeric.name, "public html")
        XCTAssertTrue(numeric.isDirectory)
        XCTAssertEqual(numeric.permissions, 0o755)
        XCTAssertEqual(numeric.owner, "1000")
        XCTAssertEqual(numeric.group, "33")

        let noGroup = try XCTUnwrap(ListingParser.unixLine("-rwxr-xr-x 1 owner 77 Jan  5 10:00 run.sh"))
        XCTAssertEqual(noGroup.permissions, 0o755)
        XCTAssertEqual(noGroup.owner, "owner")
        XCTAssertNil(noGroup.group)

        let fact = try XCTUnwrap(ListingParser.mlsdLine("type=file;size=10;modify=20261213074500;unix.mode=0640;unix.owner=deploy;unix.group=www; a b.txt"))
        XCTAssertEqual(fact.name, "a b.txt")
        XCTAssertEqual(fact.permissions, 0o640)
        XCTAssertEqual(fact.owner, "deploy")
        XCTAssertEqual(fact.group, "www")
        XCTAssertNil(try XCTUnwrap(ListingParser.mlsdLine("type=file;size=10; plain.txt")).permissions)

        XCTAssertNil(try XCTUnwrap(ListingParser.dosLine("12-13-26  08:45AM       1234 notes.txt")).permissions)
    }

    func testChangingPermissionsOnThisMac() throws {
        try scratch.write("page", to: "site/index.html")
        try scratch.write("#!/bin/sh\n", to: "site/bin/deploy.sh")
        try scratch.write("x", to: "site/assets/img/logo.png")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scratch.url.appendingPathComponent("site/bin/deploy.sh").path)
        try FileManager.default.createSymbolicLink(
            at: scratch.url.appendingPathComponent("site/link"), withDestinationURL: scratch.url.appendingPathComponent("site/index.html")
        )
        let site = scratch.url.appendingPathComponent("site", isDirectory: true)

        // Only the folder itself.
        try Permissions.apply(0o750, to: site, recursive: false)
        XCTAssertEqual(mode("site"), 0o750)
        XCTAssertEqual(mode("site/index.html"), 0o644)

        // With everything inside: folders as chosen, files without execute unless already a program.
        try Permissions.apply(0o775, to: site, recursive: true)
        XCTAssertEqual(mode("site"), 0o775)
        XCTAssertEqual(mode("site/assets"), 0o775)
        XCTAssertEqual(mode("site/assets/img"), 0o775)
        XCTAssertEqual(mode("site/index.html"), 0o664)
        XCTAssertEqual(mode("site/assets/img/logo.png"), 0o664)
        XCTAssertEqual(mode("site/bin/deploy.sh"), 0o775)

        // One file.
        try Permissions.apply(0o600, to: scratch.url.appendingPathComponent("site/index.html"), recursive: true)
        XCTAssertEqual(mode("site/index.html"), 0o600)

        XCTAssertThrowsError(try Permissions.apply(0o644, to: scratch.url.appendingPathComponent("site/missing.txt"), recursive: false))
    }

    func testChangingPermissionsOverSFTP() throws {
        try scratch.write("page", to: "server/site/index.html")
        try scratch.write("#!/bin/sh\n", to: "server/site/bin/run me.sh")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: scratch.url.appendingPathComponent("server/site/bin/run me.sh").path
        )

        // The listing shows what is there now.
        let folder = remote("server/site", isDirectory: true)
        let before = try Remotes.shared.items(in: folder)
        XCTAssertEqual(before.first { $0.name == "index.html" }?.permissions, 0o644)
        XCTAssertEqual(before.first { $0.name == "bin" }?.permissions, 0o755)
        XCTAssertNotNil(before.first { $0.name == "index.html" }?.owner)

        try Permissions.apply(0o600, to: remote("server/site/index.html", isDirectory: false), recursive: false)
        XCTAssertEqual(mode("server/site/index.html"), 0o600)

        try Permissions.apply(0o750, to: folder, recursive: true)
        XCTAssertEqual(mode("server/site"), 0o750)
        XCTAssertEqual(mode("server/site/bin"), 0o750)
        XCTAssertEqual(mode("server/site/index.html"), 0o640)
        XCTAssertEqual(mode("server/site/bin/run me.sh"), 0o750, "names with spaces, and scripts stay scripts")

        let after = try Remotes.shared.items(in: folder)
        XCTAssertEqual(after.first { $0.name == "index.html" }?.permissions, 0o640)

        XCTAssertThrowsError(try Permissions.apply(0o644, to: remote("server/site/missing.txt", isDirectory: false), recursive: false))
    }

    func testChangingPermissionsOverFTP() throws {
        try scratch.write("page", to: "ftp/site/index.html")
        try scratch.write("x", to: "ftp/site/img/logo two.png")
        let root = scratch.url.appendingPathComponent("ftp", isDirectory: true)

        for mlsd in [true, false] {
            let server = try MiniFTPServer(root: root, mlsd: mlsd)
            let client = FTPClient(host: "127.0.0.1", port: server.port, user: "", useTLS: false, handler: nil)
            defer { client.disconnect() }

            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: root.appendingPathComponent("site/index.html").path)
            XCTAssertEqual(try client.list("/site").first { $0.name == "index.html" }?.permissions, 0o644, "mlsd \(mlsd)")

            try client.setPermissions([("/site/index.html", 0o600), ("/site/img/logo two.png", 0o640)], token: nil)
            XCTAssertEqual(mode("ftp/site/index.html"), 0o600)
            XCTAssertEqual(mode("ftp/site/img/logo two.png"), 0o640)
            XCTAssertEqual(try client.list("/site").first { $0.name == "index.html" }?.permissions, 0o600, "mlsd \(mlsd)")

            XCTAssertThrowsError(try client.setPermissions([("/site/missing.txt", 0o644)], token: nil))
        }
    }

    // MARK: Terminal

    func testTellingITermWhatToRun() {
        let script = ExternalApps.itermScript(running: "/tmp/Twofold-opened/12/ssh-ab12.command")
        XCTAssertTrue(script.contains("tell application id \"com.googlecode.iterm2\""))
        XCTAssertTrue(script.contains("create window with default profile command \"/tmp/Twofold-opened/12/ssh-ab12.command\""))

        // Quotes and backslashes cannot end the text early.
        let awkward = ExternalApps.itermScript(running: "/tmp/a \"b\" \\ c")
        XCTAssertTrue(awkward.contains("command \"/tmp/a \\\"b\\\" \\\\ c\""), awkward)
    }
}
