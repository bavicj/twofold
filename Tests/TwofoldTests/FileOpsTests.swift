import XCTest
@testable import Twofold

final class FileOpsTests: XCTestCase {
    private var root: URL!
    private var a: URL!
    private var b: URL!
    private let fileManager = FileManager.default

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory.appendingPathComponent("twofold-tests-\(UUID().uuidString)")
        a = root.appendingPathComponent("a")
        b = root.appendingPathComponent("b")
        try fileManager.createDirectory(at: a, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: b, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try fileManager.removeItem(at: root)
    }

    @discardableResult
    private func write(_ text: String, to url: URL) throws -> URL {
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func read(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private func exists(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.path)
    }

    func testCopyKeepsTheSource() throws {
        let source = try write("one", to: a.appendingPathComponent("note.txt"))
        try FileOps.perform(.copy, source: source, into: b, policy: .keepBoth)
        XCTAssertTrue(exists(source))
        XCTAssertEqual(try read(b.appendingPathComponent("note.txt")), "one")
    }

    func testMoveRemovesTheSource() throws {
        let source = try write("one", to: a.appendingPathComponent("note.txt"))
        try FileOps.perform(.move, source: source, into: b, policy: .keepBoth)
        XCTAssertFalse(exists(source))
        XCTAssertEqual(try read(b.appendingPathComponent("note.txt")), "one")
    }

    func testCopyFolderWithContents() throws {
        let folder = a.appendingPathComponent("docs")
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try write("deep", to: folder.appendingPathComponent("inner.txt"))
        try FileOps.perform(.copy, source: folder, into: b, policy: .keepBoth)
        XCTAssertEqual(try read(b.appendingPathComponent("docs/inner.txt")), "deep")
    }

    func testKeepBothAddsANumber() throws {
        let source = try write("new", to: a.appendingPathComponent("note.txt"))
        try write("old", to: b.appendingPathComponent("note.txt"))
        try FileOps.perform(.copy, source: source, into: b, policy: .keepBoth)
        XCTAssertEqual(try read(b.appendingPathComponent("note.txt")), "old")
        XCTAssertEqual(try read(b.appendingPathComponent("note 2.txt")), "new")
    }

    func testSkipLeavesTheExistingItem() throws {
        let source = try write("new", to: a.appendingPathComponent("note.txt"))
        try write("old", to: b.appendingPathComponent("note.txt"))
        try FileOps.perform(.move, source: source, into: b, policy: .skip)
        XCTAssertTrue(exists(source))
        XCTAssertEqual(try read(b.appendingPathComponent("note.txt")), "old")
    }

    func testCopyIntoTheSameFolderDuplicates() throws {
        let source = try write("one", to: a.appendingPathComponent("note.txt"))
        try FileOps.perform(.copy, source: source, into: a, policy: .skip)
        XCTAssertEqual(try read(a.appendingPathComponent("note 2.txt")), "one")
    }

    func testMoveIntoTheSameFolderDoesNothing() throws {
        let source = try write("one", to: a.appendingPathComponent("note.txt"))
        try FileOps.perform(.move, source: source, into: a, policy: .replace)
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: a.path), ["note.txt"])
    }

    func testFolderCannotGoIntoItself() throws {
        let inner = a.appendingPathComponent("inner")
        try fileManager.createDirectory(at: inner, withIntermediateDirectories: true)
        XCTAssertThrowsError(try FileOps.perform(.copy, source: a, into: inner, policy: .keepBoth))
        XCTAssertThrowsError(try FileOps.perform(.move, source: a, into: a, policy: .keepBoth))
    }

    func testSameFolderSeenThroughASymlink() throws {
        // The folder reached through a link is still the same folder.
        let link = root.appendingPathComponent("link-to-a")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: a)
        let source = try write("one", to: a.appendingPathComponent("note.txt"))
        XCTAssertTrue(FileOps.sameFolder(link, a))

        try FileOps.perform(.move, source: source, into: link, policy: .keepBoth)
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: a.path), ["note.txt"])

        // A link to a folder can still be copied into that folder.
        try FileOps.perform(.copy, source: link, into: a, policy: .keepBoth)
        XCTAssertTrue(exists(a.appendingPathComponent("link-to-a")))
    }

    func testUniqueNameWithoutExtension() throws {
        try fileManager.createDirectory(at: a.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: a.appendingPathComponent("docs 2"), withIntermediateDirectories: true)
        XCTAssertEqual(FileOps.uniqueURL(for: a.appendingPathComponent("docs")).lastPathComponent, "docs 3")
    }

    func testIsInside() {
        XCTAssertTrue(FileOps.isInside(URL(fileURLWithPath: "/a/b/c"), ancestor: URL(fileURLWithPath: "/a/b")))
        XCTAssertTrue(FileOps.isInside(URL(fileURLWithPath: "/a/b"), ancestor: URL(fileURLWithPath: "/a/b")))
        XCTAssertFalse(FileOps.isInside(URL(fileURLWithPath: "/a/bc"), ancestor: URL(fileURLWithPath: "/a/b")))
        XCTAssertTrue(FileOps.isInside(URL(fileURLWithPath: "/a"), ancestor: URL(fileURLWithPath: "/")))
    }

    func testListingReadsAttributesAndSortsFoldersFirst() throws {
        try write("12345", to: a.appendingPathComponent("b.txt"))
        try write("1", to: a.appendingPathComponent("a.txt"))
        try write("", to: a.appendingPathComponent(".hidden"))
        try fileManager.createDirectory(at: a.appendingPathComponent("zeta"), withIntermediateDirectories: true)

        let urls = try fileManager.contentsOfDirectory(
            at: a, includingPropertiesForKeys: FileItem.resourceKeys, options: []
        )
        let items = urls.map { FileItem(url: $0) }

        let byName = FileItem.sorted(items, by: .name, ascending: true)
        XCTAssertEqual(byName.map(\.name), ["zeta", ".hidden", "a.txt", "b.txt"])
        XCTAssertTrue(byName[0].isBrowsable)
        XCTAssertNil(byName[0].size)
        XCTAssertTrue(byName[1].isHidden)

        let bySizeDescending = FileItem.sorted(items, by: .size, ascending: false)
        XCTAssertEqual(bySizeDescending.map(\.name), ["zeta", "b.txt", "a.txt", ".hidden"])
        XCTAssertEqual(bySizeDescending[1].size, 5)
    }
}
