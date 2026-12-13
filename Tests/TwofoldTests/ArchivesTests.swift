import XCTest
@testable import Twofold

final class ArchivesTests: XCTestCase {
    func testNames() {
        XCTAssertTrue(Archives.isArchive("Site.ZIP"))
        XCTAssertTrue(Archives.isArchive("backup.tar.gz"))
        XCTAssertFalse(Archives.isArchive("notes.gz.txt"))
        XCTAssertFalse(Archives.isArchive(".zip"))
        XCTAssertEqual(Archives.stem(of: "backup.2026.tar.gz"), "backup.2026")
        XCTAssertEqual(Archives.stem(of: "Photos.zip"), "Photos")
        XCTAssertEqual(Archives.archiveName(for: [URL(fileURLWithPath: "/x/report.pdf")]), "report.pdf.zip")
        XCTAssertEqual(Archives.archiveName(for: [URL(fileURLWithPath: "/x/a"), URL(fileURLWithPath: "/x/b")]), "Archive.zip")
    }

    func testZipRoundTripWithAwkwardNames() throws {
        let scratch = try Scratch()
        let source = try scratch.folder("source")
        for name in awkwardNames {
            try scratch.write("content of \(name)", to: "source/\(name)")
        }
        try scratch.write("deep", to: "source/folder [x]/sub/deep.txt")
        let out = try scratch.folder("out")

        // Several items: one archive holding all of them, with every byte counted.
        let items = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        let meter = TransferMeter()
        let archive = try Archives.compress(items, into: source, token: nil, meter: meter)
        XCTAssertEqual(archive.lastPathComponent, "Archive.zip")
        XCTAssertEqual(meter.bytes, items.map(SizeProbe.size(of:)).reduce(0, +))
        XCTAssertEqual(try Archives.compress(items, into: source, token: nil, meter: nil).lastPathComponent, "Archive 2.zip")

        // Several items inside: they come out in a folder named after the archive.
        let unpacked = try Archives.extract(archive, into: out, token: nil, meter: TransferMeter())
        XCTAssertEqual(unpacked.lastPathComponent, "Archive")
        for name in awkwardNames {
            XCTAssertEqual(scratch.read("out/Archive/\(name)"), "content of \(name)", name)
        }
        XCTAssertEqual(scratch.read("out/Archive/folder [x]/sub/deep.txt"), "deep")
        XCTAssertEqual(try Archives.extract(archive, into: out, token: nil, meter: nil).lastPathComponent, "Archive 2")

        // One folder: the archive is named after it and unpacks to that folder itself.
        let single = try Archives.compress([source.appendingPathComponent("folder [x]")], into: out, token: nil, meter: nil)
        XCTAssertEqual(single.lastPathComponent, "folder [x].zip")
        let again = try Archives.extract(single, into: out, token: nil, meter: nil)
        XCTAssertEqual(again.lastPathComponent, "folder [x]")
        XCTAssertEqual(scratch.read("out/folder [x]/sub/deep.txt"), "deep")

        // Nothing half-done is left lying around.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: out.path).filter { $0.hasPrefix(".twofold") }
        XCTAssertEqual(leftovers, [])
    }

    func testTarAndBrokenArchive() throws {
        let scratch = try Scratch()
        try scratch.write("one", to: "pack/one.txt")
        try scratch.write("two", to: "pack/two.txt")
        let tar = scratch.url.appendingPathComponent("pack.tar.gz")
        let made = try Subprocess.run("/usr/bin/tar", ["-czf", tar.path, "-C", scratch.url.path, "pack"])
        XCTAssertEqual(made.status, 0)
        let out = try scratch.folder("out")
        XCTAssertEqual(try Archives.extract(tar, into: out, token: nil, meter: nil).lastPathComponent, "pack")
        XCTAssertEqual(scratch.read("out/pack/two.txt"), "two")

        let broken = try scratch.write("this is not a zip file", to: "broken.zip")
        XCTAssertThrowsError(try Archives.extract(broken, into: out, token: nil, meter: nil))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), ["pack"], "the failed attempt cleaned up")
    }

    func testOpenedCopiesOfARunningTwofoldAreKept() throws {
        let base = Remotes.openedFilesFolder.deletingLastPathComponent()
        let mine = Remotes.openedFilesFolder
        let other = base.appendingPathComponent("999991", isDirectory: true)
        let gone = base.appendingPathComponent("999992", isDirectory: true)
        for folder in [mine, other, gone] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { for folder in [mine, other, gone] { try? FileManager.default.removeItem(at: folder) } }

        Remotes.removeStaleOpenedFiles(isRunning: { $0 == 999_991 })
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "another running copy keeps its files")
        XCTAssertFalse(FileManager.default.fileExists(atPath: gone.path), "a copy that quit does not")
        XCTAssertFalse(FileManager.default.fileExists(atPath: mine.path), "this process starts clean")
    }

    func testTerminalScript() {
        var server = Connection()
        server.host = "example.com"
        server.user = "deploy"
        server.port = 2222
        server.keyFile = "/Users/me/.ssh/id work"
        let script = TerminalScript.ssh(to: server, folder: "/var/www/it's here")
        XCTAssertTrue(script.hasPrefix("#!/bin/zsh\n"))
        XCTAssertTrue(script.contains("exec /usr/bin/ssh -t -p 2222 -i '/Users/me/.ssh/id work' -- 'deploy@example.com' "), script)
        // The folder is quoted once for the server's shell and once more for this Mac's.
        XCTAssertTrue(script.contains(#"cd -- '\''/var/www/it'\''\'\'''\''s here'\''"#), script)

        var plain = Connection()
        plain.host = "-oProxyCommand=evil"
        let bare = TerminalScript.ssh(to: plain, folder: nil)
        XCTAssertTrue(bare.contains("exec /usr/bin/ssh -t -- '-oProxyCommand=evil'\n"), "a host can never be read as an option")

        // Run through a real shell, the quoting gives back exactly the folder.
        let echoed = try? Subprocess.run("/bin/zsh", ["-c", "print -r -- " + TerminalScript.quote("a 'b' $HOME \"c\" \\ d")])
        XCTAssertEqual(echoed?.stdout, "a 'b' $HOME \"c\" \\ d\n")
    }
}
