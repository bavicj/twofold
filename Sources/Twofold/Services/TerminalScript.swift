import Foundation

/// Builds the small shell script Terminal runs to log in to a server and go to a folder.
enum TerminalScript {
    /// Wraps text so a shell reads it as one word, whatever it contains.
    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The ssh command for a connection, with the same user, port and key Twofold itself uses.
    static func ssh(to connection: Connection, folder: String?) -> String {
        var words = ["exec", "/usr/bin/ssh", "-t"]
        if let port = connection.port { words += ["-p", String(port)] }
        if !connection.keyFile.isEmpty {
            words += ["-i", quote((connection.keyFile as NSString).expandingTildeInPath)]
        }
        // "--" ends the options, so a host name can never be taken for one.
        words += ["--", quote(connection.user.isEmpty ? connection.host : "\(connection.user)@\(connection.host)")]
        if let folder, !folder.isEmpty {
            // On the server: go to the folder, then start the usual login shell even if that failed.
            let remote = "cd -- \(quote(folder)) 2>/dev/null; exec \"${SHELL:-/bin/sh}\" -l"
            words.append(quote(remote))
        }
        return "#!/bin/zsh\nclear\n" + words.joined(separator: " ") + "\n"
    }
}
