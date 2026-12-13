import XCTest
@testable import Twofold

final class ListingParserTests: XCTestCase {
    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func testUnixLineWithTime() throws {
        let now = date(2026, 12, 13, 12)
        let entry = try XCTUnwrap(ListingParser.unixLine(
            "-rw-r--r--    1 owner    group        1234 Dec 13 08:45 two words.txt", now: now
        ))
        XCTAssertEqual(entry.name, "two words.txt")
        XCTAssertFalse(entry.isDirectory)
        XCTAssertEqual(entry.size, 1234)
        XCTAssertEqual(entry.modified, date(2026, 12, 13, 8, 45))
    }

    func testUnixLineWithoutYearIsNeverInTheFuture() throws {
        // Listed in January, a file from "Dec 20" must be last year's.
        let now = date(2027, 1, 5, 12)
        let entry = try XCTUnwrap(ListingParser.unixLine(
            "-rw-r--r--    1 owner    group           7 Dec 20 23:10 a.txt", now: now
        ))
        XCTAssertEqual(entry.modified, date(2026, 12, 20, 23, 10))
    }

    func testUnixLineWithYearFolderAndLink() throws {
        let folder = try XCTUnwrap(ListingParser.unixLine("drwxr-xr-x    5 1000     1000         4096 Jan  1  2020 www"))
        XCTAssertEqual(folder.name, "www")
        XCTAssertTrue(folder.isDirectory)
        XCTAssertNil(folder.size)
        XCTAssertEqual(folder.modified, date(2020, 1, 1))

        let link = try XCTUnwrap(ListingParser.unixLine("lrwxrwxrwx    1 root     root           11 Mar  3 10:00 html -> /var/www/x"))
        XCTAssertEqual(link.name, "html")
        XCTAssertTrue(link.isSymlink)
        XCTAssertFalse(link.isDirectory)
    }

    func testSftpStyleLineWithFullPathAndUnknownLinkCount() throws {
        let entry = try XCTUnwrap(ListingParser.unixLine(
            "-rw-r--r--    ? jojo     wheel           2 Dec 13 08:45 /srv/dir one/we*ird [1]?.txt"
        ))
        XCTAssertEqual(entry.name, "we*ird [1]?.txt")
    }

    func testNameThatLooksLikeADateIsKeptWhole() throws {
        let entry = try XCTUnwrap(ListingParser.unixLine(
            "-rw-r--r--    1 owner    group          10 Feb  2  2021 report 12 Jan 10 2020 final.txt"
        ))
        XCTAssertEqual(entry.name, "report 12 Jan 10 2020 final.txt")
        XCTAssertEqual(entry.size, 10)
    }

    func testListSkipsNoiseAndDotEntries() {
        let text = """
        total 12
        drwxr-xr-x    2 owner    group        4096 Dec 13 08:45 .
        drwxr-xr-x    9 owner    group        4096 Dec 13 08:45 ..
        -rw-r--r--    1 owner    group           3 Dec 13 08:45 .hidden
        12-13-26  08:45AM       <DIR>          Windows Folder
        12-13-26  01:05PM                 2048 windows file.txt
        """
        let entries = ListingParser.list(text)
        XCTAssertEqual(entries.map(\.name), [".hidden", "Windows Folder", "windows file.txt"])
        XCTAssertTrue(entries[1].isDirectory)
        XCTAssertEqual(entries[2].size, 2048)
        XCTAssertEqual(entries[2].modified, date(2026, 12, 13, 13, 5))
    }

    func testMlsd() throws {
        let text = """
        type=cdir;modify=20261213074923; .
        type=pdir;modify=20261213074923; ..
        type=dir;size=64;modify=20261213074923; sub folder
        type=file;size=6;modify=20261213074923; a b.txt
        Type=OS.unix=symlink;Size=3;Modify=20261213074923; link
        """
        let entries = ListingParser.mlsd(text)
        XCTAssertEqual(entries.map(\.name), ["sub folder", "a b.txt", "link"])
        XCTAssertTrue(entries[0].isDirectory)
        XCTAssertEqual(entries[1].size, 6)
        XCTAssertTrue(entries[2].isSymlink)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let expected = utc.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 7, minute: 49, second: 23))
        XCTAssertEqual(entries[1].modified, expected)
    }

    func testRemoteAddresses() throws {
        let id = UUID()
        let folder = RemoteURL.make(id, path: "/srv//data/./x/../two words/", isDirectory: true)
        XCTAssertTrue(folder.isRemote)
        XCTAssertEqual(folder.connectionID, id)
        XCTAssertEqual(folder.remotePath, "/srv/data/two words")
        XCTAssertTrue(folder.hasDirectoryPath)
        XCTAssertEqual(folder.lastPathComponent, "two words")
        XCTAssertEqual(folder.parentLocation.remotePath, "/srv/data")

        let file = folder.child("100% #1?.txt", isDirectory: false)
        XCTAssertEqual(file.remotePath, "/srv/data/two words/100% #1?.txt")
        XCTAssertEqual(file.lastPathComponent, "100% #1?.txt")
        XCTAssertFalse(file.hasDirectoryPath)
        XCTAssertTrue(FileOps.sameFolder(file.parentLocation, folder))
        XCTAssertTrue(FileOps.isInside(file, ancestor: folder))

        let root = RemoteURL.make(id, path: "/", isDirectory: true)
        XCTAssertEqual(root.remotePath, "/")
        XCTAssertEqual(root.parentLocation.remotePath, "/")
        XCTAssertTrue(FileOps.isInside(folder, ancestor: root))

        // The same path on another server, or on this Mac, is a different place.
        let other = RemoteURL.make(UUID(), path: "/srv/data/two words", isDirectory: true)
        XCTAssertFalse(FileOps.sameFolder(folder, other))
        XCTAssertFalse(FileOps.isInside(URL(fileURLWithPath: "/srv/data/two words/x"), ancestor: folder))
    }
}
