import Foundation
import Security

/// Replaces the running app with a newer version from a release: download, unpack, check, swap, start again.
/// Nothing is swapped unless the download is signed by the same developer as the running app and
/// notarized by Apple. Everything except `download` blocks, so call it from a background thread.
enum SelfUpdate {
    /// The largest download this will accept; Twofold is a few megabytes.
    static let sizeLimit: Int64 = 200 * 1024 * 1024

    // MARK: Whether it can be done

    /// The developer team that signed an app, read from its code signature. Nil for an unsigned or ad-hoc build.
    static func team(of app: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &information) == errSecSuccess,
              let values = information as? [String: Any] else { return nil }
        return values[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Why the app at `app` cannot replace itself, or nil when it can.
    static func obstacle(for app: URL) -> String? {
        guard app.pathExtension == "app" else { return "This copy of Twofold is not an app bundle." }
        if app.path.contains("/AppTranslocation/") {
            return "macOS is running Twofold from a temporary place. Move it to your Applications folder first."
        }
        guard team(of: app) != nil else { return "This copy of Twofold is not signed by its developer." }
        let folder = app.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: folder), FileManager.default.isDeletableFile(atPath: app.path) else {
            return "Twofold may not change the folder it is in (\(folder))."
        }
        return nil
    }

    // MARK: Download

    /// Fetches the release's zip into `folder` and returns where it is.
    static func download(_ address: URL, into folder: URL) async throws -> URL {
        var request = URLRequest(url: address)
        request.timeoutInterval = 60
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Twofold", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        let (temporary, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw OperationError(message: "The download failed (GitHub answered \(status)).")
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0, size <= sizeLimit else {
            throw OperationError(message: "The download has an unexpected size (\(size) bytes).")
        }
        let zip = folder.appendingPathComponent("update.zip")
        try FileManager.default.moveItem(at: temporary, to: zip)
        return zip
    }

    // MARK: Unpack and check

    /// Unpacks the zip into `folder` and returns the one app inside it.
    static func unpack(_ zip: URL, into folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let result = try Subprocess.run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path])
        guard result.status == 0 else {
            throw OperationError(message: "The download could not be unpacked.")
        }
        let apps = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            .filter { $0.pathExtension == "app" }
        guard apps.count == 1, let app = apps.first else {
            throw OperationError(message: "The download does not hold exactly one app.")
        }
        let values = try app.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values.isSymbolicLink != true, values.isDirectory == true else {
            throw OperationError(message: "The download does not hold a real app.")
        }
        return app
    }

    /// Checks that an unpacked app is what it should be before it is allowed to replace anything:
    /// intact, signed with a Developer ID certificate of `team`, the expected app, newer than
    /// `currentVersion`, and accepted by macOS (notarized).
    static func verify(_ app: URL, team: String, bundleID: String, newerThan currentVersion: String) throws {
        // Both values go into the requirement text below, so they must be plain.
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
        guard !team.isEmpty, team.unicodeScalars.allSatisfy(plain.contains),
              !bundleID.isEmpty, bundleID.unicodeScalars.allSatisfy(plain.contains) else {
            throw OperationError(message: "This copy of Twofold cannot tell who signed it.")
        }

        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw OperationError(message: "The downloaded app has no signature that can be read.")
        }
        // Apple's own wording for "a Developer ID Application certificate of this team".
        let text = """
        anchor apple generic and identifier "\(bundleID)" \
        and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists \
        and certificate leaf[subject.OU] = "\(team)"
        """
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw OperationError(message: "The signature check could not be set up.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        var failure: Unmanaged<CFError>?
        guard SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &failure) == errSecSuccess else {
            let reason = failure.map { CFErrorCopyDescription($0.takeRetainedValue()) as String } ?? "unknown reason"
            throw OperationError(message: "The downloaded app is not signed by the developer of this copy of Twofold, or it was changed after signing (\(reason)).")
        }

        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == bundleID,
              let version = info["CFBundleShortVersionString"] as? String else {
            throw OperationError(message: "The downloaded app is not Twofold.")
        }
        guard UpdateCheck.compare(version, currentVersion) == .orderedDescending else {
            throw OperationError(message: "The downloaded app (\(version)) is not newer than this one (\(currentVersion)).")
        }

        let gatekeeper = try Subprocess.run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path])
        guard gatekeeper.status == 0 else {
            throw OperationError(message: "macOS does not accept the downloaded app (it is not notarized).")
        }
    }

    // MARK: Swap

    /// Puts `new` in the place of `current`. If that fails half way, the old app is put back.
    static func swap(_ current: URL, with new: URL) throws {
        let fileManager = FileManager.default
        let folder = current.deletingLastPathComponent()
        let tag = UUID().uuidString.prefix(8)
        // First next to the old app, so the exchange itself is two quick renames on one volume.
        let staged = folder.appendingPathComponent(".\(current.lastPathComponent).update-\(tag)")
        let retired = folder.appendingPathComponent(".\(current.lastPathComponent).old-\(tag)")

        do {
            try fileManager.moveItem(at: new, to: staged)
        } catch {
            try? fileManager.removeItem(at: staged)
            throw OperationError(message: "The new version could not be put next to the old one: \(error.localizedDescription)")
        }
        do {
            try fileManager.moveItem(at: current, to: retired)
        } catch {
            try? fileManager.removeItem(at: staged)
            throw OperationError(message: "The old version could not be moved aside: \(error.localizedDescription)")
        }
        do {
            try fileManager.moveItem(at: staged, to: current)
        } catch {
            // Back to how it was.
            try? fileManager.moveItem(at: retired, to: current)
            try? fileManager.removeItem(at: staged)
            throw OperationError(message: "The new version could not take the old one's place: \(error.localizedDescription)")
        }
        // The old version is still running from here until the app quits; removing its files is fine.
        try? fileManager.removeItem(at: retired)
    }

    // MARK: Start again

    /// Starts a small watcher that waits for this process to end and then runs `command` with `argument`.
    /// With the defaults it opens the app again. Call it right before quitting.
    static func relaunch(
        _ app: URL, afterExitOf pid: Int32 = ProcessInfo.processInfo.processIdentifier,
        command: String = "/usr/bin/open"
    ) throws {
        let watcher = Process()
        watcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The values travel as arguments, never inside the script text, so no path can change what runs.
        watcher.arguments = [
            "-c",
            #"while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done; exec "$2" "$3""#,
            "twofold-relaunch", String(pid), command, app.path,
        ]
        watcher.standardInput = FileHandle.nullDevice
        watcher.standardOutput = FileHandle.nullDevice
        watcher.standardError = FileHandle.nullDevice
        try watcher.run()
    }
}
