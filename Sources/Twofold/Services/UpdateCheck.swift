import Foundation

/// A published version of Twofold, as GitHub describes it.
struct Release: Equatable {
    /// "0.4.0", without the "v" the tag carries.
    let version: String
    let notes: String
    /// The release's page on GitHub.
    let page: URL
    /// The zip to download, when the release has one.
    let download: URL?
}

/// Asks GitHub which version of Twofold is the newest. Nothing about the user or this Mac is sent.
enum UpdateCheck {
    static let repository = "bavicj/twofold"

    /// The page that lists all releases; where "Download" leads when a release names no usable file.
    static func releasesPage(of repository: String = repository) -> URL {
        URL(string: "https://github.com/\(repository)/releases")!
    }

    /// Compares two versions part by part as numbers: "0.10.0" is newer than "0.9.2".
    /// A leading "v" and anything after a dash ("-beta") are ignored.
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        func parts(_ text: String) -> [Int] {
            var text = text.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
            text = text.split(separator: "-").first.map(String.init) ?? ""
            return text.split(separator: ".").map { Int($0) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for index in 0..<max(x.count, y.count) {
            let left = index < x.count ? x[index] : 0
            let right = index < y.count ? y[index] : 0
            if left != right { return left < right ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// Whether a release should be offered: it must be newer than what is running, and, unless
    /// the user asked for the check themself, not the version they chose to skip.
    static func shouldOffer(_ release: Release, current: String, skipped: String?, manual: Bool) -> Bool {
        guard compare(release.version, current) == .orderedDescending else { return false }
        return manual || release.version != skipped
    }

    /// Only addresses on GitHub itself are opened; anything else in the answer is ignored.
    static func trusted(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), url.scheme == "https", let host = url.host?.lowercased(),
              host == "github.com" || host.hasSuffix(".github.com") || host.hasSuffix(".githubusercontent.com")
        else { return nil }
        return url
    }

    /// Reads GitHub's description of a release. Nil when it is not one (or is a draft or pre-release).
    static func parse(_ data: Data, repository: String = repository) -> Release? {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
        struct Answer: Decodable {
            let tag_name: String
            let body: String?
            let html_url: String?
            let draft: Bool?
            let prerelease: Bool?
            let assets: [Asset]?
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data),
              answer.draft != true, answer.prerelease != true else { return nil }
        var version = answer.tag_name
        if version.hasPrefix("v") || version.hasPrefix("V") { version.removeFirst() }
        guard version.first?.isNumber == true else { return nil }
        let zip = answer.assets?.first { $0.name.lowercased().hasSuffix(".zip") }
        return Release(
            version: version,
            notes: (answer.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            page: trusted(answer.html_url) ?? releasesPage(of: repository),
            download: trusted(zip?.browser_download_url)
        )
    }

    /// The newest release, or nil when none has been published yet.
    static func fetchLatest(repository: String = repository) async throws -> Release? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // GitHub wants a client name; this one says nothing about who is asking.
        request.setValue("Twofold", forHTTPHeaderField: "User-Agent")

        // No cookies, no cache, nothing kept on disk.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else {
            throw OperationError(message: status == 403 || status == 429
                ? "GitHub is not answering right now (too many requests). Try again later."
                : "GitHub answered with an error (\(status)).")
        }
        guard let release = parse(data, repository: repository) else {
            throw OperationError(message: "GitHub's answer could not be read.")
        }
        return release
    }
}
