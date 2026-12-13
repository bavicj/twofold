import XCTest
@testable import Twofold

final class BatchRenameTests: XCTestCase {
    func testReplaceText() {
        var rule = BatchRename()
        rule.find = "img"
        rule.replacement = "Photo"
        XCTAssertEqual(rule.name(for: "IMG_0012.JPG", index: 0, isDirectory: false), "Photo_0012.JPG")
        rule.ignoreCase = false
        XCTAssertEqual(rule.name(for: "IMG_0012.JPG", index: 0, isDirectory: false), "IMG_0012.JPG")
        rule.find = ""
        XCTAssertEqual(rule.name(for: "a.txt", index: 0, isDirectory: false), "a.txt")
    }

    func testAddText() {
        var rule = BatchRename()
        rule.mode = .add
        rule.addition = " (old)"
        XCTAssertEqual(rule.name(for: "report.final.pdf", index: 0, isDirectory: false), "report.final (old).pdf")
        XCTAssertEqual(rule.name(for: "v1.2", index: 0, isDirectory: true), "v1.2 (old)", "a folder has no extension")
        rule.addAtEnd = false
        rule.addition = "2026-"
        XCTAssertEqual(rule.name(for: "report.pdf", index: 0, isDirectory: false), "2026-report.pdf")
    }

    func testNameAndNumber() {
        var rule = BatchRename()
        rule.mode = .number
        rule.base = "Photo "
        rule.start = 9
        XCTAssertEqual(rule.name(for: "a.jpg", index: 0, isDirectory: false), "Photo 09.jpg")
        XCTAssertEqual(rule.name(for: "b.jpg", index: 1, isDirectory: false), "Photo 10.jpg")
        rule.digits = 4
        XCTAssertEqual(rule.name(for: "notes", index: 3, isDirectory: false), "Photo 0012")
    }

    func testProblems() {
        func problem(_ old: [String], _ new: [String], others: Set<String> = [], caseSensitive: Bool = false) -> String? {
            BatchRename.problem(old: old, new: new, others: others, caseSensitive: caseSensitive)
        }
        XCTAssertNil(problem(["a", "b"], ["c", "d"]))
        XCTAssertNotNil(problem(["a", "b"], ["a", "b"]), "nothing changes")
        XCTAssertNotNil(problem(["a", "b"], ["c", "c"]), "same name twice")
        XCTAssertNotNil(problem(["a", "b"], ["c", ""]))
        XCTAssertNotNil(problem(["a", "b"], ["c", "x/y"]))
        XCTAssertNotNil(problem(["a", "b"], ["c", "d"], others: ["D"]), "taken, on a disk that ignores case")
        XCTAssertNil(problem(["a", "b"], ["c", "d"], others: ["D"], caseSensitive: true))
        XCTAssertNil(problem(["a", "b"], ["b", "a"]), "a swap is fine")
        XCTAssertNotNil(problem(["a", "b"], ["b", "b"]), "one unchanged, the other lands on it")
    }

    func testStepsOnDisk() throws {
        let scratch = try Scratch()
        for name in ["1.txt", "2.txt", "3.txt"] { try scratch.write("was \(name)", to: name) }

        // Shifting the numbers by one: each new name is still held by a neighbour.
        let old = ["1.txt", "2.txt", "3.txt"], new = ["2.txt", "3.txt", "4.txt"]
        XCTAssertNil(BatchRename.problem(old: old, new: new, others: [], caseSensitive: false))
        let steps = BatchRename.steps(old: old, new: new, caseSensitive: false)
        XCTAssertEqual(steps.count, 6, "through temporary names")
        for step in steps {
            try FileManager.default.moveItem(
                at: scratch.url.appendingPathComponent(step.from), to: scratch.url.appendingPathComponent(step.to)
            )
        }
        XCTAssertFalse(scratch.exists("1.txt"))
        XCTAssertEqual(scratch.read("2.txt"), "was 1.txt")
        XCTAssertEqual(scratch.read("3.txt"), "was 2.txt")
        XCTAssertEqual(scratch.read("4.txt"), "was 3.txt")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch.url.path).count, 3, "nothing left parked")

        // No overlap: straight renames, and unchanged names are left out.
        let direct = BatchRename.steps(old: ["a", "b", "c"], new: ["x", "b", "z"], caseSensitive: true)
        XCTAssertEqual(direct.map(\.from), ["a", "c"])
        XCTAssertEqual(direct.map(\.to), ["x", "z"])
    }
}
