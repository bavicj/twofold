import Foundation

/// Lets a running transfer be stopped: cancelling ends the helper program that is doing the work.
final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = process
        lock.unlock()
        running?.terminate()
    }

    /// Remembers the program to stop. Returns false when already cancelled.
    fileprivate func attach(_ process: Process?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        self.process = process
        return !cancelled
    }
}

struct CancelledError: LocalizedError {
    var errorDescription: String? { "Cancelled." }
}

/// Runs a command-line program and collects what it prints.
enum Subprocess {
    struct Output {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    private static let ignoreBrokenPipes: Void = {
        // Writing to a program that has already quit must fail quietly, not kill the app.
        signal(SIGPIPE, SIG_IGN)
    }()

    static func run(
        _ executable: String,
        _ arguments: [String],
        input: String = "",
        environment: [String: String] = [:],
        currentDirectory: URL? = nil,
        token: CancelToken? = nil,
        onStdout: (@Sendable (String) -> Void)? = nil,
        onStderr: (@Sendable (String) -> Void)? = nil
    ) throws -> Output {
        _ = ignoreBrokenPipes

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        if let token, !token.attach(process) { throw CancelledError() }
        defer { _ = token?.attach(nil) }
        try process.run()

        // Feed the input and drain both outputs at the same time, so no pipe fills up and stalls.
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        var outData = Data(), errData = Data()
        queue.async(group: group) {
            try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        queue.async(group: group) { outData = drain(stdout.fileHandleForReading, onStdout) }
        queue.async(group: group) { errData = drain(stderr.fileHandleForReading, onStderr) }
        group.wait()
        process.waitUntilExit()

        if token?.isCancelled == true { throw CancelledError() }
        return Output(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }

    /// Reads everything a program prints, passing each piece on as it arrives when someone listens.
    private static func drain(_ handle: FileHandle, _ listener: (@Sendable (String) -> Void)?) -> Data {
        guard let listener else { return handle.readDataToEndOfFile() }
        var all = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            all.append(chunk)
            listener(String(decoding: chunk, as: UTF8.self))
        }
        return all
    }
}
