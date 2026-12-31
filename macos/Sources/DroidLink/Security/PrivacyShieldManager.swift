// Built with DroidLink by Vaibhav Tripathi.

import Combine
import CryptoKit
import DroidLinkCore
import Foundation
#if os(macOS)
import AppKit
#endif

/// Tamper-evident hash-chained local Security Audit Log entry (`[FEAT-18]`).
/// Each entry commits to `SHA-256(previousHash + "|" + sequence + "|" + timestampMs + "|" + category + "|" + summary + "|" + deviceId)`
/// so any unauthorized local tampering breaks `SecurityAuditLog.verifyChainIntegrity()`.
public struct SecurityAuditEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let sequence: Int64
    public let timestampMs: Int64
    public let category: String
    public let summary: String
    public let peerDeviceId: String?
    public let previousHash: String
    public let entryHash: String

    public init(
        id: String = UUID().uuidString,
        sequence: Int64,
        timestampMs: Int64,
        category: String,
        summary: String,
        peerDeviceId: String?,
        previousHash: String,
        entryHash: String
    ) {
        self.id = id
        self.sequence = sequence
        self.timestampMs = timestampMs
        self.category = category
        self.summary = summary
        self.peerDeviceId = peerDeviceId
        self.previousHash = previousHash
        self.entryHash = entryHash
    }

    public static func computeHash(
        sequence: Int64,
        timestampMs: Int64,
        category: String,
        summary: String,
        peerDeviceId: String?,
        previousHash: String
    ) -> String {
        let canonical = "\(previousHash)|\(sequence)|\(timestampMs)|\(category)|\(summary)|\(peerDeviceId ?? "")"
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// Persistent hash-chained local Security Audit Log stored with `0600` POSIX permissions.
public final class SecurityAuditLog: @unchecked Sendable {
    public static let genesisHash = String(repeating: "0", count: 64)

    private let lock = NSLock()
    private let storageURL: URL?
    private let maxEntries: Int
    private var entries: [SecurityAuditEntry] = []

    public init(storageURL: URL? = nil, maxEntries: Int = 500) {
        self.storageURL = storageURL
        self.maxEntries = max(10, maxEntries)
        loadFromDiskLocked()
    }

    @discardableResult
    public func append(
        category: String,
        summary: String,
        peerDeviceId: String? = nil,
        timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> SecurityAuditEntry {
        lock.lock()
        defer { lock.unlock() }

        let prevHash = entries.last?.entryHash ?? Self.genesisHash
        let nextSeq = (entries.last?.sequence ?? 0) + 1
        let hash = SecurityAuditEntry.computeHash(
            sequence: nextSeq,
            timestampMs: timestampMs,
            category: category,
            summary: summary,
            peerDeviceId: peerDeviceId,
            previousHash: prevHash
        )
        let entry = SecurityAuditEntry(
            sequence: nextSeq,
            timestampMs: timestampMs,
            category: category,
            summary: summary,
            peerDeviceId: peerDeviceId,
            previousHash: prevHash,
            entryHash: hash
        )
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        saveToDiskLocked()
        return entry
    }

    public func allEntries() -> [SecurityAuditEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    /// Verifies the full SHA-256 hash chain across all retained entries.
    /// Returns `false` if any field or link in the chain was modified or reordered.
    public func verifyChainIntegrity() -> Bool {
        lock.lock()
        let snapshot = entries
        lock.unlock()
        return Self.verifyChain(snapshot)
    }

    public static func verifyChain(_ chain: [SecurityAuditEntry]) -> Bool {
        guard !chain.isEmpty else { return true }
        for idx in chain.indices {
            let entry = chain[idx]
            if idx == 0 {
                if entry.sequence == 1 && entry.previousHash != genesisHash {
                    return false
                }
            } else {
                let prev = chain[idx - 1]
                if entry.sequence != prev.sequence + 1 { return false }
                if entry.previousHash != prev.entryHash { return false }
            }
            let expected = SecurityAuditEntry.computeHash(
                sequence: entry.sequence,
                timestampMs: entry.timestampMs,
                category: entry.category,
                summary: entry.summary,
                peerDeviceId: entry.peerDeviceId,
                previousHash: entry.previousHash
            )
            if !DroidLinkCrypto.constantTimeEqual(Data(expected.utf8), Data(entry.entryHash.utf8)) {
                return false
            }
        }
        return true
    }

    private func loadFromDiskLocked() {
        guard let storageURL,
              let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([SecurityAuditEntry].self, from: data) else {
            return
        }
        entries = decoded
    }

    private func saveToDiskLocked() {
        guard let storageURL else { return }
        let parent = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(entries) {
            try? data.write(to: storageURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
        }
    }
}

/// Privacy Shield & Security Governance Engine (`[FEAT-18]`).
/// - Honors macOS `ConcealedType` / `TransientType` / `AutoGeneratedType` & Android Sensitive App Exclusion.
/// - Manages Mirroring Privacy Blackout/Blur state (`privacy_blackout_set` / `privacy_blackout_status`).
/// - Enforces 60-second clipboard auto-expire (clears pasteboard only if `changeCount` still matches).
/// - Provides LAN-Only Strict Mode toggle (restricts transports to private LAN & USB loopback).
/// - Orchestrates Remote Session Revocation and maintains the local tamper-evident Security Audit Log.
@MainActor
public final class PrivacyShieldManager: ObservableObject, DroidLinkFeatureModule {
    public static let defaultClipboardAutoExpireSeconds: TimeInterval = 60.0

    public static let defaultExcludedAndroidPackages: Set<String> = [
        "com.agilebits.onepassword",
        "com.onepassword.android",
        "com.x8bit.bitwarden",
        "keepass2android.keepass2android",
        "com.lastpass.lpandroid",
        "com.dashlane",
        "com.google.android.apps.authenticator2",
        "com.authy.authy",
        "com.duosecurity.duomobile",
        "com.microsoft.authenticator",
        "com.android.settings"
    ]

    public static let concealedPasteboardTypeNames: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "de.petermaurer.TransientPasteboardType"
    ]

    @Published public var mirrorPrivacyBlackoutActive: Bool = false
    @Published public var mirrorPrivacyBlurActive: Bool = false
    @Published public var clipboardAutoExpireEnabled: Bool = true
    @Published public var clipboardAutoExpireSeconds: TimeInterval = PrivacyShieldManager.defaultClipboardAutoExpireSeconds
    @Published public private(set) var clipboardExpireCountdownSeconds: Int = 0
    @Published public var lanOnlyStrictMode: Bool = false {
        didSet {
            lanOnlyLock.withLock { _lanOnlyStrictSnapshot = lanOnlyStrictMode }
            defaults.set(lanOnlyStrictMode, forKey: lanOnlyKey)
            if oldValue != lanOnlyStrictMode {
                recordAudit(
                    category: "network_policy",
                    summary: lanOnlyStrictMode ? "Enabled LAN-Only Strict Mode" : "Disabled LAN-Only Strict Mode"
                )
            }
        }
    }

    /// Thread-safe snapshot readable from background `DispatchQueue` transport & session queues without hopping to `@MainActor`.
    public nonisolated var isLanOnlyStrictModeActive: Bool {
        lanOnlyLock.withLock { _lanOnlyStrictSnapshot }
    }
    @Published public var excludedAndroidPackages: Set<String>
    @Published public private(set) var auditEntries: [SecurityAuditEntry] = []
    @Published public private(set) var auditChainValid: Bool = true
    @Published public private(set) var lastPrivacyNotice: String?

    public let handledTypes: Set<MessageType> = [.privacyBlackoutSet, .privacyBlackoutStatus, .pairRevoke]

    /// Invoked whenever Mirroring Privacy Blackout or Blur state changes locally or remotely.
    public var onMirrorBlackoutChanged: ((Bool, Bool) -> Void)?
    /// Invoked when a paired peer transmits a signed `pair_revoke` envelope (`(deviceId, reason)`).
    public var onRemoteSessionRevoked: ((String, String) -> Void)?

    public let auditLog: SecurityAuditLog
    private weak var router: DroidLinkTransportRouter?
    private let defaults: UserDefaults
    private let lanOnlyKey = "droidlink.privacy.lan_only_strict.v31"
    private let autoExpireKey = "droidlink.privacy.clipboard_auto_expire.v31"
    private let excludedPackagesKey = "droidlink.privacy.excluded_android_packages.v31"

    private let lanOnlyLock = NSLock()
    private nonisolated(unsafe) var _lanOnlyStrictSnapshot: Bool = false
    private var trackedClipboardChangeCount: Int?
    private var clipboardExpireTask: Task<Void, Never>?
    private var clipboardClearAction: (@MainActor () -> Void)?
    private var currentPasteboardChangeCount: (@MainActor () -> Int)?

    public init(
        router: DroidLinkTransportRouter? = nil,
        defaults: UserDefaults = .standard,
        auditLogURL: URL? = nil,
        pasteboardChangeCountProvider: (@MainActor () -> Int)? = nil,
        pasteboardClearAction: (@MainActor () -> Void)? = nil
    ) {
        self.router = router
        self.defaults = defaults
        let resolvedURL = auditLogURL ?? Self.defaultAuditLogURL()
        self.auditLog = SecurityAuditLog(storageURL: resolvedURL)
        let initialLanOnly = defaults.bool(forKey: lanOnlyKey)
        self._lanOnlyStrictSnapshot = initialLanOnly
        self.lanOnlyStrictMode = initialLanOnly
        self.clipboardAutoExpireEnabled = defaults.object(forKey: autoExpireKey) as? Bool ?? true
        if let saved = defaults.stringArray(forKey: excludedPackagesKey), !saved.isEmpty {
            self.excludedAndroidPackages = Set(saved)
        } else {
            self.excludedAndroidPackages = Self.defaultExcludedAndroidPackages
        }
        self.currentPasteboardChangeCount = pasteboardChangeCountProvider
        self.clipboardClearAction = pasteboardClearAction
        self.auditEntries = auditLog.allEntries()
        self.auditChainValid = auditLog.verifyChainIntegrity()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    // MARK: - Concealed Pasteboard & Sensitive Android App Exclusion

    public func shouldSuppressLocalPasteboard(typeNames: [String]) -> Bool {
        for name in typeNames {
            if Self.concealedPasteboardTypeNames.contains(name) {
                return true
            }
            if name.localizedCaseInsensitiveContains("password") || name.localizedCaseInsensitiveContains("concealed") {
                return true
            }
        }
        return false
    }

    public func isAndroidPackageExcluded(_ packageName: String?) -> Bool {
        guard let pkg = packageName?.trimmingCharacters(in: .whitespacesAndNewlines), !pkg.isEmpty else {
            return false
        }
        if excludedAndroidPackages.contains(pkg) { return true }
        let lower = pkg.lowercased()
        return lower.contains("keepass")
            || lower.contains("bitwarden")
            || lower.contains("1password")
            || lower.contains("onepassword")
            || lower.contains("authenticator")
    }

    public func setAndroidPackageExcluded(_ packageName: String, excluded: Bool) {
        let trimmed = packageName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if excluded {
            excludedAndroidPackages.insert(trimmed)
        } else {
            excludedAndroidPackages.remove(trimmed)
        }
        defaults.set(Array(excludedAndroidPackages).sorted(), forKey: excludedPackagesKey)
        recordAudit(
            category: "privacy_exclusion",
            summary: "\(excluded ? "Added" : "Removed") sensitive Android app exclusion: \(trimmed)"
        )
    }

    // MARK: - Mirroring Privacy Blackout & Blur

    public func setMirrorPrivacyBlackout(
        enabled: Bool,
        blurLocally: Bool = true,
        dimBrightnessPercent: Int = 0,
        lockScreenOnExit: Bool = false,
        reason: String? = "User toggled Privacy Shield",
        deviceId: String? = nil
    ) {
        mirrorPrivacyBlackoutActive = enabled
        mirrorPrivacyBlurActive = enabled && blurLocally
        onMirrorBlackoutChanged?(mirrorPrivacyBlackoutActive, mirrorPrivacyBlurActive)
        lastPrivacyNotice = enabled ? "Mirroring Privacy Blackout active" : "Mirroring Privacy Blackout off"
        recordAudit(
            category: "privacy_blackout",
            summary: enabled ? "Enabled Mirroring Privacy Blackout (dim=\(dimBrightnessPercent)%)" : "Disabled Mirroring Privacy Blackout",
            peerDeviceId: deviceId
        )

        let payload = PrivacyBlackoutSetPayload(
            enabled: enabled,
            dimBrightnessPercent: max(0, min(100, dimBrightnessPercent)),
            lockScreenOnExit: lockScreenOnExit,
            reason: reason
        )
        Task {
            try? await router?.send(type: .privacyBlackoutSet, payload: payload, toDeviceId: deviceId)
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .privacyBlackoutSet:
            guard let req = try? envelope.decodePayload(PrivacyBlackoutSetPayload.self) else { return }
            mirrorPrivacyBlackoutActive = req.enabled
            mirrorPrivacyBlurActive = req.enabled
            onMirrorBlackoutChanged?(mirrorPrivacyBlackoutActive, mirrorPrivacyBlurActive)
            lastPrivacyNotice = req.enabled
                ? (req.reason ?? "Remote peer enabled Mirroring Privacy Blackout")
                : "Mirroring Privacy Blackout cleared"
            recordAudit(
                category: "privacy_blackout",
                summary: "Peer set privacy blackout=\(req.enabled)",
                peerDeviceId: envelope.deviceId
            )
            let ack = PrivacyBlackoutStatusPayload(
                active: mirrorPrivacyBlackoutActive,
                previousBrightnessPercent: nil,
                supported: true,
                message: lastPrivacyNotice
            )
            try? await router?.send(type: .privacyBlackoutStatus, payload: ack, toDeviceId: envelope.deviceId)

        case .privacyBlackoutStatus:
            guard let st = try? envelope.decodePayload(PrivacyBlackoutStatusPayload.self) else { return }
            mirrorPrivacyBlackoutActive = st.active
            mirrorPrivacyBlurActive = st.active
            onMirrorBlackoutChanged?(mirrorPrivacyBlackoutActive, mirrorPrivacyBlurActive)
            lastPrivacyNotice = st.message ?? (st.active ? "Phone screen blacked out for privacy" : "Phone screen restored")

        case .pairRevoke:
            let payload = try? envelope.decodePayload(PairRevokePayload.self)
            let reason = payload?.reason ?? "Revoked by peer"
            recordSessionRevocation(deviceId: envelope.deviceId, reason: reason)
            onRemoteSessionRevoked?(envelope.deviceId, reason)

        default:
            break
        }
    }

    // MARK: - 60-Second Clipboard Auto-Expire

    public func setClipboardAutoExpireEnabled(_ enabled: Bool) {
        clipboardAutoExpireEnabled = enabled
        defaults.set(enabled, forKey: autoExpireKey)
        if !enabled {
            cancelClipboardAutoExpire()
        }
    }

    /// Arms a 60-second (or custom `seconds`) auto-clear timer for the just-synced pasteboard write.
    /// When it fires, the pasteboard is cleared ONLY if no newer local copy happened (`changeCount` matches).
    public func scheduleClipboardAutoExpire(
        expectedChangeCount: Int,
        seconds: TimeInterval? = nil
    ) {
        cancelClipboardAutoExpire()
        guard clipboardAutoExpireEnabled else { return }
        let duration = max(1.0, seconds ?? clipboardAutoExpireSeconds)
        trackedClipboardChangeCount = expectedChangeCount
        clipboardExpireCountdownSeconds = Int(ceil(duration))

        clipboardExpireTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(duration)
            while !Task.isCancelled {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 {
                    break
                }
                self.clipboardExpireCountdownSeconds = max(1, Int(ceil(remaining)))
                let step = min(1.0, remaining)
                try? await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            self.expireTrackedClipboardIfUnchanged()
        }
    }

    public func cancelClipboardAutoExpire() {
        clipboardExpireTask?.cancel()
        clipboardExpireTask = nil
        trackedClipboardChangeCount = nil
        clipboardExpireCountdownSeconds = 0
    }

    /// Deterministically checks whether the pasteboard still holds our tracked synced item and clears it if so.
    @discardableResult
    public func expireTrackedClipboardIfUnchanged() -> Bool {
        defer {
            trackedClipboardChangeCount = nil
            clipboardExpireCountdownSeconds = 0
            clipboardExpireTask = nil
        }
        guard let expected = trackedClipboardChangeCount else { return false }
        let currentCount: Int
        if let provider = currentPasteboardChangeCount {
            currentCount = provider()
        } else {
            #if os(macOS)
            currentCount = NSPasteboard.general.changeCount
            #else
            currentCount = expected
            #endif
        }
        guard currentCount == expected else { return false }

        if let clearAction = clipboardClearAction {
            clearAction()
        } else {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            #endif
        }
        lastPrivacyNotice = "Cleared synced clipboard item after \(Int(clipboardAutoExpireSeconds))s Privacy Shield expiry"
        recordAudit(category: "clipboard_expire", summary: "Auto-expired synced clipboard entry")
        return true
    }

    // MARK: - LAN-Only Strict Mode Transport Gate

    /// Validates whether a target host is permitted under current LAN-Only Strict Mode settings.
    public func isHostAllowed(_ host: String) -> Bool {
        if !lanOnlyStrictMode { return true }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "127.0.0.1" || trimmed == "::1" || trimmed == "localhost" {
            return true
        }
        return Validation.isPrivateLANIPv4(trimmed)
    }

    /// Blocks external STUN / WAN hole-punching when LAN-Only Strict Mode is enabled.
    public var allowsExternalP2pProbing: Bool {
        !lanOnlyStrictMode
    }

    // MARK: - Remote Session Revocation & Tamper-Evident Audit Log

    public func recordSessionRevocation(deviceId: String, reason: String = "Revoked by user") {
        recordAudit(
            category: "session_revocation",
            summary: "Revoked trusted session: \(reason)",
            peerDeviceId: deviceId
        )
        lastPrivacyNotice = "Revoked device \(deviceId)"
    }

    @discardableResult
    public func recordAudit(
        category: String,
        summary: String,
        peerDeviceId: String? = nil
    ) -> SecurityAuditEntry {
        let entry = auditLog.append(category: category, summary: summary, peerDeviceId: peerDeviceId)
        auditEntries = auditLog.allEntries()
        auditChainValid = auditLog.verifyChainIntegrity()
        return entry
    }

    public func verifyAuditIntegrity() -> Bool {
        let valid = auditLog.verifyChainIntegrity()
        auditChainValid = valid
        return valid
    }

    private static func defaultAuditLogURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("DroidLink", isDirectory: true)
            .appendingPathComponent("security-audit-log-v3.json")
    }
}
