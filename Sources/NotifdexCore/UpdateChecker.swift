import Foundation

/// Semantic version (`MAJOR.MINOR.PATCH[-PRERELEASE]`) for comparing GitHub release tags
/// against local `CFBundleShortVersionString`.
public struct SemanticVersion: Codable, Comparable, Hashable, CustomStringConvertible, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
        let trimmed = prerelease?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.prerelease = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }
        guard !text.isEmpty else { return nil }

        // Strip SemVer build metadata (`+...`)
        if let plusIdx = text.firstIndex(of: "+") {
            text = String(text[..<plusIdx])
        }

        // Split prerelease (`-...`)
        let corePart: String
        let prereleasePart: String?
        if let dashIdx = text.firstIndex(of: "-") {
            corePart = String(text[..<dashIdx])
            let pre = String(text[text.index(after: dashIdx)...])
            guard !pre.isEmpty else { return nil }
            prereleasePart = pre
        } else {
            corePart = text
            prereleasePart = nil
        }

        let parts = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let major = Int(parts[0]), major >= 0,
              let minor = Int(parts[1]), minor >= 0 else {
            return nil
        }
        let patch: Int
        if parts.count == 3 {
            guard let parsedPatch = Int(parts[2]), parsedPatch >= 0 else { return nil }
            patch = parsedPatch
        } else {
            patch = 0
        }

        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prereleasePart
    }

    public var description: String {
        if let prerelease {
            return "\(major).\(minor).\(patch)-\(prerelease)"
        }
        return "\(major).\(minor).\(patch)"
    }

    public var tagString: String {
        "v\(description)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (_?, nil):
            // Prerelease has lower precedence than normal release
            return true
        case (nil, _?):
            return false
        case (let lPre?, let rPre?):
            let lIds = lPre.split(separator: ".").map(String.init)
            let rIds = rPre.split(separator: ".").map(String.init)
            for (lId, rId) in zip(lIds, rIds) {
                if lId == rId { continue }
                switch (Int(lId), Int(rId)) {
                case (let lNum?, let rNum?):
                    return lNum < rNum
                case (_?, nil):
                    // Numeric identifiers always have lower precedence than non-numeric
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lId < rId
                }
            }
            return lIds.count < rIds.count
        }
    }
}

public struct UpdateRelease: Codable, Equatable, Sendable {
    public let version: SemanticVersion
    public let tagName: String
    public let htmlURL: URL
    public let publishedAt: String?
    public let title: String?

    public init(
        version: SemanticVersion,
        tagName: String,
        htmlURL: URL,
        publishedAt: String? = nil,
        title: String? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.title = title
    }
}

public struct UpdateCheckCache: Codable, Equatable, Sendable {
    public var etag: String?
    public var lastCheckedAt: Date?
    public var latestRelease: UpdateRelease?
    public var dismissedTag: String?

    public init(
        etag: String? = nil,
        lastCheckedAt: Date? = nil,
        latestRelease: UpdateRelease? = nil,
        dismissedTag: String? = nil
    ) {
        self.etag = etag
        self.lastCheckedAt = lastCheckedAt
        self.latestRelease = latestRelease
        self.dismissedTag = dismissedTag
    }
}

public enum UpdateCheckResult: Equatable, Sendable {
    case updateAvailable(UpdateRelease)
    case upToDate(latestVersion: SemanticVersion?)
    case notModified(cached: UpdateRelease?)
    case skippedByPolicy
}

public enum UpdateCheckError: Error, LocalizedError, Equatable, Sendable {
    case invalidStatusCode(Int)
    case rateLimited
    case invalidPayload
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidStatusCode(let code):
            return "GitHub Releases returned HTTP \(code)."
        case .rateLimited:
            return "GitHub API rate limit reached. Try again later."
        case .invalidPayload:
            return "Could not parse the latest release metadata from GitHub."
        case .networkError(let detail):
            return "Could not reach GitHub Releases: \(detail)"
        }
    }
}

public struct UpdateCheckHTTPResponse: Sendable {
    public let statusCode: Int
    public let etag: String?
    public let body: Data

    public init(statusCode: Int, etag: String? = nil, body: Data = Data()) {
        self.statusCode = statusCode
        self.etag = etag
        self.body = body
    }
}

public typealias UpdateCheckTransport = @Sendable (URLRequest) async throws -> UpdateCheckHTTPResponse

/// Privacy-respecting, anonymous GitHub Releases version checker (Issue #368).
/// - Talks directly to GitHub's public `/releases/latest` endpoint (zero Notifdex servers).
/// - Uses `If-None-Match` ETag caching and sends zero identifying headers, cookies, or device IDs.
/// - Decoupled from any in-app updater (e.g. Sparkle) so Homebrew and direct-download users stay supported.
public struct UpdateChecker: Sendable {
    public static let defaultLatestReleaseURL = URL(string: "https://api.github.com/repos/notifdex/notifdex/releases/latest")!
    public static let releasesPageURL = URL(string: "https://github.com/notifdex/notifdex/releases")!
    public static let brewUpgradeCommand = "brew upgrade --cask notifdex/tap/notifdex"
    public static let defaultCheckInterval: TimeInterval = 24 * 60 * 60

    public let latestReleaseURL: URL
    private let transport: UpdateCheckTransport

    public init(
        latestReleaseURL: URL = UpdateChecker.defaultLatestReleaseURL,
        transport: @escaping UpdateCheckTransport = UpdateChecker.defaultURLSessionTransport
    ) {
        self.latestReleaseURL = latestReleaseURL
        self.transport = transport
    }

    public static func makeRequest(
        url: URL = defaultLatestReleaseURL,
        etag: String? = nil
    ) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let etag = etag?.trimmingCharacters(in: .whitespacesAndNewlines), !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        return request
    }

    public static func shouldPerformBackgroundCheck(
        automaticChecksEnabled: Bool,
        lastCheckedAt: Date?,
        now: Date = Date(),
        interval: TimeInterval = defaultCheckInterval
    ) -> Bool {
        guard automaticChecksEnabled else { return false }
        guard let lastCheckedAt else { return true }
        return now.timeIntervalSince(lastCheckedAt) >= interval
    }

    public static func isUpdateAvailable(
        currentVersion: SemanticVersion,
        latestRelease: UpdateRelease?
    ) -> Bool {
        guard let latestRelease else { return false }
        return latestRelease.version > currentVersion
    }

    public static func visibleAvailableUpdate(
        currentVersion: SemanticVersion,
        latestRelease: UpdateRelease?,
        dismissedTag: String?
    ) -> UpdateRelease? {
        guard let latestRelease, latestRelease.version > currentVersion else { return nil }
        if let dismissedTag, dismissedTag == latestRelease.tagName {
            return nil
        }
        return latestRelease
    }

    public func checkForUpdates(
        currentVersion: SemanticVersion,
        cache: UpdateCheckCache,
        automaticChecksEnabled: Bool,
        manual: Bool,
        now: Date = Date(),
        interval: TimeInterval = UpdateChecker.defaultCheckInterval
    ) async throws -> (result: UpdateCheckResult, updatedCache: UpdateCheckCache) {
        if !manual && !Self.shouldPerformBackgroundCheck(
            automaticChecksEnabled: automaticChecksEnabled,
            lastCheckedAt: cache.lastCheckedAt,
            now: now,
            interval: interval
        ) {
            return (.skippedByPolicy, cache)
        }

        let request = Self.makeRequest(url: latestReleaseURL, etag: cache.etag)
        let response: UpdateCheckHTTPResponse
        do {
            response = try await transport(request)
        } catch let error as UpdateCheckError {
            throw error
        } catch {
            throw UpdateCheckError.networkError(error.localizedDescription)
        }

        var nextCache = cache
        switch response.statusCode {
        case 304:
            nextCache.lastCheckedAt = now
            if let etag = response.etag, !etag.isEmpty {
                nextCache.etag = etag
            }
            return (.notModified(cached: nextCache.latestRelease), nextCache)

        case 403, 429:
            throw UpdateCheckError.rateLimited

        case 200:
            let payload: GitHubReleasePayload
            do {
                payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: response.body)
            } catch {
                throw UpdateCheckError.invalidPayload
            }

            nextCache.lastCheckedAt = now
            if let etag = response.etag, !etag.isEmpty {
                nextCache.etag = etag
            }

            if payload.draft == true || payload.prerelease == true {
                return (.upToDate(latestVersion: nextCache.latestRelease?.version), nextCache)
            }

            guard let version = SemanticVersion(payload.tagName),
                  let htmlURL = URL(string: payload.htmlURL),
                  htmlURL.scheme?.lowercased() == "https",
                  htmlURL.host?.lowercased() == "github.com" else {
                throw UpdateCheckError.invalidPayload
            }

            let release = UpdateRelease(
                version: version,
                tagName: payload.tagName,
                htmlURL: htmlURL,
                publishedAt: payload.publishedAt,
                title: payload.name
            )
            nextCache.latestRelease = release

            if release.version > currentVersion {
                return (.updateAvailable(release), nextCache)
            }
            return (.upToDate(latestVersion: release.version), nextCache)

        default:
            throw UpdateCheckError.invalidStatusCode(response.statusCode)
        }
    }

    public static let defaultURLSessionTransport: UpdateCheckTransport = { request in
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateCheckError.networkError("Non-HTTP response")
        }
        let etag = http.value(forHTTPHeaderField: "ETag")
        return UpdateCheckHTTPResponse(
            statusCode: http.statusCode,
            etag: etag,
            body: data
        )
    }

    private struct GitHubReleasePayload: Decodable {
        let tagName: String
        let htmlURL: String
        let name: String?
        let publishedAt: String?
        let draft: Bool?
        let prerelease: Bool?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case name
            case publishedAt = "published_at"
            case draft
            case prerelease
        }
    }
}
