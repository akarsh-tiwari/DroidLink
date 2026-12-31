// Built with DroidLink by Vaibhav Tripathi.

import Foundation
#if canImport(Combine)
import Combine
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
#if os(macOS)
import AppKit
import SwiftUI
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

// =============================================================================
// 1. GitHub Release DTOs & Semantic Versioning
// =============================================================================

public struct GitHubAssetDTO: Codable, Equatable, Sendable {
    public let name: String
    public let browserDownloadUrl: String
    public let size: Int64
    public let contentType: String?
    public let digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadUrl = "browser_download_url"
        case size
        case contentType = "content_type"
        case digest
    }

    public init(
        name: String,
        browserDownloadUrl: String,
        size: Int64 = 0,
        contentType: String? = nil,
        digest: String? = nil
    ) {
        self.name = name
        self.browserDownloadUrl = browserDownloadUrl
        self.size = size
        self.contentType = contentType
        self.digest = digest
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = (try? c.decode(String.self, forKey: .name)) ?? ""
        self.browserDownloadUrl = (try? c.decode(String.self, forKey: .browserDownloadUrl)) ?? ""
        self.size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
        self.contentType = try? c.decodeIfPresent(String.self, forKey: .contentType)
        self.digest = try? c.decodeIfPresent(String.self, forKey: .digest)
    }
}

public struct GitHubReleaseDTO: Codable, Equatable, Sendable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let draft: Bool
    public let prerelease: Bool
    public let htmlUrl: String
    public let publishedAt: String?
    public let assets: [GitHubAssetDTO]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case draft
        case prerelease
        case htmlUrl = "html_url"
        case publishedAt = "published_at"
        case assets
    }

    public init(
        tagName: String,
        name: String? = nil,
        body: String? = nil,
        draft: Bool = false,
        prerelease: Bool = false,
        htmlUrl: String = "",
        publishedAt: String? = nil,
        assets: [GitHubAssetDTO] = []
    ) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.draft = draft
        self.prerelease = prerelease
        self.htmlUrl = htmlUrl
        self.publishedAt = publishedAt
        self.assets = assets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tagName = (try? c.decode(String.self, forKey: .tagName)) ?? ""
        self.name = try? c.decodeIfPresent(String.self, forKey: .name)
        self.body = try? c.decodeIfPresent(String.self, forKey: .body)
        self.draft = (try? c.decode(Bool.self, forKey: .draft)) ?? false
        self.prerelease = (try? c.decode(Bool.self, forKey: .prerelease)) ?? false
        self.htmlUrl = (try? c.decode(String.self, forKey: .htmlUrl)) ?? ""
        self.publishedAt = try? c.decodeIfPresent(String.self, forKey: .publishedAt)
        self.assets = (try? c.decode([GitHubAssetDTO].self, forKey: .assets)) ?? []
    }
}

public struct SemanticVersion: Comparable, Equatable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let preRelease: String?

    public init(major: Int, minor: Int, patch: Int, preRelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.preRelease = preRelease
    }

    public var canonicalCore: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        switch (lhs.preRelease, rhs.preRelease) {
        case (nil, nil): return false
        case (nil, .some): return false
        case (.some, nil): return true
        case (.some(let a), .some(let b)): return a < b
        }
    }
}

// =============================================================================
// 2. Shared Policy Helpers (SemVer, Host Allowlist, Notes Filter, SHA-256)
// =============================================================================

public enum GitHubUpdatePolicy {
    public static let repositorySlug = "akarsh-tiwari/droidlink"
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/akarsh-tiwari/droidlink/releases/latest")!
    public static let checkThrottleMs: Int64 = 24 * 60 * 60 * 1000
    public static let maxRedirects = 5
    public static let strictModePausedMessage = "Update checks paused while LAN-Only Strict Mode is enabled"

    public static let allowedHosts: Set<String> = [
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com"
    ]

    private static let olderHistoryHeadingKeywords: [String] = [
        "previous updates",
        "previous releases",
        "older releases",
        "older updates",
        "prior releases",
        "prior updates",
        "changelog history",
        "release history",
        "past releases",
        "earlier versions",
        "full changelog",
        "previous versions"
    ]

    public static func parseSemVer(_ raw: String) -> SemanticVersion? {
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty else { return nil }
        if working.hasPrefix("v") || working.hasPrefix("V") {
            working.removeFirst()
        }
        // Drop build metadata after '+'
        if let plusIdx = working.firstIndex(of: "+") {
            working = String(working[..<plusIdx])
        }
        let preRelease: String?
        let coreString: String
        if let dashIdx = working.firstIndex(of: "-") {
            coreString = String(working[..<dashIdx])
            let pre = String(working[working.index(after: dashIdx)...])
            guard !pre.isEmpty else { return nil }
            preRelease = pre
        } else {
            coreString = working
            preRelease = nil
        }

        let parts = coreString.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let major = Int(parts[0]), major >= 0,
              let minor = Int(parts[1]), minor >= 0 else {
            return nil
        }
        let patch: Int
        if parts.count == 3 {
            guard let p = Int(parts[2]), p >= 0 else { return nil }
            patch = p
        } else {
            patch = 0
        }
        return SemanticVersion(major: major, minor: minor, patch: patch, preRelease: preRelease)
    }

    public static func isNewerVersion(candidateTag: String, currentVersion: String) -> Bool {
        guard let candidate = parseSemVer(candidateTag),
              let current = parseSemVer(currentVersion) else {
            return false
        }
        return candidate > current
    }

    public static func isAllowedHttpsURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else { return false }
        guard url.user == nil && url.password == nil else { return false }
        guard let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) else {
            return false
        }
        return allowedHosts.contains(host)
    }

    public static func isAllowedHttpsURLString(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return false }
        return isAllowedHttpsURL(url)
    }

    /// Pure current-version-only release notes filter (`[FEAT-24]`).
    /// Extracts ONLY the section belonging to `targetVersion` (or the leading current block
    /// before any older-version heading or history section) and strips all prior-version history.
    public static func extractCurrentReleaseNotes(body: String, targetVersion: String) -> String {
        let displayTag = targetVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = "No release notes published for \(displayTag.isEmpty ? "this release" : displayTag)."
        let normalizedBody = body
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedBody.isEmpty else { return fallback }

        let targetCore: String = {
            if let parsed = parseSemVer(targetVersion) {
                return parsed.canonicalCore
            }
            var s = displayTag
            if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
            if let idx = s.firstIndex(of: "+") { s = String(s[..<idx]) }
            if let idx = s.firstIndex(of: "-") { s = String(s[..<idx]) }
            return s
        }()

        let lines = normalizedBody.components(separatedBy: "\n")

        func parseHeading(_ line: String) -> (level: Int, text: String)? {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            var count = 0
            for ch in trimmed {
                if ch == "#" { count += 1 } else { break }
            }
            guard count >= 1, count <= 6 else { return nil }
            let rest = trimmed.dropFirst(count)
            guard let first = rest.first, first == " " || first == "\t" else { return nil }
            let title = rest.trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? nil : (count, title)
        }

        func isHorizontalRule(_ line: String) -> Bool {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.count >= 3, let first = trimmed.first,
                  first == "-" || first == "*" || first == "_" else {
                return false
            }
            return trimmed.allSatisfy { $0 == first }
        }

        func isOlderHistoryHeading(_ line: String) -> Bool {
            guard let heading = parseHeading(line) else { return false }
            let lower = heading.text.lowercased()
            return olderHistoryHeadingKeywords.contains { lower.contains($0) }
        }

        func firstVersionToken(in text: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: #"\b[vV]?(\d+\.\d+(?:\.\d+)?)\b"#) else {
                return nil
            }
            let ns = text as NSString
            let range = NSRange(location: 0, length: ns.length)
            guard let match = regex.firstMatch(in: text, options: [], range: range),
                  match.numberOfRanges >= 2 else {
                return nil
            }
            let rawVer = ns.substring(with: match.range(at: 1))
            return parseSemVer(rawVer)?.canonicalCore ?? rawVer
        }

        func versionInHeading(_ line: String) -> String? {
            guard let heading = parseHeading(line) else { return nil }
            return firstVersionToken(in: heading.text)
        }

        func versionInStandaloneLine(_ line: String) -> String? {
            let trimSet = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*_[]():"))
            let trimmed = line.trimmingCharacters(in: trimSet)
            guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }
            guard let ver = firstVersionToken(in: trimmed) else { return nil }
            let lower = trimmed.lowercased()
            let looksLikeBoundary = lower.hasPrefix("v") ||
                lower.hasPrefix("version") ||
                lower.hasPrefix("release") ||
                lower.hasPrefix("droidlink") ||
                lower.hasPrefix(ver) ||
                olderHistoryHeadingKeywords.contains { lower.contains($0) }
            return looksLikeBoundary ? ver : nil
        }

        let matchingHeadingIndex = lines.firstIndex { line in
            guard let ver = versionInHeading(line), !targetCore.isEmpty else { return false }
            return ver == targetCore
        }

        var collected: [String] = []
        if let startIdx = matchingHeadingIndex {
            collected.append(lines[startIdx])
            var idx = startIdx + 1
            while idx < lines.count {
                let line = lines[idx]
                if isOlderHistoryHeading(line) { break }
                if let hVer = versionInHeading(line), hVer != targetCore { break }
                if isHorizontalRule(line) {
                    if let nextLine = lines[(idx + 1)...].first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        let nextVer = versionInHeading(nextLine) ?? versionInStandaloneLine(nextLine)
                        if isOlderHistoryHeading(nextLine) || (nextVer != nil && nextVer != targetCore) {
                            break
                        }
                    }
                }
                collected.append(line)
                idx += 1
            }
        } else {
            var idx = 0
            while idx < lines.count {
                let line = lines[idx]
                if isOlderHistoryHeading(line) { break }
                if let hVer = versionInHeading(line), !targetCore.isEmpty, hVer != targetCore { break }
                if isHorizontalRule(line) {
                    if let nextLine = lines[(idx + 1)...].first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        let nextVer = versionInHeading(nextLine) ?? versionInStandaloneLine(nextLine)
                        if isOlderHistoryHeading(nextLine) ||
                            (nextVer != nil && !targetCore.isEmpty && nextVer != targetCore) {
                            break
                        }
                    }
                }
                collected.append(line)
                idx += 1
            }
        }

        while let last = collected.last,
              last.trimmingCharacters(in: .whitespaces).isEmpty || isHorizontalRule(last) {
            collected.removeLast()
        }
        while let first = collected.first,
              first.trimmingCharacters(in: .whitespaces).isEmpty {
            collected.removeFirst()
        }

        let result = collected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? fallback : result
    }

    /// Selects the preferred macOS release asset (`.dmg` preferred over `.zip`),
    /// matching current CPU architecture or universal builds and ignoring checksums/APKs/debug builds.
    public static func selectMacAsset(
        from assets: [GitHubAssetDTO],
        preferArm64: Bool = {
            #if arch(arm64)
            return true
            #else
            return false
            #endif
        }()
    ) -> GitHubAssetDTO? {
        let candidates = assets.filter { asset in
            let lower = asset.name.lowercased()
            let isMacArchive = lower.hasSuffix(".dmg") || (lower.hasSuffix(".zip") && (lower.contains("mac") || lower.contains("droidlink")))
            return isMacArchive &&
                !lower.hasSuffix(".apk") &&
                !lower.contains("debug") &&
                !lower.contains("sha256") &&
                !lower.contains("android") &&
                isAllowedHttpsURLString(asset.browserDownloadUrl)
        }
        guard !candidates.isEmpty else { return nil }

        func score(_ asset: GitHubAssetDTO) -> Int {
            let lower = asset.name.lowercased()
            var s = 0
            if lower.hasSuffix(".dmg") { s += 40 }
            if lower.hasSuffix(".zip") { s += 20 }
            if lower.contains("universal") { s += 25 }
            if preferArm64 {
                if lower.contains("arm64") || lower.contains("apple-silicon") { s += 24 }
                if lower.contains("x86_64") || lower.contains("intel") { s -= 15 }
            } else {
                if lower.contains("x86_64") || lower.contains("intel") { s += 24 }
                if lower.contains("arm64") || lower.contains("apple-silicon") { s -= 15 }
            }
            if !lower.contains("arm64") && !lower.contains("x86_64") && !lower.contains("intel") {
                s += 18
            }
            if lower.contains("droidlink") { s += 5 }
            return s
        }

        return candidates.max { score($0) < score($1) }
    }

    public static func selectChecksumAsset(
        from assets: [GitHubAssetDTO],
        targetAssetName: String? = nil
    ) -> GitHubAssetDTO? {
        let candidates = assets.filter { asset in
            let lower = asset.name.lowercased()
            let looksLikeChecksum = lower == "sha256sums.txt" ||
                lower == "sha256sums-macos.txt" ||
                lower.hasSuffix(".sha256") ||
                lower.hasSuffix(".sha256.txt") ||
                (lower.contains("sha256") && lower.hasSuffix(".txt"))
            return looksLikeChecksum && isAllowedHttpsURLString(asset.browserDownloadUrl)
        }
        guard !candidates.isEmpty else { return nil }

        let lowerTarget = targetAssetName?.lowercased()
        func score(_ asset: GitHubAssetDTO) -> Int {
            let lower = asset.name.lowercased()
            if let lowerTarget, lower == "\(lowerTarget).sha256" { return 100 }
            if lower == "sha256sums.txt" { return 90 }
            if lower == "sha256sums-macos.txt" { return 85 }
            if lower.contains("macos") { return 70 }
            if lower.hasSuffix(".sha256") { return 50 }
            return 30
        }

        return candidates.max { score($0) < score($1) }
    }

    public static func parseAssetDigestSha256(_ digest: String?) -> String? {
        guard let raw = digest?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.lowercased().hasPrefix("sha256:") else {
            return nil
        }
        let hex = String(raw.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return isValidSha256Hex(hex) ? hex : nil
    }

    public static func parseExpectedSha256(checksumText: String, targetFileName: String) -> String? {
        let normalizedTarget = URL(fileURLWithPath: targetFileName).lastPathComponent.lowercased()
        let lines = checksumText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        var standaloneHashes: [String] = []
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true) { $0.isWhitespace }
            guard let firstPart = parts.first else { continue }
            let hash = String(firstPart).lowercased()
            guard isValidSha256Hex(hash) else { continue }
            if parts.count == 1 {
                standaloneHashes.append(hash)
            } else {
                var fileToken = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                if fileToken.hasPrefix("*") { fileToken.removeFirst() }
                if fileToken.hasPrefix("./") { fileToken.removeFirst(2) }
                let candidate = URL(fileURLWithPath: fileToken).lastPathComponent.lowercased()
                if candidate == normalizedTarget {
                    return hash
                }
            }
        }
        return standaloneHashes.count == 1 ? standaloneHashes[0] : nil
    }

    public static func isValidSha256Hex(_ hex: String) -> Bool {
        guard hex.count == 64 else { return false }
        return hex.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102) || (byte >= 65 && byte <= 70)
        }
    }

    public static func computeFileSha256(url: URL) throws -> String {
        #if canImport(CryptoKit)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        throw NSError(domain: "DroidLink.Updater", code: -1, userInfo: [NSLocalizedDescriptionKey: "CryptoKit unavailable"])
        #endif
    }

    public static func constantTimeEqualsHex(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.lowercased().utf8)
        let b = Array(rhs.lowercased().utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for idx in a.indices {
            diff |= a[idx] ^ b[idx]
        }
        return diff == 0
    }

    public static func sanitizeFileName(_ name: String) -> String {
        let base = URL(fileURLWithPath: name).lastPathComponent
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = base.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(cleaned)
        return result.isEmpty ? "DroidLink-update.dmg" : result
    }
}

// =============================================================================
// 3. Domain State & Testable URLSession Transport
// =============================================================================

public struct ReleaseUpdateInfo: Equatable, Identifiable, Sendable {
    public var id: String { tagName }
    public let tagName: String
    public let versionName: String
    public let title: String
    public let currentNotes: String
    public let htmlUrl: String
    public let publishedAt: String?
    public let macAsset: GitHubAssetDTO?
    public let checksumAsset: GitHubAssetDTO?

    public init(
        tagName: String,
        versionName: String,
        title: String,
        currentNotes: String,
        htmlUrl: String,
        publishedAt: String?,
        macAsset: GitHubAssetDTO?,
        checksumAsset: GitHubAssetDTO?
    ) {
        self.tagName = tagName
        self.versionName = versionName
        self.title = title
        self.currentNotes = currentNotes
        self.htmlUrl = htmlUrl
        self.publishedAt = publishedAt
        self.macAsset = macAsset
        self.checksumAsset = checksumAsset
    }
}

public enum GitHubUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(currentVersion: String, checkedAtMs: Int64)
    case updateAvailable(ReleaseUpdateInfo)
    case downloading(release: ReleaseUpdateInfo, progressPct: Int, bytesRead: Int64, totalBytes: Int64)
    case verifying(ReleaseUpdateInfo)
    case readyToInstall(release: ReleaseUpdateInfo, fileURL: URL, verified: Bool, sha256Hex: String)
    case pausedByStrictMode(String)
    case error(message: String, release: ReleaseUpdateInfo?)
}

public enum UpdateInstallResult: Equatable, Sendable {
    case replacedAndRelaunching(appURL: URL)
    case fallbackRequired(reason: String, downloadedFileURL: URL)
}

public struct UpdateHTTPTextResponse: Equatable, Sendable {
    public let statusCode: Int
    public let body: String

    public init(statusCode: Int, body: String) {
        self.statusCode = statusCode
        self.body = body
    }
}

public enum UpdateTransportError: Error, Equatable, Sendable {
    case untrustedHost(String)
    case httpError(Int)
    case invalidResponse
    case cancelled
}

public protocol UpdateHTTPTransport: Sendable {
    func fetchText(url: URL, userAgent: String, acceptHeader: String) async throws -> UpdateHTTPTextResponse
    func downloadFile(
        url: URL,
        userAgent: String,
        destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws
}

/// Zero-telemetry `URLSession` transport enforcing HTTPS host allowlist on initial URLs
/// and every HTTP redirect hop, with live download progress and cancellation.
public final class URLSessionUpdateTransport: NSObject, UpdateHTTPTransport, URLSessionTaskDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var blockedRedirectByTaskId: [Int: String] = [:]
    private var redirectCountByTaskId: [Int: Int] = [:]
    private var downloadStateByTaskId: [Int: DownloadJobState] = [:]

    private struct DownloadJobState {
        let destinationURL: URL
        let onProgress: @Sendable (Int64, Int64) -> Void
        let continuation: CheckedContinuation<Void, Error>
    }

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    public override init() {
        super.init()
    }

    public func fetchText(url: URL, userAgent: String, acceptHeader: String) async throws -> UpdateHTTPTextResponse {
        guard GitHubUpdatePolicy.isAllowedHttpsURL(url) else {
            throw UpdateTransportError.untrustedHost(url.host ?? url.absoluteString)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(acceptHeader, forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateTransportError.invalidResponse
        }
        if (300...399).contains(http.statusCode),
           let location = http.value(forHTTPHeaderField: "Location") {
            let resolved = URL(string: location, relativeTo: http.url ?? url)?.absoluteURL
            if let resolved, !GitHubUpdatePolicy.isAllowedHttpsURL(resolved) {
                throw UpdateTransportError.untrustedHost(resolved.host ?? resolved.absoluteString)
            }
            throw UpdateTransportError.untrustedHost(location)
        }
        if let finalURL = http.url, !GitHubUpdatePolicy.isAllowedHttpsURL(finalURL) {
            throw UpdateTransportError.untrustedHost(finalURL.host ?? finalURL.absoluteString)
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        return UpdateHTTPTextResponse(statusCode: http.statusCode, body: body)
    }

    public func downloadFile(
        url: URL,
        userAgent: String,
        destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        guard GitHubUpdatePolicy.isAllowedHttpsURL(url) else {
            throw UpdateTransportError.untrustedHost(url.host ?? url.absoluteString)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let task = session.downloadTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                downloadStateByTaskId[task.taskIdentifier] = DownloadJobState(
                    destinationURL: destinationURL,
                    onProgress: onProgress,
                    continuation: continuation
                )
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: URLSessionTaskDelegate (Strict Redirect Allowlist)

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        let nextHop = (redirectCountByTaskId[task.taskIdentifier] ?? 0) + 1
        redirectCountByTaskId[task.taskIdentifier] = nextHop
        lock.unlock()

        if nextHop > GitHubUpdatePolicy.maxRedirects {
            lock.lock()
            blockedRedirectByTaskId[task.taskIdentifier] = "redirect-limit-exceeded"
            lock.unlock()
            completionHandler(nil)
            return
        }

        guard let targetURL = request.url, GitHubUpdatePolicy.isAllowedHttpsURL(targetURL) else {
            let blockedHost = request.url?.host ?? request.url?.absoluteString ?? "unknown"
            lock.lock()
            blockedRedirectByTaskId[task.taskIdentifier] = blockedHost
            lock.unlock()
            completionHandler(nil)
            return
        }
        var sanitized = URLRequest(url: targetURL)
        sanitized.httpMethod = request.httpMethod ?? "GET"
        if let ua = task.originalRequest?.value(forHTTPHeaderField: "User-Agent") {
            sanitized.setValue(ua, forHTTPHeaderField: "User-Agent")
        }
        if let accept = task.originalRequest?.value(forHTTPHeaderField: "Accept") {
            sanitized.setValue(accept, forHTTPHeaderField: "Accept")
        }
        completionHandler(sanitized)
    }

    // MARK: URLSessionDownloadDelegate

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        lock.lock()
        let state = downloadStateByTaskId[downloadTask.taskIdentifier]
        lock.unlock()
        state?.onProgress(totalBytesWritten, max(0, totalBytesExpectedToWrite))
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        lock.lock()
        let state = downloadStateByTaskId.removeValue(forKey: downloadTask.taskIdentifier)
        let blockedHost = blockedRedirectByTaskId.removeValue(forKey: downloadTask.taskIdentifier)
        redirectCountByTaskId.removeValue(forKey: downloadTask.taskIdentifier)
        lock.unlock()

        guard let state else { return }
        if let blockedHost {
            state.continuation.resume(throwing: UpdateTransportError.untrustedHost(blockedHost))
            return
        }
        if let http = downloadTask.response as? HTTPURLResponse {
            if let finalURL = http.url, !GitHubUpdatePolicy.isAllowedHttpsURL(finalURL) {
                state.continuation.resume(throwing: UpdateTransportError.untrustedHost(finalURL.host ?? finalURL.absoluteString))
                return
            }
            if !(200...299).contains(http.statusCode) {
                state.continuation.resume(throwing: UpdateTransportError.httpError(http.statusCode))
                return
            }
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: state.destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: state.destinationURL.path) {
                try fm.removeItem(at: state.destinationURL)
            }
            try fm.moveItem(at: location, to: state.destinationURL)
            state.continuation.resume(returning: ())
        } catch {
            state.continuation.resume(throwing: error)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let state = downloadStateByTaskId.removeValue(forKey: task.taskIdentifier)
        let blockedHost = blockedRedirectByTaskId.removeValue(forKey: task.taskIdentifier)
        redirectCountByTaskId.removeValue(forKey: task.taskIdentifier)
        lock.unlock()

        guard let state else { return }
        if let blockedHost {
            state.continuation.resume(throwing: UpdateTransportError.untrustedHost(blockedHost))
            return
        }
        if let error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                state.continuation.resume(throwing: UpdateTransportError.cancelled)
            } else {
                state.continuation.resume(throwing: error)
            }
        }
    }
}

// =============================================================================
// 4. GitHubAppUpdater Coordinator
// =============================================================================

@MainActor
public final class GitHubAppUpdater: ObservableObject {
    public static let autoCheckDefaultsKey = "droidlink.updater.auto_check_enabled.v31"
    public static let lastCheckDefaultsKey = "droidlink.updater.last_update_check_epoch_ms.v31"
    public static let skippedTagDefaultsKey = "droidlink.updater.skipped_release_tag.v31"
    public static let lastNotifiedTagDefaultsKey = "droidlink.updater.last_notified_release_tag.v31"

    @Published public private(set) var state: GitHubUpdateState
    @Published public var autoCheckEnabled: Bool {
        didSet {
            defaults.set(autoCheckEnabled, forKey: Self.autoCheckDefaultsKey)
        }
    }
    @Published public private(set) var lastCheckedEpochMs: Int64
    @Published public private(set) var skippedReleaseTag: String?
    @Published public private(set) var bannerDismissedForSession: Bool = false
    @Published public private(set) var installFeedbackMessage: String?

    public let currentVersion: String
    public var onAuditEvent: ((String, String) -> Void)?

    private let lanOnlyStrictModeProvider: @Sendable () -> Bool
    private let transport: UpdateHTTPTransport
    private let defaults: UserDefaults
    private let clockMs: @Sendable () -> Int64
    private let updatesDirectory: URL
    private let expectedBundleIdentifier: String?
    private var activeCheckTask: Task<Void, Never>?
    private var activeDownloadTask: Task<Void, Never>?

    public init(
        currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "3.1.0",
        lanOnlyStrictModeProvider: @escaping @Sendable () -> Bool = { false },
        onAuditEvent: ((String, String) -> Void)? = nil,
        transport: UpdateHTTPTransport = URLSessionUpdateTransport(),
        defaults: UserDefaults = .standard,
        clockMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        updatesDirectory: URL? = nil,
        expectedBundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        self.currentVersion = currentVersion
        self.lanOnlyStrictModeProvider = lanOnlyStrictModeProvider
        self.onAuditEvent = onAuditEvent
        self.transport = transport
        self.defaults = defaults
        self.clockMs = clockMs
        self.updatesDirectory = updatesDirectory ?? Self.defaultUpdatesDirectory()
        self.expectedBundleIdentifier = expectedBundleIdentifier
        self.autoCheckEnabled = defaults.object(forKey: Self.autoCheckDefaultsKey) as? Bool ?? true
        self.lastCheckedEpochMs = Int64(defaults.integer(forKey: Self.lastCheckDefaultsKey))
        if let savedInt64 = defaults.object(forKey: Self.lastCheckDefaultsKey) as? Int64 {
            self.lastCheckedEpochMs = savedInt64
        } else if let savedNum = defaults.object(forKey: Self.lastCheckDefaultsKey) as? NSNumber {
            self.lastCheckedEpochMs = savedNum.int64Value
        }
        self.skippedReleaseTag = defaults.string(forKey: Self.skippedTagDefaultsKey)
        self.state = lanOnlyStrictModeProvider()
            ? .pausedByStrictMode(GitHubUpdatePolicy.strictModePausedMessage)
            : .idle

        cleanupStaleUpdates()
    }

    public var staticUserAgent: String {
        "DroidLink/\(currentVersion)"
    }

    public func onStrictModeChanged(_ enabled: Bool) {
        if enabled {
            cancelDownload()
            activeCheckTask?.cancel()
            activeCheckTask = nil
            state = .pausedByStrictMode(GitHubUpdatePolicy.strictModePausedMessage)
        } else if case .pausedByStrictMode = state {
            state = .idle
        }
    }

    public func dismissBannerForSession() {
        bannerDismissedForSession = true
    }

    public func skipVersion(_ tagName: String) {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        skippedReleaseTag = trimmed
        defaults.set(trimmed, forKey: Self.skippedTagDefaultsKey)
        bannerDismissedForSession = true
        state = .upToDate(currentVersion: currentVersion, checkedAtMs: lastCheckedEpochMs)
    }

    public func clearSkippedVersion() {
        skippedReleaseTag = nil
        defaults.removeObject(forKey: Self.skippedTagDefaultsKey)
    }

    /// Event-driven launch/foreground check (zero background polling timers; throttled to once per 24h).
    public func onAppForegrounded() {
        if lanOnlyStrictModeProvider() {
            state = .pausedByStrictMode(GitHubUpdatePolicy.strictModePausedMessage)
            return
        }
        guard autoCheckEnabled else { return }
        switch state {
        case .downloading, .verifying, .readyToInstall:
            return
        default:
            break
        }
        triggerCheck(manual: false)
    }

    public func triggerCheck(manual: Bool = true) {
        if lanOnlyStrictModeProvider() {
            state = .pausedByStrictMode(GitHubUpdatePolicy.strictModePausedMessage)
            return
        }
        if !manual && !autoCheckEnabled { return }
        activeCheckTask?.cancel()
        activeCheckTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.checkForUpdates(manual: manual)
        }
    }

    @discardableResult
    public func checkForUpdates(manual: Bool = false) async -> GitHubUpdateState {
        if lanOnlyStrictModeProvider() {
            let paused = GitHubUpdateState.pausedByStrictMode(GitHubUpdatePolicy.strictModePausedMessage)
            state = paused
            return paused
        }

        let now = clockMs()
        if !manual {
            guard autoCheckEnabled else { return state }
            if lastCheckedEpochMs > 0 {
                let elapsed = now - lastCheckedEpochMs
                if elapsed >= 0 && elapsed < GitHubUpdatePolicy.checkThrottleMs {
                    return state
                }
            }
        }

        state = .checking
        installFeedbackMessage = nil

        do {
            let response = try await transport.fetchText(
                url: GitHubUpdatePolicy.latestReleaseURL,
                userAgent: staticUserAgent,
                acceptHeader: "application/vnd.github+json"
            )
            switch response.statusCode {
            case 200:
                guard let data = response.body.data(using: .utf8),
                      let dto = try? JSONDecoder().decode(GitHubReleaseDTO.self, from: data) else {
                    let err = GitHubUpdateState.error(message: "Unable to read release metadata from GitHub.", release: nil)
                    state = err
                    return err
                }
                recordCheckTimestamp(now)

                if dto.draft || dto.prerelease {
                    let upToDate = GitHubUpdateState.upToDate(currentVersion: currentVersion, checkedAtMs: now)
                    state = upToDate
                    return upToDate
                }

                guard let parsed = GitHubUpdatePolicy.parseSemVer(dto.tagName),
                      parsed.preRelease == nil,
                      GitHubUpdatePolicy.isNewerVersion(candidateTag: dto.tagName, currentVersion: currentVersion) else {
                    let upToDate = GitHubUpdateState.upToDate(currentVersion: currentVersion, checkedAtMs: now)
                    state = upToDate
                    return upToDate
                }

                if !manual,
                   let skipped = skippedReleaseTag,
                   !skipped.isEmpty,
                   skipped.caseInsensitiveCompare(dto.tagName) == .orderedSame {
                    let suppressed = GitHubUpdateState.upToDate(currentVersion: currentVersion, checkedAtMs: now)
                    state = suppressed
                    return suppressed
                }

                let macAsset = GitHubUpdatePolicy.selectMacAsset(from: dto.assets)
                let checksumAsset = GitHubUpdatePolicy.selectChecksumAsset(from: dto.assets, targetAssetName: macAsset?.name)
                let currentNotes = GitHubUpdatePolicy.extractCurrentReleaseNotes(
                    body: dto.body ?? "",
                    targetVersion: dto.tagName
                )
                let safeHtmlUrl = GitHubUpdatePolicy.isAllowedHttpsURLString(dto.htmlUrl)
                    ? dto.htmlUrl
                    : "https://github.com/\(GitHubUpdatePolicy.repositorySlug)/releases/latest"

                let release = ReleaseUpdateInfo(
                    tagName: dto.tagName,
                    versionName: parsed.canonicalCore,
                    title: (dto.name?.isEmpty == false ? dto.name! : "DroidLink \(dto.tagName)"),
                    currentNotes: currentNotes,
                    htmlUrl: safeHtmlUrl,
                    publishedAt: dto.publishedAt,
                    macAsset: macAsset,
                    checksumAsset: checksumAsset
                )
                bannerDismissedForSession = false
                let available = GitHubUpdateState.updateAvailable(release)
                state = available
                maybePostReleaseNotification(release)
                return available

            case 403, 429:
                recordCheckTimestamp(now)
                let err = GitHubUpdateState.error(
                    message: "GitHub API rate limit reached. Please try again later.",
                    release: nil
                )
                state = err
                return err

            case 404:
                recordCheckTimestamp(now)
                let upToDate = GitHubUpdateState.upToDate(currentVersion: currentVersion, checkedAtMs: now)
                state = upToDate
                return upToDate

            default:
                let err = GitHubUpdateState.error(
                    message: "Update check unavailable right now (HTTP \(response.statusCode)).",
                    release: nil
                )
                state = err
                return err
            }
        } catch let transportErr as UpdateTransportError {
            if case .untrustedHost(let host) = transportErr {
                onAuditEvent?("update_blocked_untrusted_host", "Blocked update response from untrusted host: \(host)")
                let err = GitHubUpdateState.error(message: "Blocked update response from an untrusted host.", release: nil)
                state = err
                return err
            }
            let err = GitHubUpdateState.error(
                message: "Unable to check GitHub Releases. Verify network connection and try again.",
                release: nil
            )
            state = err
            return err
        } catch {
            let err = GitHubUpdateState.error(
                message: "Unable to check GitHub Releases. Verify network connection and try again.",
                release: nil
            )
            state = err
            return err
        }
    }

    public func startDownload(_ release: ReleaseUpdateInfo) {
        if lanOnlyStrictModeProvider() {
            state = .pausedByStrictMode(GitHubUpdatePolicy.strictModePausedMessage)
            return
        }
        activeDownloadTask?.cancel()
        activeDownloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.downloadAndVerify(release: release)
        }
    }

    @discardableResult
    public func downloadAndVerify(release: ReleaseUpdateInfo) async -> GitHubUpdateState {
        if lanOnlyStrictModeProvider() {
            let paused = GitHubUpdateState.pausedByStrictMode(GitHubUpdatePolicy.strictModePausedMessage)
            state = paused
            return paused
        }

        guard let asset = release.macAsset,
              let downloadURL = URL(string: asset.browserDownloadUrl),
              GitHubUpdatePolicy.isAllowedHttpsURL(downloadURL) else {
            let err = GitHubUpdateState.error(
                message: "No trusted macOS .dmg or .zip asset was found in release \(release.tagName).",
                release: release
            )
            state = err
            return err
        }

        cleanupStaleUpdates()
        try? FileManager.default.createDirectory(at: updatesDirectory, withIntermediateDirectories: true)

        let safeName = GitHubUpdatePolicy.sanitizeFileName(asset.name)
        let tmpURL = updatesDirectory.appendingPathComponent("\(safeName).tmp")
        let finalURL = updatesDirectory.appendingPathComponent(safeName)

        state = .downloading(release: release, progressPct: 0, bytesRead: 0, totalBytes: asset.size)

        do {
            try await transport.downloadFile(
                url: downloadURL,
                userAgent: staticUserAgent,
                destinationURL: tmpURL
            ) { [weak self] bytesRead, totalBytes in
                let effectiveTotal = totalBytes > 0 ? totalBytes : asset.size
                let pct = effectiveTotal > 0 ? min(100, max(0, Int((bytesRead * 100) / effectiveTotal))) : 0
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .downloading = self.state {
                        self.state = .downloading(
                            release: release,
                            progressPct: pct,
                            bytesRead: bytesRead,
                            totalBytes: effectiveTotal
                        )
                    }
                }
            }

            state = .verifying(release)

            let actualSha = try GitHubUpdatePolicy.computeFileSha256(url: tmpURL)
            let expectedSha = await resolveExpectedSha256(release: release, asset: asset)

            if let expectedSha {
                if !GitHubUpdatePolicy.constantTimeEqualsHex(actualSha, expectedSha) {
                    try? FileManager.default.removeItem(at: tmpURL)
                    try? FileManager.default.removeItem(at: finalURL)
                    onAuditEvent?(
                        "update_checksum_mismatch",
                        "Deleted \(asset.name) for \(release.tagName): SHA-256 mismatch (expected=\(expectedSha.prefix(12)) actual=\(actualSha.prefix(12)))"
                    )
                    let err = GitHubUpdateState.error(
                        message: "SHA-256 integrity verification failed for \(asset.name). Downloaded file was deleted.",
                        release: release
                    )
                    state = err
                    return err
                }
            }

            let fm = FileManager.default
            if fm.fileExists(atPath: finalURL.path) {
                try? fm.removeItem(at: finalURL)
            }
            try fm.moveItem(at: tmpURL, to: finalURL)

            let verified = expectedSha != nil
            onAuditEvent?(
                verified ? "update_download_verified" : "update_download_unverified",
                "Prepared \(asset.name) (\(release.tagName)) sha256=\(actualSha.prefix(16)) verified=\(verified)"
            )
            let ready = GitHubUpdateState.readyToInstall(
                release: release,
                fileURL: finalURL,
                verified: verified,
                sha256Hex: actualSha
            )
            state = ready
            return ready
        } catch let transportErr as UpdateTransportError {
            try? FileManager.default.removeItem(at: tmpURL)
            switch transportErr {
            case .cancelled:
                let avail = GitHubUpdateState.updateAvailable(release)
                state = avail
                return avail
            case .untrustedHost(let host):
                onAuditEvent?("update_blocked_untrusted_host", "Blocked download redirect to untrusted host: \(host)")
                let err = GitHubUpdateState.error(message: "Blocked download redirect to an untrusted host.", release: release)
                state = err
                return err
            default:
                let err = GitHubUpdateState.error(message: "Download interrupted. Check connection and try again.", release: release)
                state = err
                return err
            }
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: tmpURL)
            let avail = GitHubUpdateState.updateAvailable(release)
            state = avail
            return avail
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            let err = GitHubUpdateState.error(message: "Download failed. Please try again later.", release: release)
            state = err
            return err
        }
    }

    private func resolveExpectedSha256(release: ReleaseUpdateInfo, asset: GitHubAssetDTO) async -> String? {
        if let digestSha = GitHubUpdatePolicy.parseAssetDigestSha256(asset.digest) {
            return digestSha
        }
        guard let checksumAsset = release.checksumAsset,
              let url = URL(string: checksumAsset.browserDownloadUrl),
              GitHubUpdatePolicy.isAllowedHttpsURL(url) else {
            return nil
        }
        guard let resp = try? await transport.fetchText(
            url: url,
            userAgent: staticUserAgent,
            acceptHeader: "text/plain"
        ), (200...299).contains(resp.statusCode) else {
            return nil
        }
        return GitHubUpdatePolicy.parseExpectedSha256(checksumText: resp.body, targetFileName: asset.name)
    }

    public func cancelDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        if case .downloading(let release, _, _, _) = state {
            state = .updateAvailable(release)
        }
    }

    public func cleanupStaleUpdates() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: updatesDirectory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in items {
            let ext = url.pathExtension.lowercased()
            if ext == "dmg" || ext == "zip" || ext == "tmp" {
                try? fm.removeItem(at: url)
            }
        }
    }

    #if os(macOS)
    public func openDownloadedFile(_ fileURL: URL) {
        NSWorkspace.shared.open(fileURL)
        installFeedbackMessage = "Opened \(fileURL.lastPathComponent) in Finder."
    }

    /// Mounts `.dmg` via `/usr/bin/hdiutil attach -nobrowse` (or extracts `.zip` via `ditto`),
    /// validates matching bundle identifier, and safely replaces a writable `/Applications/DroidLink.app`
    /// with automatic fallback to opening the downloaded file.
    public func installDownloadedUpdate(from fileURL: URL) async -> UpdateInstallResult {
        let expectedId = expectedBundleIdentifier
        let result = await Task.detached(priority: .userInitiated) {
            Self.performMacInstallHandoff(fileURL: fileURL, expectedBundleId: expectedId)
        }.value

        switch result {
        case .replacedAndRelaunching(let appURL):
            installFeedbackMessage = "Updated \(appURL.lastPathComponent). Relaunching…"
            onAuditEvent?("update_installed", "Replaced \(appURL.path) from \(fileURL.lastPathComponent)")
            if Bundle.main.bundleIdentifier != nil {
                NSApp.terminate(nil)
            }
        case .fallbackRequired(let reason, _):
            installFeedbackMessage = reason
        }
        return result
    }

    private nonisolated static func performMacInstallHandoff(
        fileURL: URL,
        expectedBundleId: String?
    ) -> UpdateInstallResult {
        let fm = FileManager.default
        let ext = fileURL.pathExtension.lowercased()
        let runningBundleURL = Bundle.main.bundleURL
        let targetAppURL: URL = {
            let path = runningBundleURL.path
            if runningBundleURL.pathExtension.lowercased() == "app",
               !path.hasPrefix("/Volumes/"),
               !path.contains("/AppTranslocation/"),
               fm.fileExists(atPath: path) {
                return runningBundleURL
            }
            return URL(fileURLWithPath: "/Applications/DroidLink.app")
        }()

        if ext == "dmg" {
            let mountResult = runSystemTool(
                "/usr/bin/hdiutil",
                arguments: ["attach", "-nobrowse", "-plist", fileURL.path]
            )
            guard mountResult.status == 0,
                  let mountPoint = parseHdiutilMountPoint(from: mountResult.stdoutData) else {
                return .fallbackRequired(
                    reason: "Could not auto-mount disk image. Click Open Downloaded File to install manually.",
                    downloadedFileURL: fileURL
                )
            }
            defer {
                _ = runSystemTool("/usr/bin/hdiutil", arguments: ["detach", "-quiet", mountPoint.path])
            }
            guard let stagedApp = locateDroidLinkApp(in: mountPoint) else {
                return .fallbackRequired(
                    reason: "DroidLink.app was not found inside the mounted image. Click Open Downloaded File.",
                    downloadedFileURL: fileURL
                )
            }
            return replaceInstalledAppIfWritable(
                stagedApp: stagedApp,
                targetAppURL: targetAppURL,
                expectedBundleId: expectedBundleId,
                fallbackSourceURL: fileURL
            )
        } else if ext == "zip" {
            let extractDir = fm.temporaryDirectory.appendingPathComponent("DroidLinkUpdate-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: extractDir) }

            let unzip = runSystemTool("/usr/bin/ditto", arguments: ["-x", "-k", fileURL.path, extractDir.path])
            guard unzip.status == 0, let stagedApp = locateDroidLinkApp(in: extractDir) else {
                return .fallbackRequired(
                    reason: "Could not extract update archive automatically. Click Open Downloaded File.",
                    downloadedFileURL: fileURL
                )
            }
            return replaceInstalledAppIfWritable(
                stagedApp: stagedApp,
                targetAppURL: targetAppURL,
                expectedBundleId: expectedBundleId,
                fallbackSourceURL: fileURL
            )
        } else {
            return .fallbackRequired(
                reason: "Click Open Downloaded File to complete installation.",
                downloadedFileURL: fileURL
            )
        }
    }

    private nonisolated static func replaceInstalledAppIfWritable(
        stagedApp: URL,
        targetAppURL: URL,
        expectedBundleId: String?,
        fallbackSourceURL: URL
    ) -> UpdateInstallResult {
        let fm = FileManager.default
        let stagedBundleId = Bundle(url: stagedApp)?.bundleIdentifier
        if let expectedBundleId, !expectedBundleId.isEmpty,
           let stagedBundleId, stagedBundleId != expectedBundleId {
            return .fallbackRequired(
                reason: "Bundle identifier mismatch (\(stagedBundleId)). Click Open Downloaded File to inspect manually.",
                downloadedFileURL: fallbackSourceURL
            )
        }

        guard fm.fileExists(atPath: targetAppURL.path),
              fm.isWritableFile(atPath: targetAppURL.deletingLastPathComponent().path),
              fm.isWritableFile(atPath: targetAppURL.path) else {
            return .fallbackRequired(
                reason: "/Applications/DroidLink.app is not writable. Click Open Downloaded File to drag DroidLink into Applications.",
                downloadedFileURL: fallbackSourceURL
            )
        }

        let backupURL = targetAppURL.deletingLastPathComponent()
            .appendingPathComponent(".DroidLink.app.backup-\(UUID().uuidString)")
        do {
            try fm.moveItem(at: targetAppURL, to: backupURL)
            do {
                try fm.copyItem(at: stagedApp, to: targetAppURL)
                try? fm.removeItem(at: backupURL)
            } catch {
                // Restore original app cleanly on copy failure
                try? fm.removeItem(at: targetAppURL)
                try? fm.moveItem(at: backupURL, to: targetAppURL)
                return .fallbackRequired(
                    reason: "macOS prevented automatic replacement. Click Open Downloaded File to update manually.",
                    downloadedFileURL: fallbackSourceURL
                )
            }
            if Bundle.main.bundleIdentifier != nil {
                launchDeferredRelaunch(
                    waitingForPid: ProcessInfo.processInfo.processIdentifier,
                    appURL: targetAppURL
                )
            }
            return .replacedAndRelaunching(appURL: targetAppURL)
        } catch {
            return .fallbackRequired(
                reason: "macOS permissions prevented automatic replacement. Click Open Downloaded File to update manually.",
                downloadedFileURL: fallbackSourceURL
            )
        }
    }

    internal nonisolated static func makeDeferredRelaunchArguments(pid: Int32, appPath: String) -> [String] {
        [
            "-c",
            "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$2\"",
            "--",
            String(pid),
            appPath
        ]
    }

    private nonisolated static func launchDeferredRelaunch(waitingForPid pid: Int32, appURL: URL) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = makeDeferredRelaunchArguments(pid: pid, appPath: appURL.path)
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    internal nonisolated static func locateDroidLinkApp(in directory: URL) -> URL? {
        let fm = FileManager.default
        let direct = directory.appendingPathComponent("DroidLink.app")
        if fm.fileExists(atPath: direct.path) {
            return direct
        }
        guard let children = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        if let topLevelApp = children.first(where: { $0.pathExtension.lowercased() == "app" }) {
            return topLevelApp
        }
        // Support archives wrapped in a single release directory (e.g. DroidLink-v3.1.1/DroidLink.app)
        for child in children {
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let nestedDirect = child.appendingPathComponent("DroidLink.app")
            if fm.fileExists(atPath: nestedDirect.path) {
                return nestedDirect
            }
            if let nestedChildren = try? fm.contentsOfDirectory(
                at: child,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ), let nestedApp = nestedChildren.first(where: { $0.pathExtension.lowercased() == "app" }) {
                return nestedApp
            }
        }
        return nil
    }

    private nonisolated static func parseHdiutilMountPoint(from plistData: Data) -> URL? {
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else {
            return nil
        }
        for entity in entities {
            if let mountPath = entity["mount-point"] as? String, !mountPath.isEmpty {
                return URL(fileURLWithPath: mountPath)
            }
        }
        return nil
    }

    private nonisolated static func runSystemTool(_ executablePath: String, arguments: [String]) -> (status: Int32, stdoutData: Data) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, data)
        } catch {
            return (-1, Data())
        }
    }
    #endif

    private func recordCheckTimestamp(_ epochMs: Int64) {
        lastCheckedEpochMs = epochMs
        defaults.set(NSNumber(value: epochMs), forKey: Self.lastCheckDefaultsKey)
    }

    /// CI-safe notification dispatch: touches `UNUserNotificationCenter.current()` ONLY when running
    /// inside a bundled `.app` (`Bundle.main.bundleIdentifier != nil`) so `swift test` never crashes.
    private func maybePostReleaseNotification(_ release: ReleaseUpdateInfo) {
        #if canImport(UserNotifications)
        guard Bundle.main.bundleIdentifier != nil else { return }
        if let lastNotified = defaults.string(forKey: Self.lastNotifiedTagDefaultsKey),
           lastNotified.caseInsensitiveCompare(release.tagName) == .orderedSame {
            return
        }

        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = "DroidLink \(release.tagName) Available"
        let summaryLine = release.currentNotes
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "#-*"))) }
            .first(where: { !$0.isEmpty }) ?? "A verified GitHub release is ready to inspect."
        content.body = summaryLine
        content.sound = nil

        let request = UNNotificationRequest(
            identifier: "droidlink.github.update.\(release.tagName)",
            content: content,
            trigger: nil
        )
        let tagToPersist = release.tagName
        center.add(request) { [weak self] error in
            guard error == nil else { return }
            Task { @MainActor [weak self] in
                self?.defaults.set(tagToPersist, forKey: Self.lastNotifiedTagDefaultsKey)
            }
        }
        #endif
    }

    private static func defaultUpdatesDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches
            .appendingPathComponent("DroidLink", isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
    }
}

// =============================================================================
// 5. SwiftUI Views (Obsidian-Slate Dark + Alabaster Light Continuity Theme)
// =============================================================================

#if os(macOS)
public struct MacUpdateAvailableBanner: View {
    @ObservedObject private var updater: GitHubAppUpdater
    private let compact: Bool
    @State private var previewRelease: ReleaseUpdateInfo?
    @State private var pendingUnverifiedInstall: (ReleaseUpdateInfo, URL, String)?

    public init(updater: GitHubAppUpdater, compact: Bool = false) {
        self.updater = updater
        self.compact = compact
    }

    public var body: some View {
        Group {
            switch updater.state {
            case .updateAvailable(let release) where !updater.bannerDismissedForSession:
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(ContinuityTheme.skyBlue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("DroidLink \(release.tagName) Available")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        if !compact {
                            Text("Verified GitHub Release · Zero telemetry")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Button("Later") {
                        updater.dismissBannerForSession()
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    Button("View") {
                        previewRelease = release
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.skyBlue)
                    .controlSize(.mini)
                }
                .padding(.horizontal, compact ? 10 : 14)
                .padding(.vertical, compact ? 7 : 9)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ContinuityTheme.cardSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(ContinuityTheme.skyBlue.opacity(0.55), lineWidth: 1)
                )
                .accessibilityElement(children: .contain)
                .accessibilityLabel("DroidLink \(release.tagName) update available")

            case .downloading(let release, let pct, _, _):
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Downloading \(release.tagName)…")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Text("\(pct)%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(ContinuityTheme.skyBlue)
                    }
                    ProgressView(value: Double(pct) / 100.0)
                        .tint(ContinuityTheme.skyBlue)
                }
                .padding(.horizontal, compact ? 10 : 14)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ContinuityTheme.cardSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(ContinuityTheme.skyBlue.opacity(0.45), lineWidth: 1)
                )

            case .readyToInstall(let release, let fileURL, let verified, let sha256):
                HStack(spacing: 10) {
                    Image(systemName: verified ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(verified ? ContinuityTheme.emerald : ContinuityTheme.amber)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("DroidLink \(release.tagName) Ready")
                            .font(.caption.weight(.semibold))
                        Text(verified ? "SHA-256 verified" : "Unverified release · confirmation required")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Install") {
                        if verified {
                            Task { _ = await updater.installDownloadedUpdate(from: fileURL) }
                        } else {
                            pendingUnverifiedInstall = (release, fileURL, sha256)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.emerald)
                    .controlSize(.mini)
                }
                .padding(.horizontal, compact ? 10 : 14)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ContinuityTheme.cardSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(ContinuityTheme.emerald.opacity(0.55), lineWidth: 1)
                )

            default:
                EmptyView()
            }
        }
        .sheet(item: $previewRelease) { release in
            MacReleaseNotesSheet(
                release: release,
                onDownloadAndUpdate: {
                    previewRelease = nil
                    updater.startDownload(release)
                },
                onLater: {
                    previewRelease = nil
                    updater.dismissBannerForSession()
                },
                onSkipVersion: {
                    previewRelease = nil
                    updater.skipVersion(release.tagName)
                }
            )
        }
        .alert(
            "Unverified Release Checksum",
            isPresented: Binding(
                get: { pendingUnverifiedInstall != nil },
                set: { if !$0 { pendingUnverifiedInstall = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { pendingUnverifiedInstall = nil }
            Button("Install Anyway") {
                if let pending = pendingUnverifiedInstall {
                    pendingUnverifiedInstall = nil
                    Task { _ = await updater.installDownloadedUpdate(from: pending.1) }
                }
            }
        } message: {
            if let pending = pendingUnverifiedInstall {
                Text("Release \(pending.0.tagName) did not publish a SHA-256 checksum. Local SHA-256:\n\(pending.2)\n\nContinue only if you trust this release.")
            }
        }
    }
}

public struct MacGitHubUpdaterCard: View {
    @ObservedObject private var updater: GitHubAppUpdater
    @State private var previewRelease: ReleaseUpdateInfo?
    @State private var pendingUnverifiedInstall: (ReleaseUpdateInfo, URL, String)?

    public init(updater: GitHubAppUpdater) {
        self.updater = updater
    }

    public var body: some View {
        ContinuityBentoCard(highlightBorder: borderColor) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Label("GitHub Release Updater", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ContinuityTheme.skyBlue)
                    Spacer()
                    ContinuityStatusPill(
                        title: "v\(updater.currentVersion)",
                        symbol: "checkmark.shield.fill",
                        tint: ContinuityTheme.emerald
                    )
                }

                Toggle("Auto-check GitHub Releases on launch (throttled every 24h)", isOn: $updater.autoCheckEnabled)
                    .font(.caption)
                    .accessibilityLabel("Auto-check GitHub Releases on launch")

                statusSection

                if let feedback = updater.installFeedbackMessage, !feedback.isEmpty {
                    Text(feedback)
                        .font(.caption2)
                        .foregroundStyle(ContinuityTheme.amber)
                }

                HStack {
                    Text(lastCheckedSummary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") {
                        updater.triggerCheck(manual: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBusyOrPaused)
                    .accessibilityLabel("Check for GitHub updates now")
                }
            }
        }
        .sheet(item: $previewRelease) { release in
            MacReleaseNotesSheet(
                release: release,
                onDownloadAndUpdate: {
                    previewRelease = nil
                    updater.startDownload(release)
                },
                onLater: {
                    previewRelease = nil
                    updater.dismissBannerForSession()
                },
                onSkipVersion: {
                    previewRelease = nil
                    updater.skipVersion(release.tagName)
                }
            )
        }
        .alert(
            "Unverified Release Checksum",
            isPresented: Binding(
                get: { pendingUnverifiedInstall != nil },
                set: { if !$0 { pendingUnverifiedInstall = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { pendingUnverifiedInstall = nil }
            Button("Install Anyway") {
                if let pending = pendingUnverifiedInstall {
                    pendingUnverifiedInstall = nil
                    Task { _ = await updater.installDownloadedUpdate(from: pending.1) }
                }
            }
        } message: {
            if let pending = pendingUnverifiedInstall {
                Text("Release \(pending.0.tagName) did not publish a SHA-256 checksum. Local SHA-256:\n\(pending.2)\n\nContinue only if you trust this release.")
            }
        }
    }

    private var borderColor: Color? {
        switch updater.state {
        case .updateAvailable: return ContinuityTheme.skyBlue.opacity(0.55)
        case .readyToInstall: return ContinuityTheme.emerald.opacity(0.55)
        case .error: return ContinuityTheme.crimson.opacity(0.45)
        default: return nil
        }
    }

    private var isBusyOrPaused: Bool {
        switch updater.state {
        case .checking, .downloading, .verifying, .pausedByStrictMode:
            return true
        default:
            return false
        }
    }

    private var lastCheckedSummary: String {
        guard updater.lastCheckedEpochMs > 0 else {
            return "Zero telemetry · Public GitHub Releases only"
        }
        let date = Date(timeIntervalSince1970: Double(updater.lastCheckedEpochMs) / 1000.0)
        let formatted = DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short)
        return "Last checked: \(formatted)"
    }

    @ViewBuilder
    private var statusSection: some View {
        switch updater.state {
        case .idle:
            Text("Checks only github.com/akarsh-tiwari/droidlink releases with mandatory SHA-256 verification.")
                .font(.caption2)
                .foregroundStyle(.secondary)

        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking GitHub Releases…")
                    .font(.caption)
            }

        case .upToDate(let current, _):
            Label("DroidLink v\(current) is up to date.", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(ContinuityTheme.emerald)

        case .pausedByStrictMode(let msg):
            Label(msg, systemImage: "lock.shield.fill")
                .font(.caption)
                .foregroundStyle(ContinuityTheme.amber)

        case .updateAvailable(let release):
            VStack(alignment: .leading, spacing: 8) {
                Text("New Release Available: \(release.tagName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ContinuityTheme.skyBlue)
                Text(release.currentNotes)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                HStack(spacing: 8) {
                    Button("Download & Update") {
                        updater.startDownload(release)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.skyBlue)
                    .controlSize(.small)

                    Button("Release Notes") {
                        previewRelease = release
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    Button("Later") {
                        updater.dismissBannerForSession()
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                    Button("Skip This Version") {
                        updater.skipVersion(release.tagName)
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }

        case .downloading(let release, let pct, let bytesRead, let totalBytes):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Downloading \(release.tagName)…")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    let readStr = ByteCountFormatter.string(fromByteCount: bytesRead, countStyle: .file)
                    let totalStr = totalBytes > 0 ? " / \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))" : ""
                    Text("\(pct)% · \(readStr)\(totalStr)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: Double(pct) / 100.0)
                    .tint(ContinuityTheme.skyBlue)
                Button("Cancel Download") {
                    updater.cancelDownload()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

        case .verifying(let release):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Verifying SHA-256 integrity for \(release.tagName)…")
                    .font(.caption)
            }

        case .readyToInstall(let release, let fileURL, let verified, let sha256):
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    verified
                        ? "SHA-256 verified for \(release.tagName)."
                        : "Downloaded \(release.tagName) without a published SHA-256 checksum.",
                    systemImage: verified ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(verified ? ContinuityTheme.emerald : ContinuityTheme.amber)

                Text("SHA-256: \(sha256.prefix(24))…")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Button("Install & Relaunch") {
                        if verified {
                            Task { _ = await updater.installDownloadedUpdate(from: fileURL) }
                        } else {
                            pendingUnverifiedInstall = (release, fileURL, sha256)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.emerald)
                    .controlSize(.small)

                    Button("Open Downloaded File") {
                        updater.openDownloadedFile(fileURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

        case .error(let message, _):
            Label(message, systemImage: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(ContinuityTheme.crimson)
        }
    }
}

public struct MacReleaseNotesSheet: View {
    public let release: ReleaseUpdateInfo
    public let onDownloadAndUpdate: () -> Void
    public let onLater: () -> Void
    public let onSkipVersion: () -> Void

    public init(
        release: ReleaseUpdateInfo,
        onDownloadAndUpdate: @escaping () -> Void,
        onLater: @escaping () -> Void,
        onSkipVersion: @escaping () -> Void
    ) {
        self.release = release
        self.onDownloadAndUpdate = onDownloadAndUpdate
        self.onLater = onLater
        self.onSkipVersion = onSkipVersion
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(release.title)
                        .font(.title3.weight(.bold))
                    Text("Release notes for \(release.tagName) only · Verified HTTPS")
                        .font(.caption)
                        .foregroundStyle(ContinuityTheme.skyBlue)
                }
                Spacer()
                ContinuityStatusPill(title: release.tagName, symbol: "tag.fill", tint: ContinuityTheme.skyBlue)
            }

            Divider().overlay(ContinuityTheme.hairlineBorder)

            ScrollView {
                Text(release.currentNotes)
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(12)
            }
            .frame(minHeight: 180, maxHeight: 300)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(ContinuityTheme.elevatedSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1)
            )

            Text("Direct HTTPS from GitHub Releases · Zero accounts · Zero telemetry · Built with DroidLink by Vaibhav Tripathi")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("Skip This Version") {
                    onSkipVersion()
                }
                .buttonStyle(.bordered)

                Button("Later") {
                    onLater()
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Download & Update") {
                    onDownloadAndUpdate()
                }
                .buttonStyle(.borderedProminent)
                .tint(ContinuityTheme.skyBlue)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(ContinuityTheme.canvas)
    }
}
#endif
