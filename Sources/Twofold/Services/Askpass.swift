import Foundation

// ssh cannot ask its questions (password, key passphrase, "do you trust this server?")
// in a window by itself. It can run a helper program instead and read the answer from it.
// Twofold is its own helper: ssh starts a second copy of the app's program, which passes
// the question to the running app over a private socket and prints the answer.

private enum AskpassEnvironment {
    static let socket = "TWOFOLD_ASKPASS_SOCKET"
    static let token = "TWOFOLD_ASKPASS_TOKEN"
}

private func unixAddress(_ path: String) -> sockaddr_un? {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8) + [0]
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return address
}

private func readAll(_ descriptor: Int32) -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = read(descriptor, &buffer, buffer.count)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    return data
}

private func writeAll(_ descriptor: Int32, _ data: Data) {
    data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            let count = write(descriptor, raw.baseAddress! + offset, raw.count - offset)
            if count <= 0 { break }
            offset += count
        }
    }
}

/// The app's side: answers the questions ssh asks while connecting.
final class AskpassServer: @unchecked Sendable {
    let socketPath: String
    private let descriptor: Int32
    private let lock = NSLock()
    private var handlers: [String: @Sendable (String) -> String?] = [:]
    private var stopped = false

    /// Nil when the socket cannot be made (for instance when the folder's path is too long).
    init?(directory: URL) {
        socketPath = directory.appendingPathComponent("ask").path
        unlink(socketPath)
        guard var address = unixAddress(socketPath) else { return nil }
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(socketPath, 0o600) == 0, listen(descriptor, 8) == 0 else {
            close(descriptor)
            return nil
        }
        let listening = descriptor
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(listening, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    break
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    self?.serve(client)
                    close(client)
                }
            }
        }
    }

    deinit { stop() }

    func stop() {
        lock.lock()
        let alreadyStopped = stopped
        stopped = true
        lock.unlock()
        guard !alreadyStopped else { return }
        close(descriptor)
        unlink(socketPath)
    }

    /// Registers who answers for one run of ssh. The returned token is that run's secret ticket.
    func register(_ handler: @escaping @Sendable (String) -> String?) -> String {
        let token = UUID().uuidString + UUID().uuidString
        lock.lock()
        handlers[token] = handler
        lock.unlock()
        return token
    }

    func unregister(_ token: String) {
        lock.lock()
        handlers[token] = nil
        lock.unlock()
    }

    /// What a program needs in its environment so that ssh asks through this server.
    func environment(token: String, helper: String) -> [String: String] {
        [
            "SSH_ASKPASS": helper,
            "SSH_ASKPASS_REQUIRE": "force",
            AskpassEnvironment.socket: socketPath,
            AskpassEnvironment.token: token,
        ]
    }

    private func serve(_ client: Int32) {
        // Request: the token, a line break, then the question. Reply: "Y" + answer, or "N".
        let request = String(decoding: readAll(client), as: UTF8.self)
        guard let split = request.firstIndex(of: "\n") else { return }
        let token = String(request[..<split])
        let question = String(request[request.index(after: split)...])
        lock.lock()
        let handler = handlers[token]
        lock.unlock()
        if let answer = handler?(question) {
            writeAll(client, Data(("Y" + answer).utf8))
        } else {
            writeAll(client, Data("N".utf8))
        }
    }
}

/// The helper's side, run in the copy of the program that ssh starts.
enum AskpassHelper {
    /// Call first thing at launch. Does nothing in a normal start; otherwise answers and exits.
    static func runIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment[AskpassEnvironment.socket],
              let token = environment[AskpassEnvironment.token] else { return }
        let question = CommandLine.arguments.dropFirst().joined(separator: " ")

        guard var address = unixAddress(path) else { exit(1) }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { exit(1) }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { exit(1) }
        writeAll(descriptor, Data((token + "\n" + question).utf8))
        shutdown(descriptor, SHUT_WR)
        let reply = String(decoding: readAll(descriptor), as: UTF8.self)
        close(descriptor)

        guard reply.hasPrefix("Y") else { exit(1) }
        print(reply.dropFirst())
        exit(0)
    }
}
