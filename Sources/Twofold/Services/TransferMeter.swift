import Foundation

/// Counts the bytes a copy, upload or download has moved so far. Safe to use from any thread:
/// the work reports in from the background, the progress card reads from the main thread.
final class TransferMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var finished: Int64 = 0
    private var current: Int64 = 0

    /// Bytes moved so far, over all parts.
    var bytes: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return finished + current
    }

    /// Reports how far the part in flight has come. Never goes backwards.
    func setCurrent(_ value: Int64) {
        lock.lock()
        current = max(current, value)
        lock.unlock()
    }

    /// Closes the part in flight; the next `setCurrent` starts a new one at zero.
    func finishPart() {
        lock.lock()
        finished += current
        current = 0
        lock.unlock()
    }
}

enum SizeProbe {
    /// The size of a file, or of everything inside a folder. Links are not followed.
    static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        // A URL remembers what it was told last; forget that, or a growing file never seems to grow.
        var url = url
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if values.isRegularFile == true { return Int64(values.fileSize ?? 0) }
        guard values.isDirectory == true,
              let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in walker {
            if let values = try? item.resourceValues(forKeys: keys), values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    /// Runs `body` while measuring, a few times a second, how much has arrived so far.
    /// Used where the program doing the work cannot say: the growing result is weighed instead.
    static func poll<T>(
        _ meter: TransferMeter?,
        every interval: TimeInterval = 0.4,
        sample: @escaping @Sendable () -> Int64?,
        _ body: () throws -> T
    ) rethrows -> T {
        guard let meter else { return try body() }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler {
            if let value = sample() { meter.setCurrent(value) }
        }
        timer.resume()
        defer { timer.cancel() }
        let result = try body()
        if let value = sample() { meter.setCurrent(value) }
        return result
    }
}

/// Turns byte counts taken over time into a steady speed.
struct SpeedGauge {
    private var lastBytes: Int64 = 0
    private var lastTime = Date()
    private(set) var bytesPerSecond: Double = 0

    mutating func update(bytes: Int64, at time: Date = Date()) {
        let elapsed = time.timeIntervalSince(lastTime)
        guard elapsed >= 0.25 else { return }
        let rate = Double(max(bytes - lastBytes, 0)) / elapsed
        // Smooth it, so the number does not jump around with every sample.
        bytesPerSecond = bytesPerSecond == 0 ? rate : bytesPerSecond * 0.7 + rate * 0.3
        lastBytes = bytes
        lastTime = time
    }
}

enum ProgressText {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// "about 40 s", "about 3 min", "about 2 h".
    static func duration(_ seconds: Double) -> String {
        if seconds < 60 { return "about \(max(Int(seconds.rounded()), 1)) s" }
        if seconds < 3600 { return "about \(Int((seconds / 60).rounded())) min" }
        return "about \(String(format: "%.1f", seconds / 3600)) h"
    }
}
