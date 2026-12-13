import AppKit
import UniformTypeIdentifiers

/// The other apps Twofold hands work to: a terminal for "Open in Terminal" and an editor for F4.
enum ExternalApps {
    /// A terminal Twofold knows how to drive.
    enum Terminal: String, CaseIterable, Identifiable {
        case terminal = "com.apple.Terminal"
        case iterm = "com.googlecode.iterm2"

        var id: String { rawValue }

        var name: String {
            switch self {
            case .terminal: return "Terminal"
            case .iterm: return "iTerm"
            }
        }

        /// Where the app is, or nil when it is not installed.
        var url: URL? {
            if self == .terminal {
                return URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            }
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: rawValue)
        }

        static var installed: [Terminal] { allCases.filter { $0.url != nil } }
    }

    /// Apps that say they can open plain text, by name. These are offered as editors.
    static func editors() -> [URL] {
        var seen = Set<String>()
        return NSWorkspace.shared.urlsForApplications(toOpen: .plainText)
            .filter { seen.insert(name(of: $0).lowercased()).inserted }
            .sorted { name(of: $0).localizedStandardCompare(name(of: $1)) == .orderedAscending }
    }

    static func name(of app: URL) -> String {
        let name = FileManager.default.displayName(atPath: app.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func icon(of app: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }

    /// The AppleScript that has iTerm open a window running one program.
    /// A script file handed to iTerm like a document is not run straight away, so iTerm is told in its own language instead.
    static func itermScript(running program: String) -> String {
        let escaped = program
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        tell application id "com.googlecode.iterm2"
            activate
            create window with default profile command "\(escaped)"
        end tell
        """
    }

    /// Runs a program in a new iTerm window. Returns what went wrong, or nil.
    @MainActor
    static func runInITerm(_ program: String) -> String? {
        var failure: NSDictionary?
        NSAppleScript(source: itermScript(running: program))?.executeAndReturnError(&failure)
        guard let failure else { return nil }
        let code = failure[NSAppleScript.errorNumber] as? Int ?? 0
        if code == -1743 || code == -1744 {
            return "macOS has not allowed Twofold to control iTerm. Allow it in System Settings › Privacy & Security › Automation, then try again."
        }
        return failure[NSAppleScript.errorMessage] as? String ?? "iTerm did not answer (error \(code))."
    }
}
