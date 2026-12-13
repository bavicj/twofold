import XCTest
@testable import Twofold

/// The parts of installing an update: unpacking, checking the signature, swapping the app, starting again.
final class SelfUpdateTests: XCTestCase {
    private var scratch: Scratch!

    override func setUpWithError() throws {
        scratch = try Scratch()
    }

    override func tearDown() {
        scratch = nil
    }

    /// A folder that looks like an app, marked so the test can tell copies apart.
    private func fakeApp(_ path: String, mark: String) throws -> URL {
        try scratch.write(mark, to: path + "/Contents/mark.txt")
        try scratch.write("binary", to: path + "/Contents/MacOS/Twofold")
        return scratch.url.appendingPathComponent(path, isDirectory: true)
    }

    private func names(in path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: scratch.url.appendingPathComponent(path).path).sorted()
    }

    /// A signed, notarized Twofold on this Mac to check against: the last build, or the installed app.
    private func realApp() throws -> URL {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [
            repository.appendingPathComponent("build/next/Twofold.app"),
            repository.appendingPathComponent("build/Twofold.app"),
            URL(fileURLWithPath: "/Applications/Twofold.app"),
        ]
        for candidate in candidates where SelfUpdate.team(of: candidate) != nil {
            // A copy, so nothing here can touch the real one.
            let copy = scratch.url.appendingPathComponent("real-\(UUID().uuidString.prefix(6))/Twofold.app", isDirectory: true)
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: candidate, to: copy)
            return copy
        }
        throw XCTSkip("no Developer ID signed Twofold on this Mac to test with")
    }

    private func version(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    // MARK: Swap

    func testSwappingPutsTheNewAppInPlace() throws {
        let installed = try fakeApp("Applications/Twofold.app", mark: "old")
        try scratch.write("keep", to: "Applications/Other.app/Contents/mark.txt")
        let new = try fakeApp("download/Twofold.app", mark: "new")

        try SelfUpdate.swap(installed, with: new)

        XCTAssertEqual(scratch.read("Applications/Twofold.app/Contents/mark.txt"), "new")
        XCTAssertEqual(try names(in: "Applications"), ["Other.app", "Twofold.app"], "no leftovers, neighbours untouched")
        XCTAssertFalse(scratch.exists("download/Twofold.app"))
    }

    func testAFailedSwapLeavesTheOldAppAlone() throws {
        let installed = try fakeApp("Applications/Twofold.app", mark: "old")

        // The new version is missing.
        let missing = scratch.url.appendingPathComponent("download/Twofold.app")
        XCTAssertThrowsError(try SelfUpdate.swap(installed, with: missing))
        XCTAssertEqual(scratch.read("Applications/Twofold.app/Contents/mark.txt"), "old")
        XCTAssertEqual(try names(in: "Applications"), ["Twofold.app"])

        // The folder may not be changed.
        let new = try fakeApp("download/Twofold.app", mark: "new")
        let folder = scratch.url.appendingPathComponent("Applications").path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        XCTAssertNotNil(SelfUpdate.obstacle(for: installed))
        XCTAssertThrowsError(try SelfUpdate.swap(installed, with: new))
        XCTAssertEqual(scratch.read("Applications/Twofold.app/Contents/mark.txt"), "old")
        XCTAssertEqual(try names(in: "Applications"), ["Twofold.app"])
        XCTAssertEqual(scratch.read("download/Twofold.app/Contents/mark.txt"), "new", "the download is still there")
    }

    // MARK: Unpack

    func testUnpackingFindsTheOneApp() throws {
        let app = try fakeApp("made/Twofold.app", mark: "zipped")
        let zip = scratch.url.appendingPathComponent("update.zip")
        XCTAssertEqual(try Subprocess.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, zip.path]).status, 0)

        let unpacked = try SelfUpdate.unpack(zip, into: scratch.url.appendingPathComponent("out"))
        XCTAssertEqual(unpacked.lastPathComponent, "Twofold.app")
        XCTAssertEqual(scratch.read("out/Twofold.app/Contents/mark.txt"), "zipped")

        // Two apps, or none, are not an update.
        _ = try fakeApp("pair/One.app", mark: "1")
        _ = try fakeApp("pair/Two.app", mark: "2")
        let pair = scratch.url.appendingPathComponent("pair.zip")
        XCTAssertEqual(try Subprocess.run("/usr/bin/ditto", ["-c", "-k", scratch.url.appendingPathComponent("pair").path, pair.path]).status, 0)
        XCTAssertThrowsError(try SelfUpdate.unpack(pair, into: scratch.url.appendingPathComponent("out2")))

        let text = try scratch.write("not a zip", to: "broken.zip")
        XCTAssertThrowsError(try SelfUpdate.unpack(text, into: scratch.url.appendingPathComponent("out3")))
    }

    // MARK: Whether a copy can update itself

    func testCopiesThatCannotUpdateThemselves() throws {
        XCTAssertNotNil(SelfUpdate.obstacle(for: URL(fileURLWithPath: "/usr/local/bin/twofold")))
        XCTAssertNotNil(SelfUpdate.obstacle(for: URL(fileURLWithPath: "/private/var/folders/ab/T/AppTranslocation/1234/d/Twofold.app")))

        // Not signed: nobody to compare a download against.
        let unsigned = try fakeApp("Applications/Twofold.app", mark: "x")
        XCTAssertNil(SelfUpdate.team(of: unsigned))
        XCTAssertNotNil(SelfUpdate.obstacle(for: unsigned))

        let real = try realApp()
        XCTAssertNil(SelfUpdate.obstacle(for: real), "a signed copy in a folder it may change")
    }

    // MARK: Checking a download

    func testOnlyTheDevelopersOwnNotarizedAppPasses() throws {
        let app = try realApp()
        let team = try XCTUnwrap(SelfUpdate.team(of: app))
        let id = "app.twofold.Twofold"
        let current = try XCTUnwrap(version(of: app))

        XCTAssertNoThrow(try SelfUpdate.verify(app, team: team, bundleID: id, newerThan: "0.0.1"))

        // Not newer.
        XCTAssertThrowsError(try SelfUpdate.verify(app, team: team, bundleID: id, newerThan: current))
        XCTAssertThrowsError(try SelfUpdate.verify(app, team: team, bundleID: id, newerThan: "99.0"))
        // Somebody else's team, another app's name, or values that would break out of the check.
        XCTAssertThrowsError(try SelfUpdate.verify(app, team: "ABCDE12345", bundleID: id, newerThan: "0.0.1"))
        XCTAssertThrowsError(try SelfUpdate.verify(app, team: team, bundleID: "com.example.other", newerThan: "0.0.1"))
        XCTAssertThrowsError(try SelfUpdate.verify(app, team: "X\" or anchor apple", bundleID: id, newerThan: "0.0.1"))
        XCTAssertThrowsError(try SelfUpdate.verify(app, team: "", bundleID: id, newerThan: "0.0.1"))

        // An app Apple signed is not ours.
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        XCTAssertThrowsError(try SelfUpdate.verify(calculator, team: team, bundleID: "com.apple.calculator", newerThan: "0.0.1"))

        // An unsigned look-alike.
        let fake = try fakeApp("fake/Twofold.app", mark: "x")
        XCTAssertThrowsError(try SelfUpdate.verify(fake, team: team, bundleID: id, newerThan: "0.0.1"))

        // The real app, changed after signing: one byte more in the program, or a different Info.plist.
        let tampered = try realApp()
        let binary = tampered.appendingPathComponent("Contents/MacOS/Twofold")
        let handle = try FileHandle(forWritingTo: binary)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        XCTAssertThrowsError(try SelfUpdate.verify(tampered, team: team, bundleID: id, newerThan: "0.0.1"))

        let edited = try realApp()
        let plist = edited.appendingPathComponent("Contents/Info.plist")
        let info = try XCTUnwrap(NSMutableDictionary(contentsOf: plist))
        info["CFBundleShortVersionString"] = "99.0"
        XCTAssertTrue(info.write(to: plist, atomically: true))
        XCTAssertThrowsError(try SelfUpdate.verify(edited, team: team, bundleID: id, newerThan: "0.0.1"), "a raised version number breaks the signature")
    }

    func testARealAppSurvivesTheSwap() throws {
        let new = try realApp()
        let team = try XCTUnwrap(SelfUpdate.team(of: new))
        let installed = try fakeApp("Applications/Twofold.app", mark: "old")

        try SelfUpdate.swap(installed, with: new)
        XCTAssertNoThrow(try SelfUpdate.verify(installed, team: team, bundleID: "app.twofold.Twofold", newerThan: "0.0.1"), "still intact in its new place")
        XCTAssertFalse(scratch.exists("Applications/Twofold.app/Contents/mark.txt"))
    }

    // MARK: Starting again

    func testRelaunchWaitsUntilTheOldProcessIsGone() throws {
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["1.5"]
        try sleeper.run()

        // "touch <marker>" stands in for "open <app>".
        let marker = scratch.url.appendingPathComponent("started again")
        try SelfUpdate.relaunch(marker, afterExitOf: sleeper.processIdentifier, command: "/usr/bin/touch")

        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertFalse(scratch.exists("started again"), "not while the old process is alive")
        sleeper.waitUntilExit()

        let deadline = Date().addingTimeInterval(5)
        while !scratch.exists("started again"), Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertTrue(scratch.exists("started again"))
    }

    // MARK: The whole way, against the real release (opt-in: needs the network)

    func testInstallingTheLatestReleaseFromGitHub() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TWOFOLD_NETWORK_TESTS"] == "1", "set TWOFOLD_NETWORK_TESTS=1 to download the latest release")
        let reference = try realApp()
        let team = try XCTUnwrap(SelfUpdate.team(of: reference))

        let latest = try await UpdateCheck.fetchLatest()
        let release = try XCTUnwrap(latest)
        let address = try XCTUnwrap(release.download)
        let work = scratch.url.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        let zip = try await SelfUpdate.download(address, into: work)
        let unpacked = try SelfUpdate.unpack(zip, into: work.appendingPathComponent("unpacked"))
        try SelfUpdate.verify(unpacked, team: team, bundleID: "app.twofold.Twofold", newerThan: "0.0.1")
        XCTAssertEqual(version(of: unpacked), release.version)

        // Into the place of an "installed" older copy.
        let installed = try fakeApp("Applications/Twofold.app", mark: "old")
        try SelfUpdate.swap(installed, with: unpacked)
        XCTAssertEqual(version(of: installed), release.version)
        XCTAssertEqual(try names(in: "Applications"), ["Twofold.app"])
        XCTAssertNoThrow(try SelfUpdate.verify(installed, team: team, bundleID: "app.twofold.Twofold", newerThan: "0.0.1"))
    }
}
