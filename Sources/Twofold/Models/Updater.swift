import AppKit

/// Looks for a newer Twofold and offers to install it: download, check, replace this app, start again.
/// A copy that cannot replace itself (not signed by its developer, or in a folder it may not
/// change) offers to open the download in the browser instead.
@MainActor
enum Updater {
    private enum Keys {
        static let disabled = "updates.disabled"
        static let lastCheck = "updates.lastCheck"
        static let skipped = "updates.skippedVersion"
    }

    private static var isChecking = false

    /// The version of the running app; nil for a bare debug build, which has no bundle.
    static var currentVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    static var checksAutomatically: Bool {
        get { !UserDefaults.standard.bool(forKey: Keys.disabled) }
        set { UserDefaults.standard.set(!newValue, forKey: Keys.disabled) }
    }

    /// Called at launch: checks quietly, at most once a day, and speaks up only for a new version.
    static func checkAtLaunch() {
        guard checksAutomatically, currentVersion != nil else { return }
        if let last = UserDefaults.standard.object(forKey: Keys.lastCheck) as? Date,
           Date().timeIntervalSince(last) < 24 * 3600 { return }
        // A moment after launch, so the window is up before a dialog can appear.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { check(manual: false) }
    }

    /// `manual` is true when the user chose "Check for Updates…": then every outcome is reported.
    static func check(manual: Bool) {
        guard !isChecking else { return }
        guard let current = currentVersion else {
            if manual { Dialogs.error("This build has no version", "Updates can only be checked from the Twofold app itself.") }
            return
        }
        isChecking = true
        Task {
            defer { isChecking = false }
            let latest: Release?
            do {
                latest = try await UpdateCheck.fetchLatest()
            } catch {
                // A quiet check stays quiet when the network is down, and tries again next launch.
                if manual { Dialogs.error("Could not check for updates", error.localizedDescription) }
                return
            }
            UserDefaults.standard.set(Date(), forKey: Keys.lastCheck)

            let skipped = UserDefaults.standard.string(forKey: Keys.skipped)
            guard let latest, UpdateCheck.shouldOffer(latest, current: current, skipped: skipped, manual: manual) else {
                if manual { Dialogs.info("Twofold is up to date", "Version \(current) is the newest one.") }
                return
            }
            let obstacle = latest.download == nil
                ? "This release has no download attached."
                : SelfUpdate.obstacle(for: Bundle.main.bundleURL)
            switch Dialogs.update(version: latest.version, current: current, notes: latest.notes, obstacle: obstacle) {
            case .install:
                install(latest, current: current)
            case .download:
                NSWorkspace.shared.open(latest.download ?? latest.page)
            case .skip:
                UserDefaults.standard.set(latest.version, forKey: Keys.skipped)
            case .later:
                break
            }
        }
    }

    #if DEBUG
    /// For trying the whole installation without the dialog: `--install-latest`.
    static func debugInstallLatest() {
        isChecking = true   // keeps the check at launch from asking in the middle of it
        Task {
            guard let current = currentVersion, let latest = try? await UpdateCheck.fetchLatest() else {
                print("install: no version of this build, or no release found")
                exit(1)
            }
            if let obstacle = SelfUpdate.obstacle(for: Bundle.main.bundleURL) {
                print("install: cannot update itself: \(obstacle)")
                exit(1)
            }
            print("install: \(current) -> \(latest.version)")
            install(latest, current: current)
        }
    }
    #endif

    /// Downloads a release, checks it, puts it in this app's place and starts it.
    private static func install(_ release: Release, current: String) {
        let app = AppState.shared
        let me = Bundle.main.bundleURL
        guard let address = release.download, let team = SelfUpdate.team(of: me),
              let bundleID = Bundle.main.bundleIdentifier else {
            NSWorkspace.shared.open(release.download ?? release.page)
            return
        }
        guard app.operations.isEmpty else {
            Dialogs.error(
                "Something is still running",
                "Wait for the running transfers to finish, or cancel them, then choose Check for Updates… again."
            )
            return
        }

        let operation = app.beginOperation(
            verb: "Updating to", symbol: "arrow.down.app.fill", name: "Twofold \(release.version)", total: 3
        )
        Task {
            let work = FileManager.default.temporaryDirectory
                .appendingPathComponent("Twofold-update-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let zip = try await SelfUpdate.download(address, into: work)
                operation.completed = 1
                if operation.isCancelled { throw CancelledError() }

                let new = try await Task.detached { () -> URL in
                    let unpacked = try SelfUpdate.unpack(zip, into: work.appendingPathComponent("unpacked", isDirectory: true))
                    try SelfUpdate.verify(unpacked, team: team, bundleID: bundleID, newerThan: current)
                    return unpacked
                }.value
                operation.completed = 2
                // The last point to change one's mind: after the swap the new version is in place.
                if operation.isCancelled { throw CancelledError() }

                try await Task.detached { try SelfUpdate.swap(me, with: new) }.value
                operation.completed = 3
                try? FileManager.default.removeItem(at: work)
                app.endOperation(operation)
                #if DEBUG
                print("install: swapped, starting again")
                #endif
                do {
                    try SelfUpdate.relaunch(me)
                } catch {
                    Dialogs.info("Twofold \(release.version) is installed", "Open Twofold again to use it.")
                }
                NSApp.terminate(nil)
            } catch {
                try? FileManager.default.removeItem(at: work)
                app.endOperation(operation)
                #if DEBUG
                if CommandLine.arguments.contains("--install-latest") {
                    print("install: failed: \(error.localizedDescription)")
                    exit(1)
                }
                #endif
                if error is CancelledError { return }
                let download = Dialogs.offer(
                    "Twofold \(release.version) could not be installed",
                    "\(error.localizedDescription)\n\nNothing was changed. You can still download the new version and replace Twofold yourself.",
                    action: "Download in Browser"
                )
                if download { NSWorkspace.shared.open(address) }
            }
        }
    }
}
