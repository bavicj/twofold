import XCTest
@testable import Twofold

/// The real thing: an ssh server on this Mac (127.0.0.1 only, on a free port, with keys made
/// for the test and thrown away afterwards), reached through /usr/bin/sftp exactly as the
/// app does it — shared background connection, login questions answered through the helper.
///
/// Opt-in, because it starts a server: TWOFOLD_SSH_TESTS=1 swift test --filter SSHIntegrationTests
/// It needs the debug build of the app (`swift build`) to act as ssh's question helper.
final class SSHIntegrationTests: XCTestCase {
    private var scratch: Scratch!
    private var daemon: Process?
    private var port = 0
    private var folder: URL!
    private let passphrase = "open sesame"

    private var helper: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/debug/Twofold").path
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TWOFOLD_SSH_TESTS"] == "1", "set TWOFOLD_SSH_TESTS=1 to run")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: helper), "run `swift build` first")
        scratch = try Scratch()
        // Socket paths must stay short, so the working folder lives directly under /tmp.
        folder = URL(fileURLWithPath: "/tmp/tf-test-\(getpid())", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        func keygen(_ name: String, passphrase: String) throws {
            let output = try Subprocess.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", passphrase, "-f", folder.appendingPathComponent(name).path])
            XCTAssertEqual(output.status, 0, output.stderr)
        }
        try keygen("host_key", passphrase: "")
        try keygen("client_key", passphrase: passphrase)
        try FileManager.default.copyItem(at: folder.appendingPathComponent("client_key.pub"), to: folder.appendingPathComponent("authorized_keys"))

        port = try Self.freePort()
        let config = """
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(folder.path)/host_key
        AuthorizedKeysFile \(folder.path)/authorized_keys
        PidFile \(folder.path)/sshd.pid
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        UsePAM no
        StrictModes no
        Subsystem sftp /usr/libexec/sftp-server
        """
        try Data(config.utf8).write(to: folder.appendingPathComponent("sshd_config"))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        process.arguments = ["-D", "-e", "-f", folder.appendingPathComponent("sshd_config").path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        daemon = process

        // Wait until it accepts connections.
        for _ in 0..<50 {
            if (try? Subprocess.run("/usr/bin/nc", ["-z", "127.0.0.1", "\(port)"]))?.status == 0 { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw XCTSkip("the test ssh server did not start (it may not be allowed to run here)")
    }

    override func tearDown() {
        daemon?.terminate()
        daemon = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        scratch = nil
    }

    private static func freePort() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw -> Bool in
                Darwin.bind(descriptor, raw, length) == 0 && getsockname(descriptor, raw, &length) == 0
            }
        }
        guard bound else { throw XCTSkip("no free port") }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    /// A client set up like the app's, but blind to the user's own keys, agent and known servers.
    private func makeClient(server: AskpassServer, name: String, handler: @escaping AuthHandler) -> SFTPClient {
        SFTPClient(
            transport: .ssh(host: "127.0.0.1", port: port, user: NSUserName(), keyFile: folder.appendingPathComponent("client_key").path),
            controlPath: folder.appendingPathComponent(name).path,
            asking: SFTPClient.Asking(server: server, helper: helper, handler: handler),
            extraOptions: [
                "UserKnownHostsFile=\(folder.path)/known_hosts",
                "GlobalKnownHostsFile=/dev/null",
                "IdentitiesOnly=yes",
                "IdentityAgent=none",
            ]
        )
    }

    func testLoginQuestionsAndSharedConnection() throws {
        let server = try XCTUnwrap(AskpassServer(directory: folder))
        defer { server.stop() }
        try scratch.write("hello", to: "site/two words.txt")
        let site = scratch.url.appendingPathComponent("site").path

        // Refusing the unknown server must stop the login.
        let refused = Log()
        let wary = makeClient(server: server, name: "c1") { prompt in
            refused.add(prompt)
            if case .hostKey = prompt { return "no" }
            return nil
        }
        XCTAssertThrowsError(try wary.list(site))
        XCTAssertEqual(refused.kinds, ["hostKey"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("known_hosts").path))

        // Accepting it, a wrong passphrase first, then the right one.
        let log = Log()
        let secret = passphrase
        let client = makeClient(server: server, name: "c2") { prompt in
            log.add(prompt)
            switch prompt {
            case .hostKey(let text):
                XCTAssertTrue(text.contains("fingerprint"), text)
                return "yes"
            case .passphrase(_, let retry):
                return retry ? secret : "wrong"
            default:
                return nil
            }
        }
        XCTAssertEqual(try client.list(site).map(\.name), ["two words.txt"])
        XCTAssertEqual(log.kinds, ["hostKey", "passphrase", "passphrase(retry)"])

        // Everything after the login rides on the shared connection: no more questions.
        let started = Date()
        let target = scratch.url.appendingPathComponent("fetched.txt")
        try client.download(site + "/two words.txt", isDirectory: false, to: target, token: nil)
        XCTAssertEqual(scratch.read("fetched.txt"), "hello")
        try client.upload(target, to: site + "/sent back.txt", token: nil)
        XCTAssertEqual(scratch.read("site/sent back.txt"), "hello")
        XCTAssertEqual(Set(try client.list(site).map(\.name)), ["two words.txt", "sent back.txt"])
        XCTAssertEqual(log.kinds.count, 3)
        print("three calls on the shared connection took \(Date().timeIntervalSince(started)) s")

        // Disconnecting closes the shared connection; the next call logs in again
        // (the server is known by now, so only the passphrase is asked).
        client.disconnect()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("c2").path))
        XCTAssertEqual(try client.homeDirectory(), NSHomeDirectory())
        XCTAssertEqual(log.kinds.suffix(2), ["passphrase", "passphrase(retry)"])
        client.disconnect()
    }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func add(_ prompt: AuthPrompt) {
        let kind: String
        switch prompt {
        case .hostKey: kind = "hostKey"
        case .password(_, let retry): kind = retry ? "password(retry)" : "password"
        case .passphrase(_, let retry): kind = retry ? "passphrase(retry)" : "passphrase"
        case .other: kind = "other"
        }
        lock.lock()
        entries.append(kind)
        lock.unlock()
    }

    var kinds: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}
