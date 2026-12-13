import XCTest
@testable import Twofold

/// A scratch folder that is removed when the test ends.
final class Scratch {
    let url: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        url = base.appendingPathComponent("twofold-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func folder(_ name: String) throws -> URL {
        let folder = url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @discardableResult
    func write(_ text: String, to path: String) throws -> URL {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    func read(_ path: String) -> String? {
        try? String(contentsOf: url.appendingPathComponent(path), encoding: .utf8)
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path)
    }
}

/// Names that trip up careless quoting: spaces, quotes, wildcards, a leading dash, accents.
let awkwardNames = [
    "plain.txt",
    "two words.txt",
    "we*ird [1]?.txt",
    "quote's \"double\".txt",
    "#hash & percent %41.txt",
    "{braces}.txt",
    "-dash.txt",
    "back\\slash.txt",
    "ünïcödé ž.txt",
    ".hidden",
]

/// Starts the small FTP server from Tests/TwofoldTests/Support for one test.
final class MiniFTPServer {
    let port: Int
    private let process: Process
    private let input: Pipe

    init(root: URL, user: String? = nil, password: String = "", mlsd: Bool = true) throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Support/miniftpd.py")
        process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        var arguments = ["python3", script.path, root.path]
        if let user { arguments += ["--user", user, "--password", password] }
        if !mlsd { arguments.append("--no-mlsd") }
        process.arguments = arguments
        input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw XCTSkip("python3 is needed for the FTP tests")
        }

        // The server prints "PORT <n>" once it is listening.
        var line = ""
        while !line.contains("\n") {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            line += String(decoding: chunk, as: UTF8.self)
        }
        guard let number = line.split(whereSeparator: { $0 == " " || $0.isNewline }).dropFirst().first.flatMap({ Int($0) }) else {
            process.terminate()
            throw XCTSkip("the test FTP server did not start")
        }
        port = number
    }

    deinit {
        try? input.fileHandleForWriting.close()
        process.terminate()
    }
}
