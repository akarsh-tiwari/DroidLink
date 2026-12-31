import Combine
import Foundation
import Security
import CryptoKit

public struct PairedDeviceRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String { deviceId }
    public let deviceId: String
    public var deviceName: String
    public var deviceModel: String
    public var platform: String
    public var certFingerprint: String
    public var certPem: String
    public var lastKnownIp: String?
    public var wsPort: UInt16
    public var filePort: UInt16
    public var pairedAt: Date
    public var lastConnectedAt: Date?

    public init(
        deviceId: String,
        deviceName: String,
        deviceModel: String,
        platform: String,
        certFingerprint: String,
        certPem: String,
        lastKnownIp: String? = nil,
        wsPort: UInt16 = DroidLinkPorts.wsPort,
        filePort: UInt16 = DroidLinkPorts.filePort,
        pairedAt: Date = Date(),
        lastConnectedAt: Date? = nil
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.deviceModel = deviceModel
        self.platform = platform
        self.certFingerprint = certFingerprint.lowercased()
        self.certPem = certPem
        self.lastKnownIp = lastKnownIp
        self.wsPort = wsPort
        self.filePort = filePort
        self.pairedAt = pairedAt
        self.lastConnectedAt = lastConnectedAt
    }
}

/// Thread-safe persistent store for paired Android devices and X.509 certificate pins.
/// Supports multi-device pairing (2-3+ phones) and clean atomic overwrite of stale pinned certificates on re-pair.
@MainActor
public final class DeviceTrustStore: ObservableObject {
    @Published public private(set) var pairedDevices: [PairedDeviceRecord] = []

    private let storeURL: URL
    private let keychainService = "com.droidlink.macos.certpins"
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private weak var linkedKeychain: DroidLinkKeychain?
    private var isSyncingFromKeychain = false

    public init(directory: URL? = nil) {
        let baseDir: URL
        if let directory {
            baseDir = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            baseDir = appSupport.appendingPathComponent("DroidLink", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.storeURL = baseDir.appendingPathComponent("paired-devices-v2.json")

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec

        loadFromDisk()
    }

    /// `[FIX-2]` Links `DeviceTrustStore` and `DroidLinkKeychain` so pairing, updates, and revocations
    /// stay atomically synchronized across both stores with zero drift.
    public func attachKeychainSync(_ keychain: DroidLinkKeychain) {
        linkedKeychain = keychain
        syncFromKeychain(keychain)
        keychain.onTrustStoreMutated = { [weak self, weak keychain] in
            Task { @MainActor [weak self, weak keychain] in
                guard let self, let keychain else { return }
                self.syncFromKeychain(keychain)
            }
        }
    }

    public func syncFromKeychain(_ keychain: DroidLinkKeychain) {
        guard !isSyncingFromKeychain else { return }
        isSyncingFromKeychain = true
        defer { isSyncingFromKeychain = false }

        let kcRecords = keychain.asPairedDeviceRecords()
        var mergedById: [String: PairedDeviceRecord] = [:]
        for existing in pairedDevices {
            mergedById[existing.deviceId] = existing
        }
        let kcIds = Set(kcRecords.map(\.deviceId))
        // Prefer fresh certPem from keychain when available; preserve existing v2 certPem if keychain has none
        var next: [PairedDeviceRecord] = []
        for var rec in kcRecords {
            if rec.certPem.isEmpty, let existing = mergedById[rec.deviceId], !existing.certPem.isEmpty {
                rec.certPem = existing.certPem
            }
            next.append(rec)
        }
        for stale in pairedDevices where !kcIds.contains(stale.deviceId) {
            deleteKeychainFingerprint(for: stale.deviceId)
        }
        pairedDevices = next
        persistToDisk()
    }

    public func device(for deviceId: String) -> PairedDeviceRecord? {
        pairedDevices.first { $0.deviceId == deviceId }
    }

    public func verifyPinnedCertificate(deviceId: String, presentedFingerprint: String) -> Bool {
        guard let record = device(for: deviceId) else { return false }
        let normalized = Self.normalizeFingerprint(presentedFingerprint)
        if let keychainPin = readKeychainFingerprint(for: deviceId) {
            return keychainPin == normalized && record.certFingerprint == normalized
        }
        return record.certFingerprint == normalized
    }

    /// Registers a newly paired device OR cleanly overwrites an existing/reinstalled device's pinned certificate.
    /// If the Android app was reinstalled, it may have a new `deviceId` with the same `deviceName` + `deviceModel`,
    /// or the same `deviceId` with a new certificate. Both cases are cleanly purged and replaced atomically.
    public func upsertPairedDevice(
        _ record: PairedDeviceRecord,
        replaceMatchingModelName: Bool = true
    ) {
        let existingMatch = pairedDevices.first { $0.deviceId == record.deviceId }
        let mergedCertPem = record.certPem.isEmpty ? (existingMatch?.certPem ?? "") : record.certPem
        let mergedLastKnownIp: String? = {
            if let ip = record.lastKnownIp, !ip.isEmpty, ip != "127.0.0.1" {
                return ip
            }
            return existingMatch?.lastKnownIp
        }()
        let normalizedRecord = PairedDeviceRecord(
            deviceId: record.deviceId,
            deviceName: record.deviceName,
            deviceModel: record.deviceModel,
            platform: record.platform,
            certFingerprint: Self.normalizeFingerprint(record.certFingerprint),
            certPem: mergedCertPem,
            lastKnownIp: mergedLastKnownIp,
            wsPort: record.wsPort,
            filePort: record.filePort,
            pairedAt: existingMatch?.pairedAt ?? record.pairedAt,
            lastConnectedAt: record.lastConnectedAt ?? Date()
        )

        // Collect stale entries to remove (exact deviceId match, or reinstall duplicate with same model+name)
        let staleIds = pairedDevices.filter { existing in
            if existing.deviceId == normalizedRecord.deviceId {
                return true
            }
            if replaceMatchingModelName &&
                !normalizedRecord.deviceModel.isEmpty &&
                existing.deviceModel.caseInsensitiveCompare(normalizedRecord.deviceModel) == .orderedSame &&
                existing.deviceName.caseInsensitiveCompare(normalizedRecord.deviceName) == .orderedSame {
                return true
            }
            return false
        }.map(\.deviceId)

        for staleId in staleIds {
            deleteKeychainFingerprint(for: staleId)
        }

        pairedDevices.removeAll { staleIds.contains($0.deviceId) }
        pairedDevices.append(normalizedRecord)

        writeKeychainFingerprint(normalizedRecord.certFingerprint, for: normalizedRecord.deviceId)
        persistToDisk()
        if !isSyncingFromKeychain {
            linkedKeychain?.syncTrustedDevices(from: pairedDevices)
        }
    }

    public func updateEndpoint(
        deviceId: String,
        lastKnownIp: String?,
        wsPort: UInt16? = nil,
        filePort: UInt16? = nil,
        connectedNow: Bool = false
    ) {
        guard let idx = pairedDevices.firstIndex(where: { $0.deviceId == deviceId }) else { return }
        if let ip = lastKnownIp, !ip.isEmpty, ip != "127.0.0.1" {
            pairedDevices[idx].lastKnownIp = ip
        }
        if let wsPort { pairedDevices[idx].wsPort = wsPort }
        if let filePort { pairedDevices[idx].filePort = filePort }
        if connectedNow { pairedDevices[idx].lastConnectedAt = Date() }
        persistToDisk()
        if !isSyncingFromKeychain {
            linkedKeychain?.syncTrustedDevices(from: pairedDevices)
        }
    }

    public func unpair(deviceId: String) {
        pairedDevices.removeAll { $0.deviceId == deviceId }
        deleteKeychainFingerprint(for: deviceId)
        persistToDisk()
        if !isSyncingFromKeychain {
            linkedKeychain?.syncTrustedDevices(from: pairedDevices)
        }
    }

    public static func sha256Fingerprint(derData: Data) -> String {
        let digest = SHA256.hash(data: derData)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Fingerprint(pemString: String) -> String? {
        let cleaned = pemString
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .joined()
        guard let der = Data(base64Encoded: cleaned) else { return nil }
        return sha256Fingerprint(derData: der)
    }

    public static func normalizeFingerprint(_ fp: String) -> String {
        fp.lowercased()
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "")
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        guard FileManager.default.fileExists(atPath: storeURL.path) else {
            pairedDevices = []
            return
        }
        do {
            let data = try Data(contentsOf: storeURL)
            pairedDevices = try decoder.decode([PairedDeviceRecord].self, from: data)
        } catch {
            pairedDevices = []
        }
    }

    private func persistToDisk() {
        do {
            let data = try encoder.encode(pairedDevices)
            try data.write(to: storeURL, options: [.atomic])
        } catch {
            NSLog("[DroidLink][TrustStore] Failed to persist paired devices: \(error.localizedDescription)")
        }
    }

    // MARK: - Keychain Certificate Pinning

    private func writeKeychainFingerprint(_ fingerprint: String, for deviceId: String) {
        deleteKeychainFingerprint(for: deviceId)
        guard let data = fingerprint.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: deviceId,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private func readKeychainFingerprint(for deviceId: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: deviceId,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteKeychainFingerprint(for deviceId: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: deviceId
        ]
        SecItemDelete(query as CFDictionary)
    }
}
