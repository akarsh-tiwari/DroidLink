// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import Foundation
import Testing
@testable @preconcurrency import DroidLink

@Suite("FEAT-24 GitHub App Updater")
struct GitHubAppUpdaterTests {

    private final class MockUpdateTransport: UpdateHTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var _fetchCalls = 0
        private var _downloadCalls = 0
        private var _seenURLs: [URL] = []
        private var _seenUserAgents: [String] = []
        private var _seenAcceptHeaders: [String] = []

        var fetchHandler: @Sendable (URL, String, String) async throws -> UpdateHTTPTextResponse
        var downloadHandler: @Sendable (URL, String, URL, @escaping @Sendable (Int64, Int64) -> Void) async throws -> Void

        init(
            fetchHandler: @escaping @Sendable (URL, String, String) async throws -> UpdateHTTPTextResponse = { _, _, _ in
                UpdateHTTPTextResponse(statusCode: 404, body: "{}")
            },
            downloadHandler: @escaping @Sendable (URL, String, URL, @escaping @Sendable (Int64, Int64) -> Void) async throws -> Void = { _, _, dest, onProgress in
                let data = Data("mock-dmg-bytes".utf8)
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: dest)
                onProgress(Int64(data.count), Int64(data.count))
            }
        ) {
            self.fetchHandler = fetchHandler
            self.downloadHandler = downloadHandler
        }

        var fetchCalls: Int {
            lock.lock()
            defer { lock.unlock() }
            return _fetchCalls
        }

        var downloadCalls: Int {
            lock.lock()
            defer { lock.unlock() }
            return _downloadCalls
        }

        var lastURL: URL? {
            lock.lock()
            defer { lock.unlock() }
            return _seenURLs.last
        }

        var lastUserAgent: String? {
            lock.lock()
            defer { lock.unlock() }
            return _seenUserAgents.last
        }

        var lastAcceptHeader: String? {
            lock.lock()
            defer { lock.unlock() }
            return _seenAcceptHeaders.last
        }

        func fetchText(url: URL, userAgent: String, acceptHeader: String) async throws -> UpdateHTTPTextResponse {
            lock.lock()
            _fetchCalls += 1
            _seenURLs.append(url)
            _seenUserAgents.append(userAgent)
            _seenAcceptHeaders.append(acceptHeader)
            lock.unlock()
            return try await fetchHandler(url, userAgent, acceptHeader)
        }

        func downloadFile(
            url: URL,
            userAgent: String,
            destinationURL: URL,
            onProgress: @escaping @Sendable (Int64, Int64) -> Void
        ) async throws {
            lock.lock()
            _downloadCalls += 1
            _seenURLs.append(url)
            _seenUserAgents.append(userAgent)
            lock.unlock()
            try await downloadHandler(url, userAgent, destinationURL, onProgress)
        }
    }

    private final class AtomicInt64Box: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: Int64
        init(_ initial: Int64) { self._value = initial }
        var value: Int64 {
            get { lock.lock(); defer { lock.unlock() }; return _value }
            set { lock.lock(); _value = newValue; lock.unlock() }
        }
    }

    private final class AtomicBoolBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: Bool
        init(_ initial: Bool) { self._value = initial }
        var value: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _value }
            set { lock.lock(); _value = newValue; lock.unlock() }
        }
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeIsolatedEnvironment() -> (UserDefaults, String, URL) {
        let suiteName = "com.droidlink.updater.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("droidlink-updater-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (defaults, suiteName, dir)
    }

    // =========================================================================
    // 1. SemVer Comparison & Draft / Pre-release Filtering
    // =========================================================================

    @Test("SemVer comparison handles multi-digit minor versions and v prefix")
    func semVerComparison() {
        #expect(GitHubUpdatePolicy.isNewerVersion(candidateTag: "v3.10.0", currentVersion: "v3.2.0"))
        #expect(GitHubUpdatePolicy.isNewerVersion(candidateTag: "3.10.0", currentVersion: "3.2.9"))
        #expect(!GitHubUpdatePolicy.isNewerVersion(candidateTag: "v3.1.0", currentVersion: "3.1.0"))
        #expect(!GitHubUpdatePolicy.isNewerVersion(candidateTag: "3.1.0", currentVersion: "v3.1.0"))
        #expect(!GitHubUpdatePolicy.isNewerVersion(candidateTag: "v3.0.9", currentVersion: "3.1.0"))
        #expect(GitHubUpdatePolicy.parseSemVer("v3.1.0") == GitHubUpdatePolicy.parseSemVer("3.1.0+310"))
        #expect(GitHubUpdatePolicy.isNewerVersion(candidateTag: "3.2.0", currentVersion: "3.2.0-beta.1"))
        #expect(GitHubUpdatePolicy.parseSemVer("invalid") == nil)
    }

    @Test("Draft and prerelease payloads are ignored")
    @MainActor
    func draftAndPrereleaseIgnored() async {
        let (defaults, suiteName, dir) = makeIsolatedEnvironment()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let payload = """
        {
          "tag_name": "v3.2.0",
          "name": "DroidLink v3.2.0 Beta",
          "draft": false,
          "prerelease": true,
          "html_url": "https://github.com/akarsh-tiwari/droidlink/releases/tag/v3.2.0",
          "assets": []
        }
        """
        let transport = MockUpdateTransport { _, _, _ in
            UpdateHTTPTextResponse(statusCode: 200, body: payload)
        }
        let updater = GitHubAppUpdater(
            currentVersion: "3.1.0",
            lanOnlyStrictModeProvider: { false },
            transport: transport,
            defaults: defaults,
            clockMs: { 1_700_000_000_000 },
            updatesDirectory: dir
        )

        let state = await updater.checkForUpdates(manual: true)
        if case .upToDate(let version, _) = state {
            #expect(version == "3.1.0")
        } else {
            Issue.record("Expected .upToDate for prerelease payload, got \(state)")
        }
    }

    // =========================================================================
    // 2. HTTPS Host Allowlist & Untrusted Redirect Rejection
    // =========================================================================

    @Test("HTTPS host allowlist accepts GitHub release hosts and rejects HTTP or untrusted domains")
    func httpsHostAllowlist() {
        #expect(GitHubUpdatePolicy.isAllowedHttpsURLString("https://api.github.com/repos/akarsh-tiwari/droidlink/releases/latest"))
        #expect(GitHubUpdatePolicy.isAllowedHttpsURLString("https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink.dmg"))
        #expect(GitHubUpdatePolicy.isAllowedHttpsURLString("https://objects.githubusercontent.com/release-asset/DroidLink.dmg"))
        #expect(GitHubUpdatePolicy.isAllowedHttpsURLString("https://release-assets.githubusercontent.com/github-production-release-asset/DroidLink.zip?sig=ok"))
        #expect(GitHubUpdatePolicy.isAllowedHttpsURLString("https://github-releases.githubusercontent.com/12345/DroidLink.dmg"))
        #expect(!GitHubUpdatePolicy.isAllowedHttpsURLString("http://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink.dmg"))
        #expect(!GitHubUpdatePolicy.isAllowedHttpsURLString("http://release-assets.githubusercontent.com/DroidLink.dmg"))
        #expect(!GitHubUpdatePolicy.isAllowedHttpsURLString("https://evil.example.com/DroidLink.dmg"))
        #expect(!GitHubUpdatePolicy.isAllowedHttpsURLString("https://github.com.evil.com/DroidLink.dmg"))
        #expect(!GitHubUpdatePolicy.isAllowedHttpsURLString("https://release-assets.githubusercontent.com.evil.com/DroidLink.dmg"))
        #expect(!GitHubUpdatePolicy.isAllowedHttpsURLString("https://user:pass@github.com/DroidLink.dmg"))
        #expect(!GitHubUpdatePolicy.isAllowedHttpsURLString("https://user:pass@release-assets.githubusercontent.com/DroidLink.dmg"))
    }

    @Test("URLSessionUpdateTransport redirect delegate permits release-assets.githubusercontent.com and blocks untrusted or HTTP redirects")
    func redirectDelegateValidatesEveryHop() {
        let transport = URLSessionUpdateTransport()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let initialURL = URL(string: "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink.zip")!
        var origReq = URLRequest(url: initialURL)
        origReq.setValue("DroidLink/3.1.0", forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: origReq)
        let redirectResp = HTTPURLResponse(url: initialURL, statusCode: 302, httpVersion: nil, headerFields: nil)!

        let allowedTarget = URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/DroidLink.zip")!
        var allowedResult: URLRequest?
        transport.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: redirectResp,
            newRequest: URLRequest(url: allowedTarget)
        ) { req in
            allowedResult = req
        }
        #expect(allowedResult?.url == allowedTarget)
        #expect(allowedResult?.value(forHTTPHeaderField: "User-Agent") == "DroidLink/3.1.0")

        let evilTarget = URL(string: "https://evil.example.com/DroidLink.zip")!
        var blockedResult: URLRequest? = URLRequest(url: evilTarget)
        transport.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: redirectResp,
            newRequest: URLRequest(url: evilTarget)
        ) { req in
            blockedResult = req
        }
        #expect(blockedResult == nil)

        let httpTarget = URL(string: "http://release-assets.githubusercontent.com/DroidLink.zip")!
        var blockedHttpResult: URLRequest? = URLRequest(url: httpTarget)
        transport.urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: redirectResp,
            newRequest: URLRequest(url: httpTarget)
        ) { req in
            blockedHttpResult = req
        }
        #expect(blockedHttpResult == nil)
    }

    @Test("locateDroidLinkApp finds nested DroidLink.app inside extracted zip folder")
    func locateNestedDroidLinkAppInZipExtractDir() throws {
        let (_, _, dir) = makeIsolatedEnvironment()
        defer { try? FileManager.default.removeItem(at: dir) }

        let nestedApp = dir
            .appendingPathComponent("DroidLink-v3.1.1-macOS", isDirectory: true)
            .appendingPathComponent("DroidLink.app", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedApp, withIntermediateDirectories: true)

        let found = GitHubAppUpdater.locateDroidLinkApp(in: dir)
        #expect(found?.standardizedFileURL == nestedApp.standardizedFileURL)
    }

    @Test("Untrusted redirect triggers audit event and returns safe error")
    @MainActor
    func untrustedRedirectRecordsAudit() async {
        let (defaults, suiteName, dir) = makeIsolatedEnvironment()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        var auditEvents: [(String, String)] = []
        let transport = MockUpdateTransport { _, _, _ in
            throw UpdateTransportError.untrustedHost("evil.example")
        }
        let updater = GitHubAppUpdater(
            currentVersion: "3.1.0",
            lanOnlyStrictModeProvider: { false },
            onAuditEvent: { kind, detail in auditEvents.append((kind, detail)) },
            transport: transport,
            defaults: defaults,
            clockMs: { 1_700_000_000_000 },
            updatesDirectory: dir
        )

        let state = await updater.checkForUpdates(manual: true)
        if case .error(let msg, _) = state {
            #expect(msg.lowercased().contains("untrusted"))
        } else {
            Issue.record("Expected error for untrusted host redirect, got \(state)")
        }
        #expect(auditEvents.contains { $0.0 == "update_blocked_untrusted_host" })
    }

    // =========================================================================
    // 3. macOS Asset Selection
    // =========================================================================

    @Test("macOS asset selector prefers .dmg over .zip and matches arm64 or universal")
    func selectMacAssetPreferences() {
        let assets: [GitHubAssetDTO] = [
            GitHubAssetDTO(
                name: "DroidLink-v3.2.0-release.apk",
                browserDownloadUrl: "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-v3.2.0-release.apk"
            ),
            GitHubAssetDTO(
                name: "DroidLink-macOS.zip",
                browserDownloadUrl: "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-macOS.zip"
            ),
            GitHubAssetDTO(
                name: "DroidLink-v3.2.0-x86_64.dmg",
                browserDownloadUrl: "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-v3.2.0-x86_64.dmg"
            ),
            GitHubAssetDTO(
                name: "DroidLink-v3.2.0-universal.dmg",
                browserDownloadUrl: "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-v3.2.0-universal.dmg"
            ),
            GitHubAssetDTO(
                name: "SHA256SUMS.txt",
                browserDownloadUrl: "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/SHA256SUMS.txt"
            )
        ]

        let picked = GitHubUpdatePolicy.selectMacAsset(from: assets, preferArm64: true)
        #expect(picked?.name == "DroidLink-v3.2.0-universal.dmg")

        let checksum = GitHubUpdatePolicy.selectChecksumAsset(from: assets, targetAssetName: picked?.name)
        #expect(checksum?.name == "SHA256SUMS.txt")
    }

    // =========================================================================
    // 4. SHA-256 Verification (Match, Digest, Mismatch Deletion + Audit, Unverified)
    // =========================================================================

    @Test("SHA-256 match accepts download as verified")
    @MainActor
    func sha256MatchAccepted() async {
        let (defaults, suiteName, dir) = makeIsolatedEnvironment()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let payload = Data("verified-droidlink-macos-dmg-v3.2.0".utf8)
        let expected = sha256Hex(payload)
        let release = ReleaseUpdateInfo(
            tagName: "v3.2.0",
            versionName: "3.2.0",
            title: "DroidLink v3.2.0",
            currentNotes: "- Faster AirDrop-style transfers",
            htmlUrl: "https://github.com/akarsh-tiwari/droidlink/releases/tag/v3.2.0",
            publishedAt: "2026-06-01T00:00:00Z",
            macAsset: GitHubAssetDTO(
                name: "DroidLink-macOS.zip",
                browserDownloadUrl: "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-macOS.zip",
                size: Int64(payload.count)
            ),
            checksumAsset: GitHubAssetDTO(
                name: "SHA256SUMS.txt",
                browserDownloadUrl: "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/SHA256SUMS.txt"
            )
        )

        let transport = MockUpdateTransport(
            fetchHandler: { _, _, _ in
                UpdateHTTPTextResponse(statusCode: 200, body: "\(expected)  DroidLink-macOS.zip\n")
            },
            downloadHandler: { _, _, dest, onProgress in
                try payload.write(to: dest)
                onProgress(Int64(payload.count), Int64(payload.count))
            }
        )

        let updater = GitHubAppUpdater(
            currentVersion: "3.1.0",
            lanOnlyStrictModeProvider: { false },
            transport: transport,
            defaults: defaults,
            updatesDirectory: dir
        )

        let result = await updater.downloadAndVerify(release: release)
        if case .readyToInstall(_, let fileURL, let verified, let sha) = result {
            #expect(verified == true)
            #expect(sha == expected)
            #expect(FileManager.default.fileExists(atPath: fileURL.path))
        } else {
            Issue.record("Expected .readyToInstall(verified: true), got \(result)")
        }
    }

    @Test("SHA-256 mismatch deletes temporary file and records security audit event")
    @MainActor
    func sha256MismatchRejectedAndDeleted() async {
        let (defaults, suiteName, dir) = makeIsolatedEnvironment()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let payload = Data("tampered-macos-bundle".utf8)
        let wrongSha = String(repeating: "a", count: 64)
        var auditEvents: [(String, String)] = []
        let release = ReleaseUpdateInfo(
            tagName: "v3.2.0",
            versionName: "3.2.0",
            title: "DroidLink v3.2.0",
            currentNotes: "- Notes",
            htmlUrl: "https://github.com/akarsh-tiwari/droidlink/releases/tag/v3.2.0",
            publishedAt: nil,
            macAsset: GitHubAssetDTO(
                name: "DroidLink-macOS.zip",
                browserDownloadUrl: "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-macOS.zip",
                size: Int64(payload.count)
            ),
            checksumAsset: GitHubAssetDTO(
                name: "SHA256SUMS.txt",
                browserDownloadUrl: "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/SHA256SUMS.txt"
            )
        )

        let transport = MockUpdateTransport(
            fetchHandler: { _, _, _ in
                UpdateHTTPTextResponse(statusCode: 200, body: "\(wrongSha)  DroidLink-macOS.zip\n")
            },
            downloadHandler: { _, _, dest, onProgress in
                try payload.write(to: dest)
                onProgress(Int64(payload.count), Int64(payload.count))
            }
        )

        let updater = GitHubAppUpdater(
            currentVersion: "3.1.0",
            lanOnlyStrictModeProvider: { false },
            onAuditEvent: { kind, detail in auditEvents.append((kind, detail)) },
            transport: transport,
            defaults: defaults,
            updatesDirectory: dir
        )

        let result = await updater.downloadAndVerify(release: release)
        if case .error(let msg, _) = result {
            #expect(msg.contains("SHA-256"))
        } else {
            Issue.record("Expected .error on checksum mismatch, got \(result)")
        }

        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        #expect(remaining.isEmpty)
        #expect(auditEvents.contains { $0.0 == "update_checksum_mismatch" })
    }

    // =========================================================================
    // 5. LAN-Only Strict Mode Gating
    // =========================================================================

    @Test("LAN-Only Strict Mode blocks update checks and downloads with zero network calls")
    @MainActor
    func strictModeBlocksChecksAndDownloads() async {
        let (defaults, suiteName, dir) = makeIsolatedEnvironment()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let strictBox = AtomicBoolBox(true)
        let transport = MockUpdateTransport()
        let updater = GitHubAppUpdater(
            currentVersion: "3.1.0",
            lanOnlyStrictModeProvider: { strictBox.value },
            transport: transport,
            defaults: defaults,
            updatesDirectory: dir
        )

        let autoState = await updater.checkForUpdates(manual: false)
        #expect(autoState == .pausedByStrictMode(GitHubUpdatePolicy.strictModePausedMessage))

        let manualState = await updater.checkForUpdates(manual: true)
        #expect(manualState == .pausedByStrictMode(GitHubUpdatePolicy.strictModePausedMessage))
        #expect(transport.fetchCalls == 0)
        #expect(transport.downloadCalls == 0)

        strictBox.value = false
        updater.onStrictModeChanged(false)
        #expect(updater.state == .idle)
    }

    // =========================================================================
    // 6. 24-Hour Throttle, Skipped Tag Suppression & Rate Limit
    // =========================================================================

    @Test("24-hour throttle and skippedReleaseTag suppression work for auto vs manual checks")
    @MainActor
    func throttleAndSkippedTagSuppression() async {
        let (defaults, suiteName, dir) = makeIsolatedEnvironment()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let clock = AtomicInt64Box(1_700_000_000_000)
        let releaseJSON = """
        {
          "tag_name": "v3.2.0",
          "name": "DroidLink v3.2.0",
          "body": "## v3.2.0\\n- Continuity Dock Upgrade\\n\\n## v3.1.0\\n- Older note",
          "draft": false,
          "prerelease": false,
          "html_url": "https://github.com/akarsh-tiwari/droidlink/releases/tag/v3.2.0",
          "assets": [
            {
              "name": "DroidLink-macOS.zip",
              "browser_download_url": "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-macOS.zip",
              "size": 2048
            }
          ]
        }
        """

        let transport = MockUpdateTransport { _, _, _ in
            UpdateHTTPTextResponse(statusCode: 200, body: releaseJSON)
        }
        let updater = GitHubAppUpdater(
            currentVersion: "3.1.0",
            lanOnlyStrictModeProvider: { false },
            transport: transport,
            defaults: defaults,
            clockMs: { clock.value },
            updatesDirectory: dir
        )

        let first = await updater.checkForUpdates(manual: false)
        if case .updateAvailable(let rel) = first {
            #expect(rel.tagName == "v3.2.0")
            #expect(rel.currentNotes.contains("Continuity Dock Upgrade"))
            #expect(!rel.currentNotes.contains("Older note"))
        } else {
            Issue.record("Expected .updateAvailable on first check, got \(first)")
        }
        #expect(transport.fetchCalls == 1)
        #expect(transport.lastURL == GitHubUpdatePolicy.latestReleaseURL)
        #expect(transport.lastUserAgent == "DroidLink/3.1.0")
        #expect(transport.lastAcceptHeader == "application/vnd.github+json")

        // Auto check within 24h is throttled
        clock.value += 120_000
        _ = await updater.checkForUpdates(manual: false)
        #expect(transport.fetchCalls == 1)

        // Skip v3.2.0 -> auto check after 24h hides it
        updater.skipVersion("v3.2.0")
        clock.value += GitHubUpdatePolicy.checkThrottleMs + 1_000
        let suppressed = await updater.checkForUpdates(manual: false)
        if case .upToDate = suppressed {
            // expected
        } else {
            Issue.record("Expected skipped release to stay hidden on auto check, got \(suppressed)")
        }
        #expect(transport.fetchCalls == 2)

        // Manual check overrides throttle and skippedReleaseTag
        let manual = await updater.checkForUpdates(manual: true)
        if case .updateAvailable(let rel) = manual {
            #expect(rel.tagName == "v3.2.0")
        } else {
            Issue.record("Expected manual check to surface skipped release, got \(manual)")
        }
        #expect(transport.fetchCalls == 3)
    }

    @Test("HTTP 403/429 rate-limit responses produce friendly error without crashing")
    @MainActor
    func rateLimitGracefulHandling() async {
        let (defaults, suiteName, dir) = makeIsolatedEnvironment()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }

        let transport = MockUpdateTransport { _, _, _ in
            UpdateHTTPTextResponse(statusCode: 403, body: #"{"message":"API rate limit exceeded"}"#)
        }
        let updater = GitHubAppUpdater(
            currentVersion: "3.1.0",
            lanOnlyStrictModeProvider: { false },
            transport: transport,
            defaults: defaults,
            clockMs: { 1_700_000_000_000 },
            updatesDirectory: dir
        )

        let state = await updater.checkForUpdates(manual: true)
        if case .error(let msg, _) = state {
            #expect(msg.lowercased().contains("rate limit"))
        } else {
            Issue.record("Expected rate limit error, got \(state)")
        }
    }

    // =========================================================================
    // 7. Current-Version-Only Release Notes Filter
    // =========================================================================

    @Test("extractCurrentReleaseNotes strips older-version sections and provides clean fallback")
    func extractCurrentReleaseNotesFilter() {
        let mixed = """
        ## v3.2.0
        - Verified GitHub Release Updater
        - Native macOS Sequoia Bento polish

        ## v3.0.0
        - Old v3.0.0 feature that must be stripped

        ### Previous Releases
        - v2.9.0 historical note
        """

        let filtered = GitHubUpdatePolicy.extractCurrentReleaseNotes(body: mixed, targetVersion: "v3.2.0")
        #expect(filtered.contains("Verified GitHub Release Updater"))
        #expect(filtered.contains("Native macOS Sequoia Bento polish"))
        #expect(!filtered.contains("Old v3.0.0 feature"))
        #expect(!filtered.contains("v2.9.0 historical note"))

        let hrBody = """
        - Better Wi-Fi Direct handoff

        ---
        **v3.1.0**
        - Previous release bullet
        """
        let hrFiltered = GitHubUpdatePolicy.extractCurrentReleaseNotes(body: hrBody, targetVersion: "v3.2.0")
        #expect(hrFiltered.contains("Better Wi-Fi Direct handoff"))
        #expect(!hrFiltered.contains("Previous release bullet"))

        let emptyFallback = GitHubUpdatePolicy.extractCurrentReleaseNotes(body: "   ", targetVersion: "v3.2.0")
        #expect(emptyFallback == "No release notes published for v3.2.0.")

        let oldOnly = """
        ## v3.0.0
        - Legacy note only
        """
        let oldOnlyFallback = GitHubUpdatePolicy.extractCurrentReleaseNotes(body: oldOnly, targetVersion: "v3.2.0")
        #expect(oldOnlyFallback == "No release notes published for v3.2.0.")
    }
}
