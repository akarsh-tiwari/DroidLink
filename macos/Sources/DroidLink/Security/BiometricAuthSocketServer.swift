// Built with DroidLink by Vaibhav Tripathi.

import Combine
import CryptoKit
import DroidLinkCore
import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(Security)
import Security
#endif

// MARK: - Biometric sudo/SSH Auth Protocol Models (Local auth.sock)

public enum BiometricAuthRequestKind: String, Codable, Equatable, Sendable {
    case sudo = "sudo"
    case ssh = "ssh"

    public var displayTitle: String {
        switch self {
        case .sudo: return "Approve macOS sudo Command"
        case .ssh: return "Approve SSH Key Operation"
        }
    }
}

public struct BiometricAuthSocketRequest: Codable, Equatable, Sendable {
    public let kind: BiometricAuthRequestKind
    public let commandSummary: String
    public let hostName: String?
    public let userName: String?
    public let deviceId: String?
    public let requireProximity: Bool?

    public init(
        kind: BiometricAuthRequestKind,
        commandSummary: String,
        hostName: String? = nil,
        userName: String? = nil,
        deviceId: String? = nil,
        requireProximity: Bool? = nil
    ) {
        self.kind = kind
        self.commandSummary = commandSummary
        self.hostName = hostName
        self.userName = userName
        self.deviceId = deviceId
        self.requireProximity = requireProximity
    }
}

public struct BiometricAuthSocketResponse: Codable, Equatable, Sendable {
    public let approved: Bool
    public let challengeId: String?
    public let biometricMethod: String
    public let reason: String
    public let fallbackToPassword: Bool

    public init(
        approved: Bool,
        challengeId: String? = nil,
        biometricMethod: String = "none",
        reason: String,
        fallbackToPassword: Bool = true
    ) {
        self.approved = approved
        self.challengeId = challengeId
        self.biometricMethod = biometricMethod
        self.reason = reason
        self.fallbackToPassword = fallbackToPassword
    }
}

public enum BiometricAuthVerificationError: Error, Equatable, Sendable {
    case unknownChallenge
    case challengeExpired
    case challengeLifetimeExceeded
    case nonceReplayDetected
    case challengeDenied(String)
    case missingSignature
    case invalidSignatureEncoding
    case missingPeerCertificate
    case fingerprintMismatch
    case invalidSignature
}

// MARK: - Cryptographic Helpers (Base64URL, Canonical Signing & ECDSA P-256 Pin Verification)

public enum BiometricAuthCrypto {
    public static let canonicalPrefix = "droidlink-bio-auth-v3"
    public static let challengeLifetimeMs: Int64 = 30_000
    public static let maxAllowedChallengeLifetimeMs: Int64 = 35_000

    public static func encodeBase64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decodeBase64URL(_ input: String) -> Data? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var base64 = trimmed
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }

    public static func generateNonceBase64URL(byteCount: Int = 32) -> String {
        let count = max(16, min(64, byteCount))
        var bytes = [UInt8](repeating: 0, count: count)
        #if canImport(Security)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status != errSecSuccess {
            for idx in bytes.indices {
                bytes[idx] = UInt8.random(in: 0...255)
            }
        }
        #else
        for idx in bytes.indices {
            bytes[idx] = UInt8.random(in: 0...255)
        }
        #endif
        return encodeBase64URL(Data(bytes))
    }

    public static func sanitizeField(_ value: String, maxLength: Int = 256) -> String {
        let filtered = value.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && scalar != "|"
        }
        let cleaned = String(String.UnicodeScalarView(filtered))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(maxLength))
    }

    /// Canonical UTF-8 payload signed by Android's hardware-backed ECDSA P-256 identity key.
    /// Matches Android `RemoteAuthCanonicalSigner.canonicalPayload` byte-for-byte.
    public static func canonicalPayload(for challenge: BioAuthChallengePayload) -> Data {
        let canonical = [
            canonicalPrefix,
            challenge.challengeId,
            challenge.kind,
            challenge.hostName,
            challenge.userName,
            challenge.commandSummary,
            challenge.nonceBase64URL,
            String(challenge.expiresAtMs)
        ].joined(separator: "|")
        return Data(canonical.utf8)
    }

    public static func parseCertificateDER(fromPEM pem: String) -> Data? {
        let body = pem
            .replacingOccurrences(of: "-----BEGIN CERTIFICATE-----", with: "")
            .replacingOccurrences(of: "-----END CERTIFICATE-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard !body.isEmpty else { return nil }
        return Data(base64Encoded: body)
    }

    public static func extractP256PublicKey(fromCertificateDER certDER: Data) -> P256.Signing.PublicKey? {
        #if canImport(Security)
        guard let cert = SecCertificateCreateWithData(nil, certDER as CFData),
              let secKey = SecCertificateCopyKey(cert),
              let raw = SecKeyCopyExternalRepresentation(secKey, nil) as Data? else {
            return nil
        }
        return try? P256.Signing.PublicKey(x963Representation: raw)
        #else
        return nil
        #endif
    }

    public static func signChallengeForTesting(
        _ challenge: BioAuthChallengePayload,
        privateKey: P256.Signing.PrivateKey
    ) throws -> String {
        let payload = canonicalPayload(for: challenge)
        let signature = try privateKey.signature(for: payload)
        return encodeBase64URL(signature.derRepresentation)
    }

    /// Verifies an ECDSA P-256 DER signature against a pinned peer X.509 DER certificate and SHA-256 fingerprint.
    public static func verifySignature(
        challenge: BioAuthChallengePayload,
        response: BioAuthResponsePayload,
        pinnedCertificateDER: Data,
        expectedFingerprintHex: String
    ) -> Result<Void, BiometricAuthVerificationError> {
        guard response.approved else {
            return .failure(.challengeDenied(response.reason ?? "Denied on paired Android device"))
        }
        guard let sigB64 = response.signatureBase64URL, !sigB64.isEmpty else {
            return .failure(.missingSignature)
        }
        guard let sigDER = decodeBase64URL(sigB64) else {
            return .failure(.invalidSignatureEncoding)
        }

        let normalizedExpected = DroidLinkCrypto.normalizeFingerprint(expectedFingerprintHex)
        let actualCertFp = DroidLinkCrypto.sha256Hex(pinnedCertificateDER, uppercase: false)
        guard DroidLinkCrypto.constantTimeEqual(Data(actualCertFp.utf8), Data(normalizedExpected.utf8)) else {
            return .failure(.fingerprintMismatch)
        }
        if let reportedFp = response.publicKeyFingerprint, !reportedFp.isEmpty {
            let normalizedReported = DroidLinkCrypto.normalizeFingerprint(reportedFp)
            guard DroidLinkCrypto.constantTimeEqual(Data(normalizedReported.utf8), Data(normalizedExpected.utf8)) else {
                return .failure(.fingerprintMismatch)
            }
        }

        guard let publicKey = extractP256PublicKey(fromCertificateDER: pinnedCertificateDER) else {
            return .failure(.missingPeerCertificate)
        }
        guard let ecdsaSig = try? P256.Signing.ECDSASignature(derRepresentation: sigDER) else {
            return .failure(.invalidSignature)
        }
        let message = canonicalPayload(for: challenge)
        guard publicKey.isValidSignature(ecdsaSig, for: message) else {
            return .failure(.invalidSignature)
        }
        return .success(())
    }
}

// MARK: - Single-Use 30s Nonce & Replay Cache Engine (Thread-Safe, Deterministic Clock)

public final class BiometricAuthChallengeTracker: @unchecked Sendable {
    private struct PendingRecord {
        let challenge: BioAuthChallengePayload
        let targetDeviceId: String
        let issuedAtMs: Int64
    }

    private let lock = NSLock()
    private let nowMsProvider: @Sendable () -> Int64
    private let challengeLifetimeMs: Int64
    private let maxReplayEntries: Int
    private var pendingById: [String: PendingRecord] = [:]
    private var consumedChallengeIds: Set<String> = []
    private var consumedNonces: Set<String> = []
    private var consumedOrder: [(challengeId: String, nonce: String)] = []

    public init(
        challengeLifetimeMs: Int64 = BiometricAuthCrypto.challengeLifetimeMs,
        maxReplayEntries: Int = 512,
        nowMsProvider: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.challengeLifetimeMs = max(5_000, min(BiometricAuthCrypto.maxAllowedChallengeLifetimeMs, challengeLifetimeMs))
        self.maxReplayEntries = max(32, maxReplayEntries)
        self.nowMsProvider = nowMsProvider
    }

    public func issueChallenge(
        kind: BiometricAuthRequestKind,
        commandSummary: String,
        hostName: String,
        userName: String,
        targetDeviceId: String,
        challengeId: String = UUID().uuidString.lowercased(),
        nonceBase64URL: String? = nil
    ) -> BioAuthChallengePayload {
        lock.lock()
        defer { lock.unlock() }

        let now = nowMsProvider()
        pruneExpiredPendingLocked(nowMs: now)

        let nonce = nonceBase64URL ?? BiometricAuthCrypto.generateNonceBase64URL()
        let safeCommand = BiometricAuthCrypto.sanitizeField(commandSummary, maxLength: 240)
        let safeHost = BiometricAuthCrypto.sanitizeField(hostName, maxLength: 96)
        let safeUser = BiometricAuthCrypto.sanitizeField(userName, maxLength: 64)

        let challenge = BioAuthChallengePayload(
            challengeId: challengeId,
            kind: kind.rawValue,
            promptTitle: kind.displayTitle,
            commandSummary: safeCommand.isEmpty ? "(unspecified command)" : safeCommand,
            hostName: safeHost.isEmpty ? "Mac" : safeHost,
            userName: safeUser.isEmpty ? NSUserName() : safeUser,
            nonceBase64URL: nonce,
            expiresAtMs: now + challengeLifetimeMs
        )
        pendingById[challenge.challengeId] = PendingRecord(
            challenge: challenge,
            targetDeviceId: targetDeviceId,
            issuedAtMs: now
        )
        return challenge
    }

    /// Consumes a pending challenge and verifies timing, single-use replay protection, and ECDSA P-256 signature.
    public func verifyAndConsume(
        response: BioAuthResponsePayload,
        pinnedCertificateDER: Data,
        expectedFingerprintHex: String
    ) -> Result<BioAuthChallengePayload, BiometricAuthVerificationError> {
        lock.lock()
        defer { lock.unlock() }

        let now = nowMsProvider()
        if consumedChallengeIds.contains(response.challengeId) {
            return .failure(.nonceReplayDetected)
        }
        guard let record = pendingById.removeValue(forKey: response.challengeId) else {
            return .failure(.unknownChallenge)
        }
        let challenge = record.challenge
        if consumedNonces.contains(challenge.nonceBase64URL) {
            return .failure(.nonceReplayDetected)
        }

        // Record single-use consumption immediately regardless of approval outcome so a challenge can never be retried.
        recordConsumedLocked(challengeId: challenge.challengeId, nonce: challenge.nonceBase64URL)

        let lifetime = challenge.expiresAtMs - record.issuedAtMs
        if lifetime <= 0 || lifetime > BiometricAuthCrypto.maxAllowedChallengeLifetimeMs {
            return .failure(.challengeLifetimeExceeded)
        }
        if now > challenge.expiresAtMs {
            return .failure(.challengeExpired)
        }

        switch BiometricAuthCrypto.verifySignature(
            challenge: challenge,
            response: response,
            pinnedCertificateDER: pinnedCertificateDER,
            expectedFingerprintHex: expectedFingerprintHex
        ) {
        case .success:
            return .success(challenge)
        case .failure(let err):
            return .failure(err)
        }
    }

    public func cancelChallenge(challengeId: String) {
        lock.lock()
        if let record = pendingById.removeValue(forKey: challengeId) {
            recordConsumedLocked(challengeId: record.challenge.challengeId, nonce: record.challenge.nonceBase64URL)
        }
        lock.unlock()
    }

    public func pendingCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredPendingLocked(nowMs: nowMsProvider())
        return pendingById.count
    }

    private func pruneExpiredPendingLocked(nowMs: Int64) {
        let expiredIds = pendingById.compactMap { id, rec in
            nowMs > rec.challenge.expiresAtMs ? id : nil
        }
        for id in expiredIds {
            if let rec = pendingById.removeValue(forKey: id) {
                recordConsumedLocked(challengeId: rec.challenge.challengeId, nonce: rec.challenge.nonceBase64URL)
            }
        }
    }

    private func recordConsumedLocked(challengeId: String, nonce: String) {
        consumedChallengeIds.insert(challengeId)
        consumedNonces.insert(nonce)
        consumedOrder.append((challengeId, nonce))
        while consumedOrder.count > maxReplayEntries {
            let oldest = consumedOrder.removeFirst()
            consumedChallengeIds.remove(oldest.challengeId)
            consumedNonces.remove(oldest.nonce)
        }
    }
}

// MARK: - Same-UID Unix Domain Socket Peer Credentials Helper

public enum UnixSocketPeerAuthenticator {
    /// Verifies that a connected local AF_UNIX socket peer belongs strictly to the current effective user ID.
    public static func verifySameUser(fileDescriptor: Int32) -> (allowed: Bool, peerUid: uid_t, peerPid: pid_t?) {
        #if canImport(Darwin)
        var euid: uid_t = 0
        var egid: gid_t = 0
        let credStatus = getpeereid(fileDescriptor, &euid, &egid)
        guard credStatus == 0 else {
            return (false, uid_t.max, nil)
        }
        var pid: pid_t = 0
        var pidLen = socklen_t(MemoryLayout<pid_t>.size)
        let pidStatus = getsockopt(fileDescriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidLen)
        let resolvedPid: pid_t? = (pidStatus == 0 && pid > 0) ? pid : nil
        return (euid == geteuid(), euid, resolvedPid)
        #else
        return (false, 0, nil)
        #endif
    }
}

// MARK: - macOS Biometric sudo/SSH Unix Socket Server (`[FEAT-8]`)

@MainActor
public final class BiometricAuthSocketServer: ObservableObject, DroidLinkFeatureModule {
    public struct PeerCertificateMaterial: Sendable {
        public let deviceId: String
        public let certificateDER: Data
        public let sha256Fingerprint: String

        public init(deviceId: String, certificateDER: Data, sha256Fingerprint: String) {
            self.deviceId = deviceId
            self.certificateDER = certificateDER
            self.sha256Fingerprint = sha256Fingerprint
        }
    }

    @Published public private(set) var isListening: Bool = false
    @Published public private(set) var lastStatusMessage: String = "Biometric sudo/SSH bridge idle"
    @Published public var requireProximityRssi: Bool = false
    @Published public var minimumProximityRssiDbm: Double = -68.0
    @Published public var maxProximityAgeMs: Int64 = 15_000

    public let handledTypes: Set<MessageType> = [.bioAuthResponse]
    public let socketURL: URL

    public var targetDeviceIdProvider: (@MainActor () -> String?)?
    public var peerCertificateProvider: (@MainActor (_ deviceId: String) -> PeerCertificateMaterial?)?
    public var proximitySnapshotProvider: (@MainActor (_ maxAgeMs: Int64) -> ProximityRssiSnapshot?)?
    public var onAuditEvent: (@MainActor (_ category: String, _ summary: String, _ peerDeviceId: String?) -> Void)?

    private weak var router: DroidLinkTransportRouter?
    private let tracker: BiometricAuthChallengeTracker
    private var waiters: [String: CheckedContinuation<BioAuthResponsePayload?, Never>] = [:]
    private var earlyResponses: [String: BioAuthResponsePayload] = [:]
    private let acceptQueue = DispatchQueue(label: "com.droidlink.biometric.auth.sock", qos: .userInitiated)
    private nonisolated(unsafe) var serverFd: Int32 = -1
    private nonisolated(unsafe) var acceptSource: DispatchSourceRead?

    public init(
        router: DroidLinkTransportRouter? = nil,
        socketURL: URL? = nil,
        tracker: BiometricAuthChallengeTracker = BiometricAuthChallengeTracker()
    ) {
        self.router = router
        self.tracker = tracker
        self.socketURL = socketURL ?? Self.defaultSocketURL()
    }

    public static func defaultSocketURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("DroidLink", isDirectory: true)
            .appendingPathComponent("auth.sock")
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func start() {
        #if canImport(Darwin)
        guard !isListening else { return }
        let parent = socketURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: parent,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)

        let path = socketURL.path
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            lastStatusMessage = "Failed to open auth.sock"
            return
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < maxPathLen else {
            close(fd)
            lastStatusMessage = "Socket path exceeds Unix domain limit"
            return
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { cPtr in
                for idx in 0..<pathBytes.count {
                    cPtr[idx] = CChar(bitPattern: pathBytes[idx])
                }
                cPtr[pathBytes.count] = 0
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            close(fd)
            lastStatusMessage = "Failed to bind auth.sock (errno=\(errno))"
            return
        }

        // Enforce strict 0600 permissions before accepting connections.
        chmod(path, 0o600)
        guard Darwin.listen(fd, 8) == 0 else {
            close(fd)
            unlink(path)
            lastStatusMessage = "Failed to listen on auth.sock (errno=\(errno))"
            return
        }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        serverFd = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections(listeningFd: fd)
        }
        source.setCancelHandler {
            close(fd)
        }
        acceptSource = source
        source.resume()

        isListening = true
        lastStatusMessage = "Listening on auth.sock (0600, UID-verified)"
        onAuditEvent?("bio_auth_bridge", "Started biometric sudo/SSH socket bridge at \(path)", nil)
        #endif
    }

    public func stop() {
        #if canImport(Darwin)
        guard isListening || serverFd >= 0 else { return }
        acceptSource?.cancel()
        acceptSource = nil
        serverFd = -1
        unlink(socketURL.path)
        isListening = false
        lastStatusMessage = "Biometric sudo/SSH bridge stopped"
        for (challengeId, cont) in waiters {
            tracker.cancelChallenge(challengeId: challengeId)
            cont.resume(returning: nil)
        }
        waiters.removeAll()
        earlyResponses.removeAll()
        #endif
    }

    public func handle(envelope: RawWireEnvelope) async {
        guard envelope.type == .bioAuthResponse,
              let response = try? envelope.decodePayload(BioAuthResponsePayload.self) else {
            return
        }
        if let cont = waiters.removeValue(forKey: response.challengeId) {
            cont.resume(returning: response)
        } else {
            earlyResponses[response.challengeId] = response
        }
    }

    /// Processes a validated auth request end-to-end (proximity check -> 30s challenge -> mTLS -> ECDSA P-256 verification).
    public func evaluateRequest(
        _ request: BiometricAuthSocketRequest,
        timeoutSeconds: TimeInterval = 30.0
    ) async -> BiometricAuthSocketResponse {
        let targetDeviceId = request.deviceId?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? targetDeviceIdProvider?()
        guard let deviceId = targetDeviceId, !deviceId.isEmpty else {
            onAuditEvent?("bio_auth_denied", "No paired Android device connected for \(request.kind.rawValue)", nil)
            return BiometricAuthSocketResponse(
                approved: false,
                reason: "No paired Android device connected",
                fallbackToPassword: true
            )
        }

        let enforceProximity = request.requireProximity ?? requireProximityRssi
        if enforceProximity {
            guard let snap = proximitySnapshotProvider?(maxProximityAgeMs),
                  snap.filteredRssiDbm >= minimumProximityRssiDbm else {
                onAuditEvent?(
                    "bio_auth_proximity_blocked",
                    "Blocked \(request.kind.rawValue) approval: phone not within BLE proximity threshold (\(Int(minimumProximityRssiDbm)) dBm)",
                    deviceId
                )
                return BiometricAuthSocketResponse(
                    approved: false,
                    reason: "Paired Android phone is not within required BLE proximity range",
                    fallbackToPassword: true
                )
            }
        }

        guard let peerCert = peerCertificateProvider?(deviceId),
              !peerCert.certificateDER.isEmpty else {
            onAuditEvent?("bio_auth_denied", "Missing pinned X.509 certificate for peer \(deviceId)", deviceId)
            return BiometricAuthSocketResponse(
                approved: false,
                reason: "Pinned Android X.509 certificate unavailable — re-pair device",
                fallbackToPassword: true
            )
        }

        guard let router else {
            return BiometricAuthSocketResponse(
                approved: false,
                reason: "DroidLink mTLS transport router not attached",
                fallbackToPassword: true
            )
        }

        let hostName = request.hostName?.nilIfEmpty ?? Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let userName = request.userName?.nilIfEmpty ?? NSUserName()
        let challenge = tracker.issueChallenge(
            kind: request.kind,
            commandSummary: request.commandSummary,
            hostName: hostName,
            userName: userName,
            targetDeviceId: deviceId
        )

        lastStatusMessage = "Awaiting Android fingerprint for \(request.kind.rawValue)…"
        onAuditEvent?(
            "bio_auth_challenge_sent",
            "Sent \(request.kind.rawValue) challenge \(challenge.challengeId) for '\(challenge.commandSummary)'",
            deviceId
        )

        do {
            try await router.send(type: .bioAuthChallenge, payload: challenge, toDeviceId: deviceId)
        } catch {
            tracker.cancelChallenge(challengeId: challenge.challengeId)
            earlyResponses.removeValue(forKey: challenge.challengeId)
            lastStatusMessage = "Failed to reach paired Android device"
            onAuditEvent?("bio_auth_error", "mTLS send failed for \(challenge.challengeId): \(error.localizedDescription)", deviceId)
            return BiometricAuthSocketResponse(
                approved: false,
                challengeId: challenge.challengeId,
                reason: "Unable to send challenge to Android over mTLS",
                fallbackToPassword: true
            )
        }

        let clampedTimeout = max(1.0, min(30.0, timeoutSeconds))
        let response = await awaitResponse(challengeId: challenge.challengeId, timeoutSeconds: clampedTimeout)

        guard let response else {
            tracker.cancelChallenge(challengeId: challenge.challengeId)
            lastStatusMessage = "Biometric approval timed out (30s)"
            onAuditEvent?("bio_auth_timeout", "Challenge \(challenge.challengeId) timed out after \(Int(clampedTimeout))s", deviceId)
            return BiometricAuthSocketResponse(
                approved: false,
                challengeId: challenge.challengeId,
                reason: "Approval request timed out after \(Int(clampedTimeout)) seconds",
                fallbackToPassword: true
            )
        }

        let verification = tracker.verifyAndConsume(
            response: response,
            pinnedCertificateDER: peerCert.certificateDER,
            expectedFingerprintHex: peerCert.sha256Fingerprint
        )

        switch verification {
        case .success:
            lastStatusMessage = "Approved \(request.kind.rawValue) via Android \(response.biometricMethod)"
            onAuditEvent?(
                "bio_auth_approved",
                "Verified ECDSA P-256 signature for \(request.kind.rawValue) '\(challenge.commandSummary)' (\(response.biometricMethod))",
                deviceId
            )
            return BiometricAuthSocketResponse(
                approved: true,
                challengeId: challenge.challengeId,
                biometricMethod: response.biometricMethod,
                reason: "Approved via Android biometric verification",
                fallbackToPassword: false
            )

        case .failure(let err):
            let reason = describeVerificationError(err)
            lastStatusMessage = "Rejected \(request.kind.rawValue): \(reason)"
            onAuditEvent?(
                "bio_auth_rejected",
                "Rejected \(request.kind.rawValue) challenge \(challenge.challengeId): \(reason)",
                deviceId
            )
            return BiometricAuthSocketResponse(
                approved: false,
                challengeId: challenge.challengeId,
                biometricMethod: response.biometricMethod,
                reason: reason,
                fallbackToPassword: true
            )
        }
    }

    private func awaitResponse(challengeId: String, timeoutSeconds: TimeInterval) async -> BioAuthResponsePayload? {
        if let early = earlyResponses.removeValue(forKey: challengeId) {
            return early
        }
        return await withCheckedContinuation { continuation in
            waiters[challengeId] = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                self?.earlyResponses.removeValue(forKey: challengeId)
                if let pending = self?.waiters.removeValue(forKey: challengeId) {
                    pending.resume(returning: nil)
                }
            }
        }
    }

    private func describeVerificationError(_ error: BiometricAuthVerificationError) -> String {
        switch error {
        case .unknownChallenge: return "Unknown or expired challenge ID"
        case .challengeExpired: return "Challenge expired (exceeded 30s window)"
        case .challengeLifetimeExceeded: return "Invalid challenge expiry window"
        case .nonceReplayDetected: return "Replay attempt blocked"
        case .challengeDenied(let msg): return msg
        case .missingSignature: return "Missing ECDSA signature"
        case .invalidSignatureEncoding: return "Malformed Base64URL signature"
        case .missingPeerCertificate: return "Peer certificate public key unavailable"
        case .fingerprintMismatch: return "Peer certificate fingerprint mismatch"
        case .invalidSignature: return "Invalid ECDSA P-256 signature"
        }
    }

    #if canImport(Darwin)
    private nonisolated func acceptPendingConnections(listeningFd: Int32) {
        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listeningFd, sockPtr, &clientLen)
                }
            }
            if clientFd < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK { break }
                break
            }

            let peerAuth = UnixSocketPeerAuthenticator.verifySameUser(fileDescriptor: clientFd)
            guard peerAuth.allowed else {
                let denied = BiometricAuthSocketResponse(
                    approved: false,
                    reason: "Unauthorized local socket caller UID",
                    fallbackToPassword: true
                )
                Self.writeJSONLine(denied, to: clientFd)
                close(clientFd)
                continue
            }

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClientConnection(clientFd: clientFd)
            }
        }
    }

    private nonisolated func handleClientConnection(clientFd: Int32) {
        defer { close(clientFd) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var writeTimeout = timeval(tv_sec: 35, tv_usec: 0)
        setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &writeTimeout, socklen_t(MemoryLayout<timeval>.size))

        guard let lineData = Self.readLine(from: clientFd, maxBytes: 16_384),
              let request = try? JSONDecoder().decode(BiometricAuthSocketRequest.self, from: lineData) else {
            Self.writeJSONLine(
                BiometricAuthSocketResponse(approved: false, reason: "Invalid auth.sock JSON request", fallbackToPassword: true),
                to: clientFd
            )
            return
        }

        let semaphore = DispatchSemaphore(value: 0)
        let responseBox = LockedBox<BiometricAuthSocketResponse>(
            BiometricAuthSocketResponse(approved: false, reason: "Bridge unavailable", fallbackToPassword: true)
        )
        Task { @MainActor [weak self] in
            if let self {
                let res = await self.evaluateRequest(request)
                responseBox.set(res)
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 33.0)
        Self.writeJSONLine(responseBox.get(), to: clientFd)
    }

    private nonisolated static func readLine(from fd: Int32, maxBytes: Int) -> Data? {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 1024)
        while data.count < maxBytes {
            let n = Darwin.read(fd, &buf, min(buf.count, maxBytes - data.count))
            if n <= 0 { break }
            data.append(contentsOf: buf[0..<n])
            if let nl = data.firstIndex(of: 0x0A) {
                return data.subdata(in: 0..<nl)
            }
        }
        return data.isEmpty ? nil : data
    }

    private nonisolated static func writeJSONLine<T: Encodable>(_ value: T, to fd: Int32) {
        guard var data = try? JSONEncoder().encode(value) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var remaining = raw.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                if written <= 0 { break }
                remaining -= written
                offset += written
            }
        }
    }
    #endif
}

private final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func set(_ next: Value) { lock.lock(); value = next; lock.unlock() }
    func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
}

private extension String {
    var nilIfEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
