import XCTest
@testable import Twofold

@MainActor
final class TabStateTests: XCTestCase {
    private var root: URL!
    private let fileManager = FileManager.default

    override func setUp() async throws {
        root = fileManager.temporaryDirectory.appendingPathComponent("twofold-tabs-\(UUID().uuidString)")
        try fileManager.createDirectory(at: root.appendingPathComponent("docs/deep"), withIntermediateDirectories: true)
        try "a".write(to: root.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)
        try "b".write(to: root.appendingPathComponent(".secret"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        try fileManager.removeItem(at: root)
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting until \(what)")
    }

    func testListsFolderAndHidesHiddenFiles() async throws {
        let tab = TabState(url: root, showHidden: false)
        try await waitUntil("the folder is listed") { tab.items.count == 2 }
        XCTAssertEqual(tab.items.map(\.name), ["docs", "readme.txt"])

        tab.setShowHidden(true)
        XCTAssertEqual(tab.items.map(\.name), ["docs", ".secret", "readme.txt"])
    }

    func testNavigationHistoryAndSelectionWhenGoingUp() async throws {
        let tab = TabState(url: root, showHidden: false)
        try await waitUntil("the folder is listed") { tab.items.count == 2 }
        XCTAssertFalse(tab.canGoBack)

        tab.navigate(to: root.appendingPathComponent("docs"))
        try await waitUntil("docs is listed") { tab.items.map(\.name) == ["deep"] }
        XCTAssertTrue(tab.canGoBack)
        XCTAssertEqual(tab.title, "docs")

        tab.goUp()
        try await waitUntil("the parent is listed") { tab.items.count == 2 }
        // The folder we came from is selected, so the cursor stays where it was.
        XCTAssertEqual(tab.selection.map(\.lastPathComponent), ["docs"])

        tab.goBack()
        try await waitUntil("docs is listed again") { tab.items.map(\.name) == ["deep"] }
        XCTAssertTrue(tab.canGoForward)

        tab.goForward()
        try await waitUntil("the parent is listed again") { tab.items.count == 2 }
        XCTAssertFalse(tab.canGoForward)
    }

    func testSortingByNameDescendingKeepsFoldersFirst() async throws {
        try "c".write(to: root.appendingPathComponent("zebra.txt"), atomically: true, encoding: .utf8)
        let tab = TabState(url: root, showHidden: false)
        try await waitUntil("the folder is listed") { tab.items.count == 3 }
        tab.setSort(.name, ascending: false)
        XCTAssertEqual(tab.items.map(\.name), ["docs", "zebra.txt", "readme.txt"])
    }

    func testRefreshesWhenTheFolderChangesOnDisk() async throws {
        let tab = TabState(url: root, showHidden: false)
        try await waitUntil("the folder is listed") { tab.items.count == 2 }

        try "new".write(to: root.appendingPathComponent("added.txt"), atomically: true, encoding: .utf8)
        try await waitUntil("the new file shows up") { tab.items.contains { $0.name == "added.txt" } }
    }

    func testUnreadableFolderReportsAnError() async throws {
        let tab = TabState(url: root.appendingPathComponent("missing"), showHidden: false)
        try await waitUntil("the error is reported") { tab.errorMessage != nil }
        XCTAssertTrue(tab.items.isEmpty)
    }
}
