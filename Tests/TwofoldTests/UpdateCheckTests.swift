import XCTest
@testable import Twofold

final class UpdateCheckTests: XCTestCase {
    func testComparingVersions() {
        XCTAssertEqual(UpdateCheck.compare("0.10.0", "0.9.2"), .orderedDescending)
        XCTAssertEqual(UpdateCheck.compare("0.3.0", "0.3"), .orderedSame)
        XCTAssertEqual(UpdateCheck.compare("v1.0", "1.0.0"), .orderedSame)
        XCTAssertEqual(UpdateCheck.compare("0.3.0", "0.3.1"), .orderedAscending)
        XCTAssertEqual(UpdateCheck.compare("1.0.0-beta", "1.0.0"), .orderedSame)
        XCTAssertEqual(UpdateCheck.compare("2", "10"), .orderedAscending)
    }

    private let answer = """
    {
      "tag_name": "v0.4.0",
      "html_url": "https://github.com/bavicj/twofold/releases/tag/v0.4.0",
      "draft": false,
      "prerelease": false,
      "body": "  Check for updates.\\n\\nSmaller fixes.  ",
      "assets": [
        {"name": "notes.txt", "browser_download_url": "https://github.com/bavicj/twofold/releases/download/v0.4.0/notes.txt"},
        {"name": "Twofold-0.4.0.zip", "browser_download_url": "https://github.com/bavicj/twofold/releases/download/v0.4.0/Twofold-0.4.0.zip"}
      ]
    }
    """

    func testReadingARelease() throws {
        let release = try XCTUnwrap(UpdateCheck.parse(Data(answer.utf8)))
        XCTAssertEqual(release.version, "0.4.0")
        XCTAssertEqual(release.notes, "Check for updates.\n\nSmaller fixes.")
        XCTAssertEqual(release.page.absoluteString, "https://github.com/bavicj/twofold/releases/tag/v0.4.0")
        XCTAssertEqual(release.download?.lastPathComponent, "Twofold-0.4.0.zip")

        // Without a zip, Download leads to the release's page.
        let bare = try XCTUnwrap(UpdateCheck.parse(Data(#"{"tag_name": "1.2"}"#.utf8)))
        XCTAssertEqual(bare.version, "1.2")
        XCTAssertNil(bare.download)
        XCTAssertEqual(bare.page, UpdateCheck.releasesPage())

        XCTAssertNil(UpdateCheck.parse(Data(#"{"message": "Not Found"}"#.utf8)))
        XCTAssertNil(UpdateCheck.parse(Data(#"{"tag_name": "v9.0", "prerelease": true}"#.utf8)))
        XCTAssertNil(UpdateCheck.parse(Data(#"{"tag_name": "nightly"}"#.utf8)))
        XCTAssertNil(UpdateCheck.parse(Data("<html>".utf8)))
    }

    func testOnlyGitHubAddressesAreOpened() throws {
        XCTAssertNotNil(UpdateCheck.trusted("https://github.com/bavicj/twofold/releases/download/v1/a.zip"))
        XCTAssertNotNil(UpdateCheck.trusted("https://objects.githubusercontent.com/x"))
        XCTAssertNil(UpdateCheck.trusted("http://github.com/bavicj/twofold/a.zip"), "not encrypted")
        XCTAssertNil(UpdateCheck.trusted("https://github.com.evil.example/a.zip"))
        XCTAssertNil(UpdateCheck.trusted("https://evilgithub.com/a.zip"))
        XCTAssertNil(UpdateCheck.trusted("file:///Applications/Calculator.app"))
        XCTAssertNil(UpdateCheck.trusted(nil))

        // A release pointing somewhere else is still offered, but Download goes to GitHub.
        let odd = answer.replacingOccurrences(of: "https://github.com/bavicj/twofold/releases/download/v0.4.0/Twofold-0.4.0.zip", with: "https://example.com/Twofold.zip")
        let release = try XCTUnwrap(UpdateCheck.parse(Data(odd.utf8)))
        XCTAssertNil(release.download)
        XCTAssertEqual(release.page.host, "github.com")
    }

    func testWhenAReleaseIsOffered() {
        let release = Release(version: "0.4.0", notes: "", page: UpdateCheck.releasesPage(), download: nil)
        XCTAssertTrue(UpdateCheck.shouldOffer(release, current: "0.3.0", skipped: nil, manual: false))
        XCTAssertFalse(UpdateCheck.shouldOffer(release, current: "0.4.0", skipped: nil, manual: true), "already running it")
        XCTAssertFalse(UpdateCheck.shouldOffer(release, current: "0.5.0", skipped: nil, manual: true), "running something newer")
        XCTAssertFalse(UpdateCheck.shouldOffer(release, current: "0.3.0", skipped: "0.4.0", manual: false), "skipped")
        XCTAssertTrue(UpdateCheck.shouldOffer(release, current: "0.3.0", skipped: "0.4.0", manual: true), "asked for by hand")
        XCTAssertTrue(UpdateCheck.shouldOffer(release, current: "0.3.0", skipped: "0.3.5", manual: false), "an older skip does not hide a newer version")
    }
}
