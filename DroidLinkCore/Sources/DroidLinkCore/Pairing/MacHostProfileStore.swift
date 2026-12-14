// Built with DroidLink by Vaibhav Tripathi.

import Foundation
import Security

public enum MacLocationPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case home = "Home"
    case office = "Office"
    case studio = "Studio"
    case portable = "Portable"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .home: return "house.fill"
        case .office: return "building.2.fill"
        case .studio: return "desktopcomputer"
        case .portable: return "laptopcomputer"
        }
    }
}

/// Paired Mac host profile supporting multi-Mac switching (Home / Office / Studio Macs)
/// with pinned X.509 SHA-256 fingerprint, candidate LAN IPs, mDNS hostname, and priority ordering.
public struct MacHostProfile: Codable, Identifiable, Equatable, Sendable {
    public var id: String { deviceId }
    public let deviceId: String
    public var macName: String
    public var friendlyLabel: String
    public var locationPreset: MacLocationPreset
    public var mdnsHostname: String?
    public var lastKnownIps: [String]
    public var wsPort: UInt16
    public var filePort: UInt16
    public var chunkedPort: UInt16
    public var pinnedCertFingerprint: String // 64-char lowercase SHA-256
    public var priority: Int
    public var isDefault: Bool
    public var pairedAt: Date
    public var lastConnectedAt: Date?

    public init(
        deviceId: String,
        macName: String,
        friendlyLabel: String? = nil,
        locationPreset: MacLocationPreset = .home,
        mdnsHostname: String? = nil,
        lastKnownIps: [String] = [],
        wsPort: UInt16 = DroidLinkPorts.wsPort,
        filePort: UInt16 = DroidLinkPorts.filePort,
        chunkedPort: UInt16 = DroidLinkPorts.chunkedTransferPort,
        pinnedCertFingerprint: String,
        priority: Int = 100,
        isDefault: Bool = false,
        pairedAt: Date = Date(),
        lastConnectedAt: Date? = nil
    ) {
        self.deviceId = deviceId
        self.macName = macName
        self.friendlyLabel = friendlyLabel?.isEmpty == false ? friendlyLabel! : macName
        self.locationPreset = locationPreset
        self.mdnsHostname = mdnsHostname
        self.lastKnownIps = lastKnownIps
        self.wsPort = wsPort
        self.filePort = filePort
        self.chunkedPort = chunkedPort
        self.pinnedCertFingerprint = DroidLinkCrypto.normalizeFingerprint(pinnedCertFingerprint)
        self.priority = priority
        self.isDefault = isDefault
        self.pairedAt = pairedAt
        self.lastConnectedAt = lastConnectedAt
    }

    public var primaryHost: String? {
        lastKnownIps.first ?? mdnsHostname
    }
}

/// Thread-safe multi-Mac pairing profile store shared across `DroidLinkiOS`, `DroidLinkiOSShareExtension`, and macOS.
/// Persists metadata in JSON (optionally inside the iOS App Group container) and certificate pins in the Keychain.
public final class MacHostProfileStore: @unchecked Sendable {
    private let lock = NSLock()
    private let storeURL: URL
    private let keychainService: String
    private let useKeychain: Bool
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var profiles: [MacHostProfile] = []

    public init(
        storageDirectory: URL? = nil,
        appGroupIdentifier: String? = nil,
        keychainService: String = "com.droidlink.shared.machost.pins.v2",
        useKeychain: Bool = true
    ) {
        let baseDir: URL
        if let storageDirectory {
            baseDir = storageDirectory
        } else if let groupId = appGroupIdentifier,
                  let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupId) {
            baseDir = groupURL.appendingPathComponent("DroidLinkProfiles", isDirectory: true)
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            baseDir = appSupport.appendingPathComponent("DroidLinkProfiles", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.storeURL = baseDir.appendingPathComponent("mac-host-profiles-v2.json")
        self.keychainService = keychainService
        self.useKeychain = useKeychain

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec

        self.profiles = loadLocked()
    }

    public func allProfiles() -> [MacHostProfile] {
        lock.lock()
        defer { lock.unlock() }
        return sortedProfiles(profiles)
    }

    public func activeDefaultProfile() -> MacHostProfile? {
        lock.lock()
        defer { lock.unlock() }
        if let explicit = profiles.first(where: \.isDefault) { return explicit }
        return sortedProfiles(profiles).first
    }

    public func profile(for deviceId: String) -> MacHostProfile? {
        lock.lock()
        defer { lock.unlock() }
        return profiles.first { $0.deviceId == deviceId }
    }

    /// Saves or atomically updates a Mac pairing profile (overwriting stale certificate pins on re-pair).
    @discardableResult
    public func upsert(_ profile: MacHostProfile) -> MacHostProfile {
        lock.lock()
        defer { lock.unlock() }

        var normalized = profile
        normalized.pinnedCertFingerprint = DroidLinkCrypto.normalizeFingerprint(profile.pinnedCertFingerprint)
        normalized.lastKnownIps = Array(NSOrderedSet(array: profile.lastKnownIps.filter { !$0.isEmpty })) as? [String] ?? profile.lastKnownIps

        if profiles.isEmpty {
            normalized.isDefault = true
        } else if normalized.isDefault {
            for idx in profiles.indices {
                profiles[idx].isDefault = false
            }
        }

        if let idx = profiles.firstIndex(where: { $0.deviceId == normalized.deviceId }) {
            let preserveDefault = profiles[idx].isDefault || normalized.isDefault
            normalized.isDefault = preserveDefault
            profiles[idx] = normalized
        } else {
            profiles.append(normalized)
        }

        if useKeychain {
            writeKeychainPin(normalized.pinnedCertFingerprint, for: normalized.deviceId)
        }
        persistLocked()
        return normalized
    }

    public func setDefaultProfile(deviceId: String) {
        lock.lock()
        defer { lock.unlock() }
        guard profiles.contains(where: { $0.deviceId == deviceId }) else { return }
        for idx in profiles.indices {
            profiles[idx].isDefault = (profiles[idx].deviceId == deviceId)
        }
        persistLocked()
    }

    public func updateMetadata(
        deviceId: String,
        friendlyLabel: String? = nil,
        locationPreset: MacLocationPreset? = nil,
        mdnsHostname: String? = nil,
        priority: Int? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = profiles.firstIndex(where: { $0.deviceId == deviceId }) else { return }
        if let friendlyLabel, !friendlyLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            profiles[idx].friendlyLabel = friendlyLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let locationPreset { profiles[idx].locationPreset = locationPreset }
        if let mdnsHostname { profiles[idx].mdnsHostname = mdnsHostname }
        if let priority { profiles[idx].priority = priority }
        persistLocked()
    }

    public func recordConnection(deviceId: String, host: String, connectedAt: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = profiles.firstIndex(where: { $0.deviceId == deviceId }) else { return }
        profiles[idx].lastConnectedAt = connectedAt
        if !host.isEmpty && host != "127.0.0.1" {
            var ips = profiles[idx].lastKnownIps.filter { $0 != host }
            ips.insert(host, at: 0)
            profiles[idx].lastKnownIps = Array(ips.prefix(6))
        }
        persistLocked()
    }

    public func verifyPinnedCertificate(deviceId: String, presentedFingerprint: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let profile = profiles.first(where: { $0.deviceId == deviceId }) else { return false }
        let presented = DroidLinkCrypto.normalizeFingerprint(presentedFingerprint)
        guard DroidLinkValidation.isValidSHA256Hex(presented) else { return false }
        if useKeychain, let keychainPin = readKeychainPin(for: deviceId) {
            return DroidLinkCrypto.constantTimeEqual(Data(keychainPin.utf8), Data(presented.utf8)) &&
                   DroidLinkCrypto.constantTimeEqual(Data(profile.pinnedCertFingerprint.utf8), Data(presented.utf8))
        }
        return DroidLinkCrypto.constantTimeEqual(Data(profile.pinnedCertFingerprint.utf8), Data(presented.utf8))
    }

    public func remove(deviceId: String) {
        lock.lock()
        defer { lock.unlock() }
        let removedWasDefault = profiles.first(where: { $0.deviceId == deviceId })?.isDefault ?? false
        profiles.removeAll { $0.deviceId == deviceId }
        if useKeychain { deleteKeychainPin(for: deviceId) }
        if removedWasDefault, !profiles.isEmpty {
            let nextId = sortedProfiles(profiles).first?.deviceId
            for idx in profiles.indices {
                profiles[idx].isDefault = (profiles[idx].deviceId == nextId)
            }
        }
        persistLocked()
    }

    private func sortedProfiles(_ items: [MacHostProfile]) -> [MacHostProfile] {
        items.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault && !rhs.isDefault }
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return (lhs.lastConnectedAt ?? lhs.pairedAt) > (rhs.lastConnectedAt ?? rhs.pairedAt)
        }
    }

    private func loadLocked() -> [MacHostProfile] {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? decoder.decode([MacHostProfile].self, from: data) else {
            return []
        }
        return decoded.filter { DroidLinkValidation.isValidSHA256Hex($0.pinnedCertFingerprint) }
    }

    private func persistLocked() {
        guard let data = try? encoder.encode(profiles) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }

    private func writeKeychainPin(_ fingerprint: String, for deviceId: String) {
        deleteKeychainPin(for: deviceId)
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

    private func readKeychainPin(for deviceId: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: deviceId,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteKeychainPin(for deviceId: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: deviceId
        ]
        SecItemDelete(query as CFDictionary)
    }
}
