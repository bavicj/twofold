import AppKit

/// Looks for a newer Twofold and offers to download it. The app is never replaced by itself:
/// "Download" opens the new version's zip in the browser.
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
            switch Dialogs.update(version: latest.version, current: current, notes: latest.notes) {
            case .download:
                NSWorkspace.shared.open(latest.download ?? latest.page)
            case .skip:
                UserDefaults.standard.set(latest.version, forKey: Keys.skipped)
            case .later:
                break
            }
        }
    }
}
