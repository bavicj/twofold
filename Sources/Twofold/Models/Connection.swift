import Foundation

enum RemoteProtocol: String, Codable, CaseIterable, Identifiable {
    case sftp, ftp, ftps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sftp: return "SFTP"
        case .ftp: return "FTP"
        case .ftps: return "FTP with TLS"
        }
    }

    var defaultPort: Int { self == .sftp ? 22 : 21 }
}

/// A saved server. The password is never part of it: it lives in the Keychain.
struct Connection: Identifiable, Codable, Hashable {
    var id = UUID()
    var name = ""
    var kind = RemoteProtocol.sftp
    var host = ""
    /// Nil means the protocol's usual port (and, for SFTP, whatever ~/.ssh/config says).
    var port: Int?
    var user = ""
    /// Folder to show after connecting; empty means the folder the server starts in.
    var startPath = ""
    /// SFTP only: a private key file to use instead of the keys ssh would pick itself.
    var keyFile = ""

    var displayName: String { name.isEmpty ? host : name }

    /// "sftp://user@host:port", for tooltips.
    var summary: String {
        var text = (kind == .sftp ? "sftp" : "ftp") + "://"
        if !user.isEmpty { text += user + "@" }
        text += host
        if let port { text += ":\(port)" }
        return text
    }
}

/// Folders and files on a server are addressed as `twofold-remote://<connection id>/<path>`.
/// Real folders end in "/", everything else (files and links) does not.
enum RemoteURL {
    static let scheme = "twofold-remote"

    static func make(_ id: UUID, path: String, isDirectory: Bool) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = id.uuidString.lowercased()
        var clean = normalize(path)
        if isDirectory, clean != "/" { clean += "/" }
        components.path = clean
        return components.url ?? URL(string: "\(scheme)://\(id.uuidString.lowercased())/")!
    }

    /// An absolute path without "." and ".." parts, doubled or trailing slashes.
    static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    static func join(_ folder: String, _ name: String) -> String {
        folder == "/" ? "/" + name : folder + "/" + name
    }
}

extension URL {
    var isRemote: Bool { scheme == RemoteURL.scheme }

    var connectionID: UUID? {
        isRemote ? host.flatMap { UUID(uuidString: $0) } : nil
    }

    /// The path on the server, without a trailing slash.
    var remotePath: String { RemoteURL.normalize(path) }

    /// Identifies a place regardless of how its URL is spelled.
    var locationKey: String {
        isRemote ? "\(host ?? ""):\(remotePath)" : standardizedFileURL.path
    }

    /// The URL in the form a tab keeps for the folder it shows.
    var asLocation: URL {
        guard let id = connectionID else { return standardizedFileURL }
        return RemoteURL.make(id, path: path, isDirectory: true)
    }

    var parentLocation: URL {
        guard let id = connectionID else { return deletingLastPathComponent() }
        let path = remotePath
        guard path != "/" else { return asLocation }
        return RemoteURL.make(id, path: (path as NSString).deletingLastPathComponent, isDirectory: true)
    }

    /// An item inside this folder.
    func child(_ name: String, isDirectory: Bool) -> URL {
        guard let id = connectionID else { return appendingPathComponent(name, isDirectory: isDirectory) }
        return RemoteURL.make(id, path: RemoteURL.join(remotePath, name), isDirectory: isDirectory)
    }
}
