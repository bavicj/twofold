import AppKit

@MainActor
enum Dialogs {
    /// Asks for one line of text. Returns nil when cancelled or left empty.
    static func prompt(
        title: String,
        message: String = "",
        initial: String = "",
        confirm: String,
        selectStem: Bool = false
    ) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        if selectStem {
            // Select the name without its extension, as Finder does when renaming.
            let stemLength = ((initial as NSString).deletingPathExtension as NSString).length
            DispatchQueue.main.async {
                field.currentEditor()?.selectedRange = NSRange(location: 0, length: stemLength)
            }
        }

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    static func error(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    static func info(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    enum UpdateChoice {
        case install, download, later, skip
    }

    /// Tells about a newer version, with what changed in it. `obstacle` says why this copy
    /// cannot replace itself; nil offers to install the new version right away.
    static func update(version: String, current: String, notes: String, obstacle: String?) -> UpdateChoice {
        let alert = NSAlert()
        alert.messageText = "Twofold \(version) is available"
        if let obstacle {
            alert.informativeText = "You have version \(current). Download opens the new version in your browser; "
                + "unzip it and replace Twofold in your Applications folder.\n\nThis copy cannot update itself: \(obstacle)"
            alert.addButton(withTitle: "Download")
        } else {
            alert.informativeText = "You have version \(current). Twofold downloads the new version, checks that it comes "
                + "from the same developer and is notarized by Apple, replaces itself and starts again."
            alert.addButton(withTitle: "Install and Relaunch")
        }
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")

        if !notes.isEmpty {
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 380, height: 150)
            scroll.borderType = .bezelBorder
            if let text = scroll.documentView as? NSTextView {
                text.string = notes
                text.isEditable = false
                text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                text.textContainerInset = NSSize(width: 4, height: 6)
            }
            alert.accessoryView = scroll
        }
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: return obstacle == nil ? .install : .download
        case .alertThirdButtonReturn: return .skip
        default: return .later
        }
    }

    /// Reports a problem and offers one way out. Returns true when that was chosen.
    static func offer(_ title: String, _ detail: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Asks how to handle names that already exist at the destination. Nil means cancel.
    static func conflict(count: Int, sample: String, destination: URL) -> ConflictPolicy? {
        let alert = NSAlert()
        let isRemote = destination.isRemote
        let folder = isRemote && destination.remotePath == "/"
            ? Remotes.shared.name(for: destination.connectionID)
            : destination.lastPathComponent
        alert.messageText = count == 1
            ? "“\(sample)” already exists in “\(folder)”"
            : "\(count) items already exist in “\(folder)”"
        alert.informativeText = isRemote
            ? "Keep Both adds a number to the new name. Replace deletes the existing item on the server first; that cannot be undone."
            : "Keep Both adds a number to the new name. Replace moves the existing item to the Trash first."
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .keepBoth
        case .alertSecondButtonReturn: return .replace
        case .alertThirdButtonReturn: return .skip
        default: return nil
        }
    }

    /// Asks before something that cannot be undone. Returns true to go ahead.
    static func confirm(title: String, detail: String, confirm: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        let button = alert.addButton(withTitle: confirm)
        button.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Asks for a password or passphrase. Nil means cancelled.
    static func secret(title: String, detail: String, retry: Bool, canRemember: Bool) -> (value: String, remember: Bool)? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = retry ? "The last one was not accepted. \(detail)" : detail
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")

        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        let remember = NSButton(checkboxWithTitle: "Remember in my Keychain", target: nil, action: nil)
        let stack = NSStackView(views: canRemember ? [field, remember] : [field])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 300, height: canRemember ? 54 : 24)
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        alert.accessoryView = stack
        alert.window.initialFirstResponder = field

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return (field.stringValue, canRemember && remember.state == .on)
    }

    /// Shown the first time a server is used: ssh cannot tell whether it is the right one.
    static func trustServer(name: String, details: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Connect to “\(name)” for the first time?"
        // ssh's own text ends with the question it expects typed answers to; show the facts only.
        let facts = details
            .components(separatedBy: "Are you sure you want to continue connecting")[0]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        alert.informativeText = facts
            + "\n\nIf you expected this, connect. The server is remembered, and Twofold will warn you if it ever changes."
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
