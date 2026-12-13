import XCTest
@testable import Twofold

/// Comparing two folders and copying the differences across, on this Mac and with a "server".
final class FolderCompareTests: XCTestCase {
    private let sftpServer = "/usr/libexec/sftp-server"
    private var scratch: Scratch!
    private var serverID: UUID!

    override func setUpWithError() throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: sftpServer), "no sftp server program on this Mac")
        scratch = try Scratch()
        serverID = UUID()
        Remotes.shared.setClient(SFTPClient(transport: .direct(server: sftpServer)), for: serverID)
    }

    override func tearDown() {
        if let serverID { Remotes.shared.setClient(nil, for: serverID) }
        scratch = nil
    }

    private func setDate(_ path: String, _ date: Date) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date], ofItemAtPath: scratch.url.appendingPathComponent(path).path
        )
    }

    /// Two folders: one file the same, one changed on each side, one missing on each side,
    /// a folder missing on the right, and a name that is a file here and a folder there.
    private func makeTrees() throws {
        let old = Date().addingTimeInterval(-7200), recent = Date().addingTimeInterval(-600)
        for side in ["a", "b"] {
            try scratch.write("same", to: "\(side)/same.txt")
            try setDate("\(side)/same.txt", old)
            try scratch.write("same too", to: "\(side)/sub/deep/same.txt")
            try setDate("\(side)/sub/deep/same.txt", old)
        }
        try scratch.write("left is newer and longer", to: "a/sub/changed-left.txt")
        try scratch.write("short", to: "b/sub/changed-left.txt")
        try setDate("a/sub/changed-left.txt", recent)
        try setDate("b/sub/changed-left.txt", old)

        try scratch.write("x", to: "a/sub/deep/changed-right.txt")
        try scratch.write("right is newer", to: "b/sub/deep/changed-right.txt")
        try setDate("a/sub/deep/changed-right.txt", old)
        try setDate("b/sub/deep/changed-right.txt", recent)

        try scratch.write("only here", to: "a/only-left.txt")
        try scratch.write("only there", to: "b/sub/only-right.txt")
        try scratch.write("inside", to: "a/new folder/inside.txt")
        try scratch.write("file", to: "a/clash")
        try scratch.write("in folder", to: "b/clash/x.txt")
        try scratch.write("hidden", to: "a/.secret")
    }

    private func check(_ items: [ComparedItem]) {
        let found = Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0.difference) })
        XCTAssertEqual(found, [
            "clash": .mismatch,
            "new folder": .onlyLeft,
            "only-left.txt": .onlyLeft,
            "sub/changed-left.txt": .leftNewer,
            "sub/deep/changed-right.txt": .rightNewer,
            "sub/only-right.txt": .onlyRight,
        ])
        XCTAssertEqual(items.first { $0.path == "new folder" }?.isDirectory, true)
    }

    func testCompareAndSyncOnThisMac() throws {
        try makeTrees()
        let left = scratch.url.appendingPathComponent("a", isDirectory: true)
        let right = scratch.url.appendingPathComponent("b", isDirectory: true)
        let items = try FolderCompare.compare(left: left, right: right, includeHidden: false)
        check(items)
        XCTAssertTrue(try FolderCompare.compare(left: left, right: right, includeHidden: true).contains { $0.path == ".secret" })

        // Left → right copies what is missing or newer on the left and leaves the rest alone.
        let toRight = items.filter { FolderCompare.copiesToRight($0, direction: .toRight) == true }
        XCTAssertEqual(toRight.map(\.path), ["new folder", "only-left.txt", "sub/changed-left.txt"])
        XCTAssertNil(FolderCompare.copiesToRight(items.first { $0.path == "sub/deep/changed-right.txt" }!, direction: .toRight))
        XCTAssertNil(FolderCompare.copiesToRight(items.first { $0.path == "clash" }!, direction: .bothWays))

        // Both ways brings the two folders in line, except for the name that clashes.
        for item in items {
            guard let way = FolderCompare.copiesToRight(item, direction: .bothWays) else { continue }
            try FolderCompare.copy(item, toRight: way, left: left, right: right, token: nil, meter: nil)
        }
        XCTAssertEqual(scratch.read("b/sub/changed-left.txt"), "left is newer and longer")
        XCTAssertEqual(scratch.read("a/sub/deep/changed-right.txt"), "right is newer")
        XCTAssertEqual(scratch.read("b/new folder/inside.txt"), "inside")
        XCTAssertEqual(scratch.read("a/sub/only-right.txt"), "only there")
        XCTAssertEqual(try FolderCompare.compare(left: left, right: right, includeHidden: false).map(\.path), ["clash"])
    }

    func testCompareAndSyncWithServer() throws {
        try makeTrees()
        let left = scratch.url.appendingPathComponent("a", isDirectory: true)
        let right = RemoteURL.make(serverID, path: scratch.url.appendingPathComponent("b").path, isDirectory: true)
        let items = try FolderCompare.compare(left: left, right: right, includeHidden: false)
        check(items)

        let meter = TransferMeter()
        for item in items {
            guard let way = FolderCompare.copiesToRight(item, direction: .bothWays) else { continue }
            try FolderCompare.copy(item, toRight: way, left: left, right: right, token: nil, meter: meter)
        }
        XCTAssertGreaterThan(meter.bytes, 0)
        XCTAssertEqual(scratch.read("b/sub/changed-left.txt"), "left is newer and longer")
        XCTAssertEqual(scratch.read("a/sub/deep/changed-right.txt"), "right is newer")
        XCTAssertEqual(scratch.read("b/new folder/inside.txt"), "inside")
        XCTAssertEqual(scratch.read("b/only-left.txt"), "only here")
        // Uploads carry a new date, yet the folders must now count as the same.
        XCTAssertEqual(try FolderCompare.compare(left: left, right: right, includeHidden: false).map(\.path), ["clash"])
    }

    func testJudgingTwoFiles() {
        let now = Date()
        func node(_ size: Int64, _ ago: TimeInterval) -> FolderCompare.Node {
            .init(name: "f", isDirectory: false, size: size, modified: now.addingTimeInterval(-ago))
        }
        // On this Mac a different date alone means a change.
        XCTAssertNil(FolderCompare.judge(node(5, 100), node(5, 101), datesMatter: true))
        XCTAssertEqual(FolderCompare.judge(node(5, 100), node(5, 500), datesMatter: true), .leftNewer)
        XCTAssertEqual(FolderCompare.judge(node(5, 900), node(5, 500), datesMatter: true), .rightNewer)
        // With a server only a different size does, and close dates do not pick a side.
        XCTAssertNil(FolderCompare.judge(node(5, 100), node(5, 90_000), datesMatter: false))
        XCTAssertEqual(FolderCompare.judge(node(5, 100), node(6, 130), datesMatter: false), .differs)
        XCTAssertEqual(FolderCompare.judge(node(5, 100), node(6, 4000), datesMatter: false), .leftNewer)
        let year: TimeInterval = 365 * 86400
        XCTAssertEqual(FolderCompare.judge(node(5, year), node(6, year + 3600), datesMatter: false), .differs)
        XCTAssertEqual(FolderCompare.judge(node(5, year + 3 * 86400), node(6, year), datesMatter: false), .rightNewer)
    }

    func testFilterMatching() {
        XCTAssertTrue(TabState.matches("Holiday Photos 2026.zip", filter: "photo"))
        XCTAssertTrue(TabState.matches("Holiday Photos 2026.zip", filter: "2026 holi"))
        XCTAssertTrue(TabState.matches("Žltý kôň.txt", filter: "zlty kon"))
        XCTAssertFalse(TabState.matches("Holiday Photos 2026.zip", filter: "photo 2025"))
        XCTAssertTrue(TabState.matches("anything", filter: "  "))
    }

    func testPlacesSurviveTheSettings() {
        let id = UUID()
        let folder = RemoteURL.make(id, path: "/var/www/my site", isDirectory: true)
        let text = AppState.text(for: folder)
        XCTAssertEqual(AppState.place(from: text, connections: [id])?.locationKey, folder.locationKey)
        XCTAssertNil(AppState.place(from: text, connections: []), "its server was removed")
        XCTAssertEqual(AppState.place(from: "/usr/local", connections: [])?.path, "/usr/local")
        XCTAssertEqual(AppState.text(for: URL(fileURLWithPath: "/usr/local", isDirectory: true)), "/usr/local")
    }
}
