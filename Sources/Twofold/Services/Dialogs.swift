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

    /// Asks how to handle names that already exist at the destination. Nil means cancel.
    static func conflict(count: Int, sample: String, destination: URL) -> ConflictPolicy? {
        let alert = NSAlert()
        let folder = destination.lastPathComponent
        alert.messageText = count == 1
            ? "“\(sample)” already exists in “\(folder)”"
            : "\(count) items already exist in “\(folder)”"
        alert.informativeText = "Keep Both adds a number to the new name. Replace moves the existing item to the Trash first."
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
}
