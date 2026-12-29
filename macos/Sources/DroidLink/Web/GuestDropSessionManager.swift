// Built with DroidLink by Vaibhav Tripathi.

import Foundation
import Security

/// Publicly visible (non-sensitive) Guest Drop session status returned by `GET /api/guest/status`.
/// Never exposes the PIN or bearer token.
public struct GuestDropPublicStatus: Codable, Equatable, Sendable {
    public let active: Bool
    public let remainingSeconds: Int
    public let expiresAtEpochMs: Int64?
    public let maxUploadBytes: Int64
    public let uploadedFileCount: Int

    public init(
        active: Bool,
        remainingSeconds: Int,
        expiresAtEpochMs: Int64?,
        maxUploadBytes: Int64,
        uploadedFileCount: Int
    ) {
        self.active = active
        self.remainingSeconds = remainingSeconds
        self.expiresAtEpochMs = expiresAtEpochMs
        self.maxUploadBytes = maxUploadBytes
        self.uploadedFileCount = uploadedFileCount
    }
}

/// Host-only snapshot of an active Guest Drop session (includes the ephemeral 4-digit PIN for local display).
public struct GuestDropHostSession: Equatable, Sendable {
    public let pin: String
    public let sessionToken: String
    public let startedAt: Date
    public let expiresAt: Date
    public let maxUploadBytes: Int64

    public init(
        pin: String,
        sessionToken: String,
        startedAt: Date,
        expiresAt: Date,
        maxUploadBytes: Int64
    ) {
        self.pin = pin
        self.sessionToken = sessionToken
        self.startedAt = startedAt
        self.expiresAt = expiresAt
        self.maxUploadBytes = maxUploadBytes
    }
}

public enum GuestDropAuthOutcome: Equatable, Sendable {
    case authenticated(token: String, expiresAtEpochMs: Int64, remainingSeconds: Int)
    case inactiveOrExpired
    case invalidPin(attemptsRemaining: Int)
    case rateLimited(retryAfterSeconds: Int)
}

public enum GuestDropUploadValidation: Equatable, Sendable {
    case allowed(targetURL: URL, sanitizedFilename: String)
    case rejected(statusCode: Int, reason: String)
}

/// `[FEAT-21]` Ephemeral 10-Minute Temporary Guest Drop Mode Session Manager.
///
/// Security & Battery invariants:
/// - Cryptographically random 32-byte hex token + 4-digit numeric PIN via `SecRandomCopyBytes`.
/// - Strict 600-second TTL with ONE-SHOT expiration timer that runs ONLY while a session is active
///   (zero background timers or CPU usage when idle).
/// - Constant-time comparison for both PIN and bearer token.
/// - Per-client brute-force rate limiting (HTTP 429 lockout).
/// - Strict upload size cap and path-traversal / symlink-escape confinement.
/// - Instant revocation (`revokeSession()`).
public final class GuestDropSessionManager: @unchecked Sendable {

    public static let defaultTtlSeconds: TimeInterval = 600 // 10 minutes
    public static let defaultMaxUploadBytes: Int64 = 512 * 1024 * 1024 // 512 MB
    public static let defaultMaxFailedAttempts: Int = 5
    public static let defaultLockoutSeconds: TimeInterval = 120

    private struct ActiveState {
        let pin: String
        let token: String
        let startedAt: Date
        let expiresAt: Date
        var uploadedCount: Int
    }

    private struct RateLimitEntry {
        var failedCount: Int
        var lockedUntil: Date?
    }

    private let lock = NSLock()
    private let ttlSeconds: TimeInterval
    public let maxUploadBytes: Int64
    private let maxFailedAttempts: Int
    private let lockoutSeconds: TimeInterval
    private let nowProvider: @Sendable () -> Date
    private let timerQueue = DispatchQueue(label: "com.droidlink.guestdrop.expiry", qos: .utility)

    private var activeState: ActiveState?
    private var expiryTimer: DispatchSourceTimer?
    private var rateLimits: [String: RateLimitEntry] = [:]

    /// Invoked whenever a session starts, expires, or is revoked (e.g., to broadcast WebSocket status).
    public var onSessionChanged: (@Sendable (GuestDropPublicStatus) -> Void)?

    public init(
        ttlSeconds: TimeInterval = GuestDropSessionManager.defaultTtlSeconds,
        maxUploadBytes: Int64 = GuestDropSessionManager.defaultMaxUploadBytes,
        maxFailedAttempts: Int = GuestDropSessionManager.defaultMaxFailedAttempts,
        lockoutSeconds: TimeInterval = GuestDropSessionManager.defaultLockoutSeconds,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.ttlSeconds = max(1, ttlSeconds)
        self.maxUploadBytes = max(1024, maxUploadBytes)
        self.maxFailedAttempts = max(1, maxFailedAttempts)
        self.lockoutSeconds = max(1, lockoutSeconds)
        self.nowProvider = nowProvider
    }

    deinit {
        lock.lock()
        cancelExpiryTimerLocked()
        lock.unlock()
    }

    /// Starts a fresh 10-minute Guest Drop session, replacing any previous session immediately.
    @discardableResult
    public func startSession(scheduleWallClockTimer: Bool = true) -> GuestDropHostSession {
        let now = nowProvider()
        let expiresAt = now.addingTimeInterval(ttlSeconds)
        let pin = Self.generateRandomFourDigitPin()
        let token = Self.generateRandomHexToken(byteCount: 32)

        let status: GuestDropPublicStatus
        let callback: (@Sendable (GuestDropPublicStatus) -> Void)?

        lock.lock()
        cancelExpiryTimerLocked()
        rateLimits.removeAll()
        activeState = ActiveState(
            pin: pin,
            token: token,
            startedAt: now,
            expiresAt: expiresAt,
            uploadedCount: 0
        )
        if scheduleWallClockTimer {
            scheduleOneShotExpiryTimerLocked(after: ttlSeconds)
        }
        status = makePublicStatusLocked(now: now)
        callback = onSessionChanged
        lock.unlock()

        callback?(status)
        return GuestDropHostSession(
            pin: pin,
            sessionToken: token,
            startedAt: now,
            expiresAt: expiresAt,
            maxUploadBytes: maxUploadBytes
        )
    }

    /// Immediately revokes any active Guest Drop session, cancels the timer, and invalidates all tokens.
    public func revokeSession() {
        let status: GuestDropPublicStatus
        let callback: (@Sendable (GuestDropPublicStatus) -> Void)?

        lock.lock()
        cancelExpiryTimerLocked()
        activeState = nil
        rateLimits.removeAll()
        status = makePublicStatusLocked(now: nowProvider())
        callback = onSessionChanged
        lock.unlock()

        callback?(status)
    }

    /// Returns whether the one-shot expiry timer is currently armed (always `false` when inactive).
    public var hasActiveExpiryTimer: Bool {
        lock.lock()
        defer { lock.unlock() }
        return expiryTimer != nil
    }

    /// Returns non-sensitive status safe for unauthenticated `GET /api/guest/status`.
    public func publicStatus() -> GuestDropPublicStatus {
        let now = nowProvider()
        var expiredCallback: (@Sendable (GuestDropPublicStatus) -> Void)?
        var snapshot: GuestDropPublicStatus

        lock.lock()
        let didExpire = purgeIfExpiredLocked(now: now)
        snapshot = makePublicStatusLocked(now: now)
        if didExpire {
            expiredCallback = onSessionChanged
        }
        lock.unlock()

        if let expiredCallback {
            expiredCallback(snapshot)
        }
        return snapshot
    }

    /// Returns the host-only session credentials while active (nil when inactive or expired).
    public func currentHostSession() -> GuestDropHostSession? {
        let now = nowProvider()
        lock.lock()
        defer { lock.unlock() }
        _ = purgeIfExpiredLocked(now: now)
        guard let st = activeState else { return nil }
        return GuestDropHostSession(
            pin: st.pin,
            sessionToken: st.token,
            startedAt: st.startedAt,
            expiresAt: st.expiresAt,
            maxUploadBytes: maxUploadBytes
        )
    }

    /// Authenticates a guest client using the 4-digit PIN with constant-time comparison and brute-force throttling.
    public func authenticate(pin candidatePin: String, clientKey: String) -> GuestDropAuthOutcome {
        let now = nowProvider()
        let normalizedKey = clientKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "unknown" : clientKey
        let trimmedPin = candidatePin.trimmingCharacters(in: .whitespacesAndNewlines)

        lock.lock()
        defer { lock.unlock() }

        _ = purgeIfExpiredLocked(now: now)
        guard let state = activeState else {
            return .inactiveOrExpired
        }

        if var rl = rateLimits[normalizedKey], let lockedUntil = rl.lockedUntil {
            if now < lockedUntil {
                let retryAfter = max(1, Int(ceil(lockedUntil.timeIntervalSince(now))))
                return .rateLimited(retryAfterSeconds: retryAfter)
            } else {
                rl.failedCount = 0
                rl.lockedUntil = nil
                rateLimits[normalizedKey] = rl
            }
        }

        if Self.constantTimeEqual(trimmedPin, state.pin) {
            rateLimits.removeValue(forKey: normalizedKey)
            let remaining = max(1, Int(ceil(state.expiresAt.timeIntervalSince(now))))
            let expiresMs = Int64(state.expiresAt.timeIntervalSince1970 * 1000)
            return .authenticated(token: state.token, expiresAtEpochMs: expiresMs, remainingSeconds: remaining)
        }

        var entry = rateLimits[normalizedKey] ?? RateLimitEntry(failedCount: 0, lockedUntil: nil)
        entry.failedCount += 1
        if entry.failedCount >= maxFailedAttempts {
            entry.lockedUntil = now.addingTimeInterval(lockoutSeconds)
            rateLimits[normalizedKey] = entry
            return .rateLimited(retryAfterSeconds: Int(ceil(lockoutSeconds)))
        }
        rateLimits[normalizedKey] = entry
        return .invalidPin(attemptsRemaining: max(0, maxFailedAttempts - entry.failedCount))
    }

    /// Validates a guest bearer token in constant time and enforces strict 600s expiration.
    public func isValidGuestToken(_ candidateToken: String?) -> Bool {
        guard let raw = candidateToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return false
        }
        let now = nowProvider()
        lock.lock()
        defer { lock.unlock() }
        _ = purgeIfExpiredLocked(now: now)
        guard let state = activeState else { return false }
        return Self.constantTimeEqual(raw, state.token)
    }

    public func recordCompletedUpload() {
        lock.lock()
        if var st = activeState {
            st.uploadedCount += 1
            activeState = st
        }
        lock.unlock()
    }

    /// Validates upload byte size and filename confinement inside `rootDirectory` before writing any bytes.
    public func validateGuestUpload(
        requestedFilename: String,
        contentLength: Int64,
        rootDirectory: URL
    ) -> GuestDropUploadValidation {
        if contentLength < 0 {
            return .rejected(statusCode: 400, reason: "Invalid Content-Length")
        }
        if contentLength > maxUploadBytes {
            return .rejected(statusCode: 413, reason: "File exceeds Guest Drop maximum size limit (\(maxUploadBytes) bytes)")
        }
        guard let safeName = Self.sanitizeFilename(requestedFilename) else {
            return .rejected(statusCode: 400, reason: "Unsafe or path-traversal filename rejected")
        }
        guard let targetURL = Self.resolveConfinedFileURL(requestedName: safeName, inside: rootDirectory) else {
            return .rejected(statusCode: 403, reason: "Path escapes Guest Drop sandbox directory")
        }
        return .allowed(targetURL: targetURL, sanitizedFilename: safeName)
    }

    // MARK: - Path-Traversal & Symlink-Escape Confinement Guards

    /// Strictly validates a single-component filename, rejecting traversal (`..`, `/`, `\`, `%2e`, `%2f`, `\0`).
    public static func sanitizeFilename(_ rawName: String) -> String? {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 200 else { return nil }

        let lower = trimmed.lowercased()
        if trimmed == "." || trimmed == ".." || trimmed.hasPrefix(".") {
            return nil
        }
        if trimmed.contains("/") || trimmed.contains("\\") || trimmed.contains("..") || trimmed.contains("\0") {
            return nil
        }
        if lower.contains("%2e") || lower.contains("%2f") || lower.contains("%5c") || lower.contains("%00") {
            return nil
        }
        // Reject ASCII control characters.
        for scalar in trimmed.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return nil
            }
        }
        return trimmed
    }

    /// Resolves a filename or relative path strictly within `rootDirectory`, defeating `../` and symlink escapes.
    public static func resolveConfinedFileURL(requestedName: String, inside rootDirectory: URL) -> URL? {
        guard let safeName = sanitizeFilename(requestedName) else { return nil }
        let canonicalRoot = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = canonicalRoot.appendingPathComponent(safeName, isDirectory: false).standardizedFileURL
        let resolvedCandidate = candidate.resolvingSymlinksInPath()

        let rootPath = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        guard resolvedCandidate.path.hasPrefix(rootPath), resolvedCandidate.path != canonicalRoot.path else {
            return nil
        }
        return resolvedCandidate
    }

    /// Resolves a relative sub-path (for Wireless File Browser `list`/`download`) strictly inside `rootDirectory`.
    public static func resolveConfinedRelativePath(_ rawRelativePath: String, inside rootDirectory: URL) -> URL? {
        let trimmed = rawRelativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonicalRoot = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
        if trimmed.isEmpty || trimmed == "/" || trimmed == "." {
            return canonicalRoot
        }
        let lower = trimmed.lowercased()
        if trimmed.contains("\\") || trimmed.contains("\0") || trimmed.contains("..")
            || lower.contains("%2e") || lower.contains("%5c") || lower.contains("%00") {
            return nil
        }
        let stripped = trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
        let components = stripped.split(separator: "/").map(String.init)
        for comp in components {
            if comp.isEmpty || comp == "." || comp == ".." {
                return nil
            }
        }
        let candidate = components.reduce(canonicalRoot) { acc, comp in
            acc.appendingPathComponent(comp)
        }.standardizedFileURL.resolvingSymlinksInPath()

        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        guard candidate.path == canonicalRoot.path || candidate.path.hasPrefix(rootPrefix) else {
            return nil
        }
        return candidate
    }

    // MARK: - Constant-Time Comparison & Cryptographic Random Generators

    public static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count, !a.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= (a[i] ^ b[i])
        }
        return diff == 0
    }

    public static func generateRandomFourDigitPin() -> String {
        var value: UInt32 = 0
        _ = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &value)
        return String(format: "%04u", value % 10_000)
    }

    public static func generateRandomHexToken(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: max(16, byteCount))
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Private Locked Helpers

    private func purgeIfExpiredLocked(now: Date) -> Bool {
        guard let st = activeState else { return false }
        if now >= st.expiresAt {
            activeState = nil
            rateLimits.removeAll()
            cancelExpiryTimerLocked()
            return true
        }
        return false
    }

    private func makePublicStatusLocked(now: Date) -> GuestDropPublicStatus {
        guard let st = activeState, now < st.expiresAt else {
            return GuestDropPublicStatus(
                active: false,
                remainingSeconds: 0,
                expiresAtEpochMs: nil,
                maxUploadBytes: maxUploadBytes,
                uploadedFileCount: 0
            )
        }
        let rem = max(0, Int(ceil(st.expiresAt.timeIntervalSince(now))))
        return GuestDropPublicStatus(
            active: true,
            remainingSeconds: rem,
            expiresAtEpochMs: Int64(st.expiresAt.timeIntervalSince1970 * 1000),
            maxUploadBytes: maxUploadBytes,
            uploadedFileCount: st.uploadedCount
        )
    }

    private func scheduleOneShotExpiryTimerLocked(after seconds: TimeInterval) {
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + seconds, repeating: .never, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let status: GuestDropPublicStatus
            let callback: (@Sendable (GuestDropPublicStatus) -> Void)?
            self.lock.lock()
            self.activeState = nil
            self.rateLimits.removeAll()
            self.cancelExpiryTimerLocked()
            status = self.makePublicStatusLocked(now: self.nowProvider())
            callback = self.onSessionChanged
            self.lock.unlock()
            callback?(status)
        }
        expiryTimer = timer
        timer.resume()
    }

    private func cancelExpiryTimerLocked() {
        expiryTimer?.setEventHandler {}
        expiryTimer?.cancel()
        expiryTimer = nil
    }
}
