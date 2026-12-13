import Foundation

/// Files opened from a server are copies on this Mac. This keeps an eye on those copies
/// and sends each one back to its server whenever it is saved.
@MainActor
final class RemoteEdits {
    /// What a file looked like at one moment; a change in it means the file was saved.
    struct Stamp: Equatable {
        let modified: Date
        let size: Int64

        init?(of url: URL) {
            // Asked from the file system each time: a URL would hand back what it remembered.
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let modified = attributes[.modificationDate] as? Date else { return nil }
            self.modified = modified
            size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        }
    }

    private struct Session {
        let remote: URL
        let local: URL
        /// The copy as it was last downloaded or uploaded.
        var synced: Stamp?
        /// A change seen at the last look; uploading waits until it stops changing.
        var settling: Stamp?
        var isUploading = false
    }

    private var sessions: [Session] = []
    private var timer: Timer?
    /// Sends one saved copy back. Returns an error message, or nil when it worked.
    private let upload: (_ local: URL, _ remote: URL) async -> String?
    private let failed: (_ local: URL, _ remote: URL, _ message: String) -> Void

    init(
        upload: @escaping (_ local: URL, _ remote: URL) async -> String?,
        failed: @escaping (_ local: URL, _ remote: URL, _ message: String) -> Void
    ) {
        self.upload = upload
        self.failed = failed
    }

    /// Starts watching a freshly downloaded copy.
    func track(remote: URL, local: URL) {
        sessions.removeAll { $0.remote == remote }
        sessions.append(Session(remote: remote, local: local, synced: Stamp(of: local)))
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.check() }
            }
        }
    }

    /// Looks at every copy once. A copy that changed, and has stopped changing, is sent back.
    func check() {
        for index in sessions.indices where !sessions[index].isUploading {
            guard let now = Stamp(of: sessions[index].local), now != sessions[index].synced else {
                sessions[index].settling = nil
                continue
            }
            guard sessions[index].settling == now else {
                // Seen for the first time, or still being written: look again next time.
                sessions[index].settling = now
                continue
            }
            sessions[index].settling = nil
            sessions[index].isUploading = true
            let session = sessions[index]
            Task {
                let message = await upload(session.local, session.remote)
                if let position = sessions.firstIndex(where: { $0.remote == session.remote && $0.local == session.local }) {
                    // Even after a failure the copy counts as handled, so it is not retried every second;
                    // the next save tries again.
                    sessions[position].synced = now
                    sessions[position].isUploading = false
                }
                if let message { failed(session.local, session.remote, message) }
            }
        }
    }

    /// The copies that were saved but have not reached their server yet. For use when quitting.
    func unsent() -> [(local: URL, remote: URL)] {
        sessions
            .filter { session in
                guard let now = Stamp(of: session.local) else { return false }
                return now != session.synced && !session.isUploading
            }
            .map { ($0.local, $0.remote) }
    }
}
