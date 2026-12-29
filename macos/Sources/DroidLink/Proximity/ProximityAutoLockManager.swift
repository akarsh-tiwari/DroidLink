import AppKit
import ApplicationServices
import CryptoKit
import Darwin
import Foundation
import Security
import SwiftUI

/// 1D Scalar Kalman Filter + Sliding Moving-Average Smoother for background BLE RSSI tracking.
/// Exact mathematical mirror of Android `RssiKalmanFilter`.
public final class RssiKalmanFilter: @unchecked Sendable {
    private let processNoiseQ: Double
    private let measurementNoiseR: Double
    private let windowSize: Int
    private let lock = NSLock()

    private var history: [Double] = []
    private var initialized: Bool = false
    private var estimateX: Double = -65.0
    private var errorCovarianceP: Double = 1.0

    public init(
        processNoiseQ: Double = 0.08,
        measurementNoiseR: Double = 4.0,
        movingAverageWindow: Int = 5
    ) {
        self.processNoiseQ = processNoiseQ
        self.measurementNoiseR = measurementNoiseR
        self.windowSize = max(1, min(20, movingAverageWindow))
    }

    @discardableResult
    public func update(rawRssiDbm: Int) -> Double {
        lock.lock()
        defer { lock.unlock() }

        let z = Double(max(-110, min(0, rawRssiDbm)))
        if !initialized {
            estimateX = z
            errorCovarianceP = 1.0
            initialized = true
        } else {
            let predictedP = errorCovarianceP + processNoiseQ
            let kalmanGain = predictedP / (predictedP + measurementNoiseR)
            estimateX += kalmanGain * (z - estimateX)
            errorCovarianceP = (1.0 - kalmanGain) * predictedP
        }

        if history.count >= windowSize {
            history.removeFirst()
        }
        history.append(estimateX)
        return history.reduce(0, +) / Double(history.count)
    }

    public func currentEstimate() -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard initialized, !history.isEmpty else { return nil }
        return history.reduce(0, +) / Double(history.count)
    }

    public func reset() {
        lock.lock()
        initialized = false
        estimateX = -65.0
        errorCovarianceP = 1.0
        history.removeAll(keepingCapacity: true)
        lock.unlock()
    }
}

public struct ProximityLockPolicy: Equatable, Codable, Sendable {
    public var autoLockEnabled: Bool
    public var autoUnlockEnabled: Bool
    public var nearThresholdDbm: Double
    public var farThresholdDbm: Double
    public var awayGraceSeconds: Int
    public var nearConfirmSeconds: Int
    public var requireBiometricForUnlock: Bool
    public var signalLossTimeoutSeconds: Int
    public var unlockCooldownSeconds: Int

    public init(
        autoLockEnabled: Bool = false,
        autoUnlockEnabled: Bool = false,
        nearThresholdDbm: Double = -58.0,
        farThresholdDbm: Double = -76.0,
        awayGraceSeconds: Int = 10,
        nearConfirmSeconds: Int = 2,
        requireBiometricForUnlock: Bool = true,
        signalLossTimeoutSeconds: Int = 10,
        unlockCooldownSeconds: Int = 15
    ) {
        self.autoLockEnabled = autoLockEnabled
        self.autoUnlockEnabled = autoUnlockEnabled
        self.nearThresholdDbm = nearThresholdDbm
        self.farThresholdDbm = farThresholdDbm
        self.awayGraceSeconds = awayGraceSeconds
        self.nearConfirmSeconds = nearConfirmSeconds
        self.requireBiometricForUnlock = requireBiometricForUnlock
        self.signalLossTimeoutSeconds = signalLossTimeoutSeconds
        self.unlockCooldownSeconds = unlockCooldownSeconds
    }

    public func validated() -> ProximityLockPolicy {
        let near = max(-80.0, min(-35.0, nearThresholdDbm))
        let far = max(-100.0, min(near - 6.0, farThresholdDbm))
        return ProximityLockPolicy(
            autoLockEnabled: autoLockEnabled,
            autoUnlockEnabled: autoUnlockEnabled,
            nearThresholdDbm: near,
            farThresholdDbm: far,
            awayGraceSeconds: max(3, min(120, awayGraceSeconds)),
            nearConfirmSeconds: max(1, min(15, nearConfirmSeconds)),
            requireBiometricForUnlock: requireBiometricForUnlock,
            signalLossTimeoutSeconds: max(3, min(60, signalLossTimeoutSeconds)),
            unlockCooldownSeconds: max(5, min(120, unlockCooldownSeconds))
        )
    }

    public func toPayload() -> ProximityLockConfigPayload {
        ProximityLockConfigPayload(
            autoLockEnabled: autoLockEnabled,
            autoUnlockEnabled: autoUnlockEnabled,
            nearThresholdDbm: nearThresholdDbm,
            farThresholdDbm: farThresholdDbm,
            awayGraceSeconds: awayGraceSeconds,
            requireBiometricForUnlock: requireBiometricForUnlock
        )
    }
}

public enum ProximityLockState: String, Equatable, Sendable {
    case unknown = "unknown"
    case present = "present"
    case awayGrace = "away_grace"
    case lockedAway = "locked_away"
    case unlockPending = "unlock_pending"
}

public enum ProximityLockAction: Equatable, Sendable {
    case none
    case lockMac
    case issueUnlockChallenge
}

public struct ProximityLockTransition: Equatable, Sendable {
    public let state: ProximityLockState
    public let action: ProximityLockAction
    public let awayCountdownSeconds: Int
}

public struct ProximityRssiSnapshot: Equatable, Sendable {
    public let peerDeviceId: String?
    public let filteredRssiDbm: Double
    public let updatedAtMs: Int64

    public init(peerDeviceId: String?, filteredRssiDbm: Double, updatedAtMs: Int64) {
        self.peerDeviceId = peerDeviceId
        self.filteredRssiDbm = filteredRssiDbm
        self.updatedAtMs = updatedAtMs
    }
}

/// Deterministic BLE Proximity Auto-Lock & Auto-Unlock state machine matching Android byte-for-byte.
public final class ProximityLockStateMachine: @unchecked Sendable {
    private let lock = NSLock()
    private var policy: ProximityLockPolicy
    private var state: ProximityLockState = .unknown
    private var awaySinceMs: Int64?
    private var nearSinceMs: Int64?
    private var lastSampleMs: Int64?
    private var lastUnlockChallengeMs: Int64 = 0

    public init(initialPolicy: ProximityLockPolicy = ProximityLockPolicy()) {
        self.policy = initialPolicy.validated()
    }

    public func updatePolicy(_ newPolicy: ProximityLockPolicy) {
        lock.lock()
        policy = newPolicy.validated()
        if !policy.autoLockEnabled && state == .awayGrace {
            state = .present
            awaySinceMs = nil
        }
        lock.unlock()
    }

    public func currentState() -> ProximityLockState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    public func reset() {
        lock.lock()
        state = .unknown
        awaySinceMs = nil
        nearSinceMs = nil
        lastSampleMs = nil
        lastUnlockChallengeMs = 0
        lock.unlock()
    }

    public func evaluate(
        filteredRssiDbm: Double?,
        macScreenLocked: Bool,
        nowMs: Int64
    ) -> ProximityLockTransition {
        lock.lock()
        defer { lock.unlock() }

        if filteredRssiDbm != nil {
            lastSampleMs = nowMs
        }

        let signalLost: Bool
        if filteredRssiDbm == nil {
            signalLost = true
        } else if let last = lastSampleMs {
            signalLost = (nowMs - last) >= Int64(policy.signalLossTimeoutSeconds) * 1000
        } else {
            signalLost = false
        }

        // Case 1: Mac screen is locked -> evaluate Auto-Unlock when user returns near
        if macScreenLocked {
            awaySinceMs = nil
            if state != .unlockPending {
                state = .lockedAway
            }
            if policy.autoUnlockEnabled, !signalLost, let rssi = filteredRssiDbm, rssi >= policy.nearThresholdDbm {
                let start = nearSinceMs ?? nowMs
                nearSinceMs = start
                let sustainedMs = max(0, nowMs - start)
                let cooldownElapsed = (nowMs - lastUnlockChallengeMs) >= Int64(policy.unlockCooldownSeconds) * 1000
                if sustainedMs >= Int64(policy.nearConfirmSeconds) * 1000 && cooldownElapsed {
                    state = .unlockPending
                    lastUnlockChallengeMs = nowMs
                    return ProximityLockTransition(state: state, action: .issueUnlockChallenge, awayCountdownSeconds: 0)
                }
            } else {
                nearSinceMs = nil
            }
            return ProximityLockTransition(state: state, action: .none, awayCountdownSeconds: 0)
        }

        // Case 2: Mac screen is unlocked -> evaluate Auto-Lock when user moves out of range
        nearSinceMs = nil
        if state == .lockedAway || state == .unlockPending {
            state = .present
            awaySinceMs = nil
        }

        let isFar = signalLost || (filteredRssiDbm ?? -110.0) <= policy.farThresholdDbm
        let isBackInRange = !signalLost && (filteredRssiDbm ?? -110.0) > (policy.farThresholdDbm + 3.0)

        if !policy.autoLockEnabled {
            state = isFar ? .unknown : .present
            awaySinceMs = nil
            return ProximityLockTransition(state: state, action: .none, awayCountdownSeconds: 0)
        }

        if isFar {
            if state == .unknown && lastSampleMs == nil {
                return ProximityLockTransition(state: state, action: .none, awayCountdownSeconds: 0)
            }
            let start = awaySinceMs ?? nowMs
            awaySinceMs = start
            let elapsedMs = max(0, nowMs - start)
            let graceMs = Int64(policy.awayGraceSeconds) * 1000
            if elapsedMs >= graceMs {
                state = .lockedAway
                awaySinceMs = nil
                return ProximityLockTransition(state: state, action: .lockMac, awayCountdownSeconds: 0)
            } else {
                state = .awayGrace
                let remaining = max(1, Int(ceil(Double(graceMs - elapsedMs) / 1000.0)))
                return ProximityLockTransition(state: state, action: .none, awayCountdownSeconds: remaining)
            }
        } else if isBackInRange || state == .unknown {
            state = .present
            awaySinceMs = nil
            return ProximityLockTransition(state: state, action: .none, awayCountdownSeconds: 0)
        }

        if state == .awayGrace, let start = awaySinceMs {
            let elapsedMs = max(0, nowMs - start)
            let graceMs = Int64(policy.awayGraceSeconds) * 1000
            if elapsedMs >= graceMs {
                state = .lockedAway
                awaySinceMs = nil
                return ProximityLockTransition(state: state, action: .lockMac, awayCountdownSeconds: 0)
            }
            let remaining = max(1, Int(ceil(Double(graceMs - elapsedMs) / 1000.0)))
            return ProximityLockTransition(state: state, action: .none, awayCountdownSeconds: remaining)
        }

        return ProximityLockTransition(state: state, action: .none, awayCountdownSeconds: 0)
    }
}

/// Cryptographic HMAC-SHA256 challenge-response verifier for Biometric-Gated Auto-Unlock.
/// Matches Android `ProximityUnlockCrypto` byte-for-byte.
public enum ProximityUnlockCrypto {
    private static let unlockKdfDomain = Data("droidlink-proximity-unlock-v2".utf8)
    private static let maxChallengeLifetimeMs: Int64 = 60_000

    public static func deriveUnlockKey(fingerprintA: String, fingerprintB: String) -> SymmetricKey {
        let baseKey = DroidLinkBleSpec.deriveSharedProximityKey(fingerprintA: fingerprintA, fingerprintB: fingerprintB)
        let derived = HMAC<SHA256>.authenticationCode(for: unlockKdfDomain, using: baseKey)
        return SymmetricKey(data: Data(derived))
    }

    public static func signChallenge(
        _ challenge: ProximityUnlockChallengePayload,
        biometricVerified: Bool,
        localFingerprint: String,
        peerFingerprint: String
    ) -> String {
        let key = deriveUnlockKey(fingerprintA: localFingerprint, fingerprintB: peerFingerprint)
        let canonical = canonicalString(challenge, biometricVerified: biometricVerified)
        let mac = HMAC<SHA256>.authenticationCode(for: Data(canonical.utf8), using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    public static func verifyResponse(
        challenge: ProximityUnlockChallengePayload,
        response: ProximityUnlockResponsePayload,
        localFingerprint: String,
        peerFingerprint: String,
        consumedChallengeIds: inout Set<String>,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> Bool {
        guard response.approved,
              response.challengeId == challenge.challengeId else { return false }
        if challenge.requireBiometric && !response.biometricVerified { return false }
        guard challenge.expiresAtMs > challenge.issuedAtMs,
              challenge.expiresAtMs - challenge.issuedAtMs <= maxChallengeLifetimeMs,
              nowMs <= challenge.expiresAtMs,
              nowMs + 5_000 >= challenge.issuedAtMs,
              !consumedChallengeIds.contains(challenge.challengeId) else {
            return false
        }

        let expectedHex = signChallenge(
            challenge,
            biometricVerified: response.biometricVerified,
            localFingerprint: localFingerprint,
            peerFingerprint: peerFingerprint
        )
        let expected = Data(expectedHex.lowercased().utf8)
        let actual = Data(response.hmacSignatureHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().utf8)
        guard expected.count == actual.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(expected, actual) { diff |= (a ^ b) }
        guard diff == 0 else { return false }

        consumedChallengeIds.insert(challenge.challengeId)
        return true
    }

    private static func canonicalString(
        _ challenge: ProximityUnlockChallengePayload,
        biometricVerified: Bool
    ) -> String {
        "\(challenge.challengeId)|\(challenge.nonceHex.lowercased())|\(challenge.macDeviceId)|\(challenge.issuedAtMs)|\(challenge.expiresAtMs)|\(biometricVerified)"
    }
}

// MARK: - Opt-In Keychain Unlock Credential Vault (macOS Sandbox/SIP Boundary Documented)

/// Stores the user's opt-in macOS login unlock credential strictly inside the macOS Keychain
/// (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
///
/// SECURITY & macOS SIP / SANDBOX BOUNDARIES:
/// 1. Credentials are NEVER stored unless the user explicitly enables Auto-Unlock and enters
///    their login password in Settings. Disabling Auto-Unlock immediately wipes the Keychain entry.
/// 2. Under macOS System Integrity Protection (SIP) and App Sandbox, third-party apps cannot
///    invoke Apple's private Continuity/Apple Watch `AuthenticationServices` unlock daemon.
///    Therefore, DroidLink requires a non-sandboxed hardened runtime build with Accessibility
///    permission to wake the display and submit the Keychain-stored credential after the paired
///    Android phone completes a cryptographic HMAC-SHA256 + single-use nonce + BiometricPrompt
///    verification over mTLS.
/// 3. If the user opts out of storing a Keychain credential, proximity return safely wakes the
///    display (`caffeinate -u`) for instant Touch ID / password unlock without touching Keychain.
public final class ProximityUnlockKeychainVault: Sendable {
    private let service = "com.droidlink.macos.proximity.unlock"
    private let account = "mac_login_unlock_secret"

    public init() {}

    public var isConfigured: Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }

    @discardableResult
    public func saveUnlockSecret(_ secret: String) -> Bool {
        guard !secret.isEmpty, let data = secret.data(using: .utf8) else { return false }
        clearUnlockSecret()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    public func readUnlockSecret() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public func clearUnlockSecret() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

// MARK: - Cleanly Wrapped macOS Screen Lock & Unlock Invocations

public enum MacScreenLockExecutor {
    /// Cleanly locks the macOS screen immediately using the native `login.framework` entry point,
    /// falling back to `CGSession -suspend` or `pmset displaysleepnow` if unavailable.
    public static func lockScreenNow() {
        typealias LockFn = @convention(c) () -> Void
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_LAZY) {
            defer { dlclose(handle) }
            if let sym = dlsym(handle, "SACLockScreenImmediate") {
                let lockFn = unsafeBitCast(sym, to: LockFn.self)
                lockFn()
                return
            }
        }

        // Fallback 1: CGSession -suspend (clean Fast User Switching lock screen)
        let cgSessionPath = "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"
        if FileManager.default.isExecutableFile(atPath: cgSessionPath) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: cgSessionPath)
            proc.arguments = ["-suspend"]
            try? proc.run()
            return
        }

        // Fallback 2: Put display to sleep (triggers password-after-sleep if enabled)
        let pmset = Process()
        pmset.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        pmset.arguments = ["displaysleepnow"]
        try? pmset.run()
    }

    /// Wakes the display (`caffeinate -u -t 2`) and, only when Accessibility is granted AND
    /// the user explicitly opted into Keychain credential unlock, injects the secret via `CGEvent`
    /// without ever logging or persisting the plaintext outside memory.
    public static func wakeAndUnlockIfPermitted(secret: String?) {
        let wake = Process()
        wake.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        wake.arguments = ["-u", "-t", "2"]
        try? wake.run()
        wake.waitUntilExit()

        guard let secret, !secret.isEmpty, AXIsProcessTrusted() else { return }

        // Brief pause for loginwindow password field to accept focus after display wake.
        usleep(450_000)

        let source = CGEventSource(stateID: .hidSystemState)
        var utf16 = Array(secret.utf16)
        for index in utf16.indices {
            var ch = utf16[index]
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &ch)
                up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &ch)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
            // Zero each code unit immediately after posting
            utf16[index] = 0
        }
        // Submit Return key (0x24)
        if let retDown = CGEvent(keyboardEventSource: source, virtualKey: 0x24, keyDown: true),
           let retUp = CGEvent(keyboardEventSource: source, virtualKey: 0x24, keyDown: false) {
            retDown.post(tap: .cghidEventTap)
            retUp.post(tap: .cghidEventTap)
        }
    }
}

// MARK: - macOS Proximity Auto-Lock & Auto-Unlock Manager

@MainActor
public final class ProximityAutoLockManager: ObservableObject, DroidLinkFeatureModule {
    @Published public var policy: ProximityLockPolicy
    @Published public private(set) var lockState: ProximityLockState = .unknown
    @Published public private(set) var rawRssiDbm: Int?
    @Published public private(set) var filteredRssiDbm: Double?
    @Published public private(set) var awayCountdownSeconds: Int = 0
    @Published public private(set) var macScreenLocked: Bool = false
    @Published public private(set) var keychainUnlockConfigured: Bool = false
    @Published public private(set) var statusBanner: String = "Proximity Auto-Lock standby"

    public let handledTypes: Set<MessageType> = [
        .proximityLockConfig,
        .proximityUnlockResponse
    ]

    private weak var router: DroidLinkTransportRouter?
    private let keychain: DroidLinkKeychain
    private let vault = ProximityUnlockKeychainVault()
    private let kalmanFilter = RssiKalmanFilter()
    private let stateMachine: ProximityLockStateMachine

    private var activePeerDeviceId: String?
    private var lastRssiUpdatedAtMs: Int64?
    private var pendingChallenge: ProximityUnlockChallengePayload?
    private var consumedChallengeIds = Set<String>()
    private var evalTimer: Timer?
    private var screenObservers: [NSObjectProtocol] = []

    nonisolated private static let policyDefaultsKey = "com.droidlink.macos.proximity.autolock.policy.v25"

    public init(
        keychain: DroidLinkKeychain = .shared,
        router: DroidLinkTransportRouter? = nil
    ) {
        self.keychain = keychain
        self.router = router
        let loaded = Self.loadPolicy()
        self.policy = loaded
        self.stateMachine = ProximityLockStateMachine(initialPolicy: loaded)
        self.keychainUnlockConfigured = vault.isConfigured
        observeScreenLockNotifications()
        startPeriodicEvaluationTimer()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func saveAndSyncPolicy(_ next: ProximityLockPolicy) {
        let validated = next.validated()
        policy = validated
        stateMachine.updatePolicy(validated)
        Self.persistPolicy(validated)
        if !validated.autoUnlockEnabled {
            clearOptInUnlockCredential()
        }
        Task {
            try? await router?.send(
                type: .proximityLockConfig,
                payload: validated.toPayload(),
                toDeviceId: activePeerDeviceId
            )
            broadcastStatus()
        }
    }

    @discardableResult
    public func configureOptInUnlockCredential(_ password: String) -> Bool {
        let ok = vault.saveUnlockSecret(password)
        keychainUnlockConfigured = vault.isConfigured
        if ok {
            statusBanner = "Unlock credential encrypted in macOS Keychain (biometric verification required)."
            broadcastStatus()
        }
        return ok
    }

    public func clearOptInUnlockCredential() {
        vault.clearUnlockSecret()
        keychainUnlockConfigured = vault.isConfigured
        statusBanner = "Stored unlock credential removed from macOS Keychain."
        broadcastStatus()
    }

    /// Invoked by `BleProximityEngine` whenever a verified rotating-HMAC BLE advertisement arrives.
    public func ingestVerifiedPeerRssi(peerDeviceId: String, rssiDbm: Int, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        activePeerDeviceId = peerDeviceId
        rawRssiDbm = rssiDbm
        let filtered = kalmanFilter.update(rawRssiDbm: rssiDbm)
        filteredRssiDbm = filtered
        lastRssiUpdatedAtMs = nowMs
        evaluateStateMachine(filteredRssi: filtered, nowMs: nowMs)
    }

    /// `[FEAT-8]` Returns a fresh verified BLE RSSI snapshot when observed within `maxAgeMs`.
    public func recentProximitySnapshot(
        maxAgeMs: Int64 = 15_000,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> ProximityRssiSnapshot? {
        guard let rssi = filteredRssiDbm,
              let updatedAt = lastRssiUpdatedAtMs,
              (nowMs - updatedAt) <= max(1_000, maxAgeMs) else {
            return nil
        }
        return ProximityRssiSnapshot(
            peerDeviceId: activePeerDeviceId,
            filteredRssiDbm: rssi,
            updatedAtMs: updatedAt
        )
    }

    /// `[FEAT-8]` Checks whether the paired phone was recently seen at or above `minRssiDbm`.
    public func meetsProximityThreshold(
        minRssiDbm: Double = -68.0,
        maxAgeMs: Int64 = 15_000,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> Bool {
        guard let snap = recentProximitySnapshot(maxAgeMs: maxAgeMs, nowMs: nowMs) else {
            return false
        }
        return snap.filteredRssiDbm >= minRssiDbm
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .proximityLockConfig:
            if let cfg = try? envelope.decodePayload(ProximityLockConfigPayload.self) {
                var next = policy
                next.autoLockEnabled = cfg.autoLockEnabled
                next.autoUnlockEnabled = cfg.autoUnlockEnabled
                next.nearThresholdDbm = cfg.nearThresholdDbm
                next.farThresholdDbm = cfg.farThresholdDbm
                next.awayGraceSeconds = cfg.awayGraceSeconds
                next.requireBiometricForUnlock = cfg.requireBiometricForUnlock
                let validated = next.validated()
                policy = validated
                stateMachine.updatePolicy(validated)
                Self.persistPolicy(validated)
                if !validated.autoUnlockEnabled {
                    clearOptInUnlockCredential()
                }
                broadcastStatus()
            }

        case .proximityUnlockResponse:
            if let response = try? envelope.decodePayload(ProximityUnlockResponsePayload.self) {
                verifyAndExecuteUnlock(response: response, fromDeviceId: envelope.deviceId)
            }

        default:
            break
        }
    }

    private func evaluateStateMachine(filteredRssi: Double?, nowMs: Int64) {
        let transition = stateMachine.evaluate(
            filteredRssiDbm: filteredRssi,
            macScreenLocked: macScreenLocked,
            nowMs: nowMs
        )
        lockState = transition.state
        awayCountdownSeconds = transition.awayCountdownSeconds

        switch transition.action {
        case .lockMac:
            statusBanner = "Phone moved out of range — locking Mac now."
            MacScreenLockExecutor.lockScreenNow()
            broadcastStatus()

        case .issueUnlockChallenge:
            issueUnlockChallenge(nowMs: nowMs)

        case .none:
            if transition.state == .awayGrace {
                statusBanner = "Phone away — locking Mac in \(transition.awayCountdownSeconds)s…"
                broadcastStatus()
            }
        }
    }

    private func issueUnlockChallenge(nowMs: Int64) {
        guard let peerId = activePeerDeviceId else { return }
        var nonceBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, nonceBytes.count, &nonceBytes)
        let nonceHex = nonceBytes.map { String(format: "%02x", $0) }.joined()
        let macId = router?.localDeviceId ?? Host.current().localizedName ?? "mac"
        let macName = Host.current().localizedName ?? "Mac"

        let challenge = ProximityUnlockChallengePayload(
            challengeId: UUID().uuidString,
            nonceHex: nonceHex,
            macDeviceId: macId,
            macName: macName,
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 30_000,
            requireBiometric: policy.requireBiometricForUnlock
        )
        pendingChallenge = challenge
        statusBanner = "Phone returned nearby — waiting for Android biometric confirmation…"
        Task {
            try? await router?.send(
                type: .proximityUnlockChallenge,
                payload: challenge,
                toDeviceId: peerId
            )
            broadcastStatus()
        }
    }

    private func verifyAndExecuteUnlock(response: ProximityUnlockResponsePayload, fromDeviceId: String) {
        guard let challenge = pendingChallenge else { return }
        pendingChallenge = nil

        guard response.approved else {
            statusBanner = response.reason ?? "Proximity unlock canceled on Android."
            broadcastStatus()
            return
        }

        guard let localFp = (try? keychain.ensureIdentity())?.fingerprint,
              let peerFp = keychain.trustedDevice(byId: fromDeviceId)?.certFingerprint else {
            statusBanner = "Unlock rejected: paired certificate fingerprint missing."
            return
        }

        let valid = ProximityUnlockCrypto.verifyResponse(
            challenge: challenge,
            response: response,
            localFingerprint: localFp,
            peerFingerprint: peerFp,
            consumedChallengeIds: &consumedChallengeIds
        )
        guard valid else {
            statusBanner = "Unlock rejected: invalid HMAC signature or expired challenge."
            return
        }

        statusBanner = "Biometric proximity token verified — waking Mac…"
        let secret = policy.autoUnlockEnabled ? vault.readUnlockSecret() : nil
        Task.detached(priority: .userInitiated) {
            MacScreenLockExecutor.wakeAndUnlockIfPermitted(secret: secret)
        }
        broadcastStatus()
    }

    private func broadcastStatus() {
        let payload = ProximityLockStatusPayload(
            state: lockState.rawValue,
            rawRssiDbm: rawRssiDbm,
            filteredRssiDbm: filteredRssiDbm,
            awayCountdownSeconds: awayCountdownSeconds,
            macScreenLocked: macScreenLocked,
            keychainUnlockConfigured: keychainUnlockConfigured
        )
        Task {
            try? await router?.send(
                type: .proximityLockStatus,
                payload: payload,
                toDeviceId: activePeerDeviceId
            )
        }
    }

    private func observeScreenLockNotifications() {
        let dnc = DistributedNotificationCenter.default()
        let lockedObs = dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.macScreenLocked = true
                self?.broadcastStatus()
            }
        }
        let unlockedObs = dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.macScreenLocked = false
                self?.pendingChallenge = nil
                self?.broadcastStatus()
            }
        }
        screenObservers = [lockedObs, unlockedObs]
    }

    private func startPeriodicEvaluationTimer() {
        evalTimer?.invalidate()
        evalTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.policy.autoLockEnabled || self.policy.autoUnlockEnabled else { return }
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                self.evaluateStateMachine(filteredRssi: self.filteredRssiDbm, nowMs: nowMs)
            }
        }
    }

    private static func loadPolicy() -> ProximityLockPolicy {
        guard let data = UserDefaults.standard.data(forKey: policyDefaultsKey),
              let decoded = try? JSONDecoder().decode(ProximityLockPolicy.self, from: data) else {
            return ProximityLockPolicy()
        }
        return decoded.validated()
    }

    private static func persistPolicy(_ policy: ProximityLockPolicy) {
        if let data = try? JSONEncoder().encode(policy) {
            UserDefaults.standard.set(data, forKey: policyDefaultsKey)
        }
    }
}

// MARK: - SwiftUI BLE Proximity Auto-Lock & Auto-Unlock Settings Card

public struct ProximityAutoLockSettingsView: View {
    @ObservedObject var manager: ProximityAutoLockManager
    @State private var unlockPasswordInput: String = ""
    @State private var showingKeychainPrompt: Bool = false

    public init(manager: ProximityAutoLockManager) {
        self.manager = manager
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("BLE Proximity Auto-Lock & Auto-Unlock", systemImage: "lock.shield.fill")
                    .font(.headline)
                Spacer()
                if let rssi = manager.filteredRssiDbm {
                    Text(String(format: "%.1f dBm • %@", rssi, manager.lockState.rawValue.replacingOccurrences(of: "_", with: " ").capitalized))
                        .font(.caption.monospacedDigit().bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                }
            }

            Toggle("Auto-Lock Mac when paired Android walks away", isOn: Binding(
                get: { manager.policy.autoLockEnabled },
                set: { enabled in
                    var p = manager.policy
                    p.autoLockEnabled = enabled
                    manager.saveAndSyncPolicy(p)
                }
            ))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Near threshold: \(Int(manager.policy.nearThresholdDbm)) dBm")
                        .font(.caption)
                    Spacer()
                    Text("Far lock threshold: \(Int(manager.policy.farThresholdDbm)) dBm")
                        .font(.caption)
                }
                Slider(
                    value: Binding(
                        get: { manager.policy.farThresholdDbm },
                        set: { v in
                            var p = manager.policy
                            p.farThresholdDbm = v
                            manager.saveAndSyncPolicy(p)
                        }
                    ),
                    in: -95 ... -64,
                    step: 1
                )
                Stepper(
                    "Away Grace Timer: \(manager.policy.awayGraceSeconds) seconds",
                    value: Binding(
                        get: { manager.policy.awayGraceSeconds },
                        set: { sec in
                            var p = manager.policy
                            p.awayGraceSeconds = sec
                            manager.saveAndSyncPolicy(p)
                        }
                    ),
                    in: 3...60
                )
                .font(.caption)
            }

            Divider()

            Toggle("Opt-In Biometric-Gated Auto-Unlock on Return", isOn: Binding(
                get: { manager.policy.autoUnlockEnabled },
                set: { enabled in
                    var p = manager.policy
                    p.autoUnlockEnabled = enabled
                    manager.saveAndSyncPolicy(p)
                }
            ))

            if manager.policy.autoUnlockEnabled {
                Toggle("Require Android BiometricPrompt confirmation", isOn: Binding(
                    get: { manager.policy.requireBiometricForUnlock },
                    set: { req in
                        var p = manager.policy
                        p.requireBiometricForUnlock = req
                        manager.saveAndSyncPolicy(p)
                    }
                ))
                .font(.caption)

                HStack {
                    Text(manager.keychainUnlockConfigured ? "Keychain unlock secret: Configured (encrypted)" : "Keychain unlock secret: Not stored (wake-only)")
                        .font(.caption)
                        .foregroundStyle(manager.keychainUnlockConfigured ? .green : .secondary)
                    Spacer()
                    if manager.keychainUnlockConfigured {
                        Button("Clear Keychain", role: .destructive) {
                            manager.clearOptInUnlockCredential()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button("Store in Keychain…") {
                            showingKeychainPrompt = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                Text("macOS SIP & Sandbox Notice: Apple restricts direct loginwindow unlock APIs under SIP. DroidLink stores your optional unlock credential strictly in macOS Keychain (ThisDeviceOnly) and only submits it after verified mTLS + HMAC-SHA256 + Android biometric confirmation (requires Accessibility permission). Without Keychain storage, proximity return wakes your display for Touch ID.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(manager.statusBanner)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
        .sheet(isPresented: $showingKeychainPrompt) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Store Opt-In Unlock Credential in macOS Keychain")
                    .font(.headline)
                Text("Stored encrypted with kSecAttrAccessibleWhenUnlockedThisDeviceOnly. Never logged or transmitted off this Mac. Cleared immediately if you disable Auto-Unlock.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                SecureField("macOS Login Password", text: $unlockPasswordInput)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") {
                        unlockPasswordInput = ""
                        showingKeychainPrompt = false
                    }
                    Button("Save to Keychain") {
                        _ = manager.configureOptInUnlockCredential(unlockPasswordInput)
                        unlockPasswordInput = ""
                        showingKeychainPrompt = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(unlockPasswordInput.isEmpty)
                }
            }
            .padding(20)
            .frame(width: 420)
        }
    }
}
