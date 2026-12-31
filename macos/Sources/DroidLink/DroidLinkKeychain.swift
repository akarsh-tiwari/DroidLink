import CryptoKit
import Foundation
import Security

/// Represents a paired & trusted Android device persisted locally by DroidLink.
public struct TrustedAndroidDevice: Codable, Equatable, Identifiable, Sendable {
    public var deviceId: String
    public var name: String
    public var model: String
    public var certFingerprint: String // 64-char uppercase SHA-256 of DER X.509 certificate
    public var certDERBase64: String?  // Base64-encoded peer X.509 DER certificate for biometric PEM verification
    public var lastKnownIP: String?
    public var controlPort: Int
    public var transferPort: Int
    public var pairedAt: Date
    public var lastSeenAt: Date

    public init(
        deviceId: String,
        name: String,
        model: String,
        certFingerprint: String,
        lastKnownIP: String?,
        controlPort: Int,
        transferPort: Int,
        pairedAt: Date,
        lastSeenAt: Date,
        certDERBase64: String? = nil
    ) {
        self.deviceId = deviceId
        self.name = name
        self.model = model
        self.certFingerprint = certFingerprint
        self.certDERBase64 = certDERBase64
        self.lastKnownIP = lastKnownIP
        self.controlPort = controlPort
        self.transferPort = transferPort
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
    }

    public var id: String { deviceId }
    public var deviceName: String { name }
    public var wsPort: Int { controlPort }
    public var filePort: Int { transferPort }
    public var pinnedCertSha256: String { certFingerprint }
    public var lastConnectedAt: Date { lastSeenAt }
}

private struct StoredLocalIdentityRecord: Codable {
    var deviceId: String
    var privateKeyRawBase64: String
    var certDERBase64: String
    var keychainPassword: String?
}

private protocol AppKeychainProvider {
    func openAppKeychain(password: String) -> SecKeychain?
}

/// Manages DroidLink's local TLS ECDSA P-256 identity, self-signed X.509 certificate,
/// and trusted Android device certificates with ad-hoc code-signing compatibility.
public final class DroidLinkKeychain: @unchecked Sendable {
    public static let shared = DroidLinkKeychain()

    private let identityLabel = "com.droidlink.macos.tls-identity.v2"
    private let defaultsTrustedKey = "com.droidlink.macos.trustedDevices.v121"
    private let lock = NSLock()
    private let storageDir: URL
    private let usesDefaultStorage: Bool

    private var cachedIdentity: (secIdentity: SecIdentity, certDER: Data, fingerprint: String)?
    public private(set) var lastIdentityError: String?

    public init(customStorageDirectory: URL? = nil) {
        if let customStorageDirectory {
            self.storageDir = customStorageDirectory
            self.usesDefaultStorage = false
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.storageDir = appSupport.appendingPathComponent("DroidLink", isDirectory: true)
            self.usesDefaultStorage = true
        }
        ensureProtectedDirectory()
    }

    private func ensureProtectedDirectory() {
        try? FileManager.default.createDirectory(
            at: storageDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    private var identityFileURL: URL { storageDir.appendingPathComponent("tls-identity-v1.json") }
    private var trustedDevicesFileURL: URL { storageDir.appendingPathComponent("trusted-devices-v1.json") }
    private var privateKeychainURL: URL { storageDir.appendingPathComponent("droidlink-tls.keychain-db") }

    // MARK: Persistent Device ID

    public var localDeviceId: String {
        lock.lock(); defer { lock.unlock() }
        return loadOrCreateIdentityRecordLocked().deviceId
    }

    // MARK: Trusted Android Devices (0600 Protected Store)

    public func loadTrustedDevices() -> [TrustedAndroidDevice] {
        lock.lock(); defer { lock.unlock() }
        return loadTrustedDevicesLocked()
    }

    private func loadTrustedDevicesLocked() -> [TrustedAndroidDevice] {
        if let raw = try? Data(contentsOf: trustedDevicesFileURL),
           let list = try? JSONDecoder().decode([TrustedAndroidDevice].self, from: raw) {
            return list.filter { Validation.isValidSHA256Hex($0.certFingerprint) && Validation.isSafeIdentifier($0.deviceId) }
        }
        if usesDefaultStorage,
           let backup = UserDefaults.standard.data(forKey: defaultsTrustedKey),
           let list = try? JSONDecoder().decode([TrustedAndroidDevice].self, from: backup) {
            let valid = list.filter { Validation.isValidSHA256Hex($0.certFingerprint) && Validation.isSafeIdentifier($0.deviceId) }
            if !valid.isEmpty {
                persistTrustedDevicesLocked(valid)
            }
            return valid
        }
        return []
    }

    /// `[FIX-2]` Invoked whenever trusted devices are saved, revoked, or reset so `DeviceTrustStore` stays in sync.
    public var onTrustStoreMutated: (@Sendable () -> Void)?

    /// Cleanly saves or overwrites a paired device record (updating old pinned certificates on re-pair or app reinstall).
    public func saveTrustedDevice(_ device: TrustedAndroidDevice) {
        lock.lock()
        var current = loadTrustedDevicesLocked()
        let existingMatch = current.first(where: {
            $0.deviceId == device.deviceId ||
            $0.certFingerprint.caseInsensitiveCompare(device.certFingerprint) == .orderedSame
        })
        let preservedCertDER = current.first(where: {
            $0.certFingerprint.caseInsensitiveCompare(device.certFingerprint) == .orderedSame &&
            !($0.certDERBase64?.isEmpty ?? true)
        })?.certDERBase64
        let preservedIP = existingMatch?.lastKnownIP
        current.removeAll { existing in
            existing.deviceId == device.deviceId ||
            existing.certFingerprint.caseInsensitiveCompare(device.certFingerprint) == .orderedSame ||
            (device.lastKnownIP != nil && existing.lastKnownIP == device.lastKnownIP &&
             existing.name.caseInsensitiveCompare(device.name) == .orderedSame)
        }
        var normalized = device
        normalized.certFingerprint = device.certFingerprint.uppercased()
        if normalized.certDERBase64?.isEmpty ?? true {
            normalized.certDERBase64 = preservedCertDER
        }
        if normalized.lastKnownIP == nil || normalized.lastKnownIP == "127.0.0.1" {
            normalized.lastKnownIP = preservedIP
        }
        current.insert(normalized, at: 0)
        persistTrustedDevicesLocked(current)
        let callback = onTrustStoreMutated
        lock.unlock()
        callback?()
    }

    public func updateLastSeen(deviceId: String, ip: String?, controlPort: Int?, transferPort: Int?) {
        lock.lock()
        var current = loadTrustedDevicesLocked()
        guard let idx = current.firstIndex(where: { $0.deviceId == deviceId }) else {
            lock.unlock()
            return
        }
        current[idx].lastSeenAt = Date()
        if let ip, Validation.isPrivateLANIPv4(ip) { current[idx].lastKnownIP = ip }
        if let controlPort, Validation.isValidPort(controlPort) { current[idx].controlPort = controlPort }
        if let transferPort, Validation.isValidPort(transferPort) { current[idx].transferPort = transferPort }
        persistTrustedDevicesLocked(current)
        let callback = onTrustStoreMutated
        lock.unlock()
        callback?()
    }

    public func revokeTrustedDevice(deviceId: String) {
        lock.lock()
        var current = loadTrustedDevicesLocked()
        current.removeAll { $0.deviceId == deviceId }
        persistTrustedDevicesLocked(current)
        let callback = onTrustStoreMutated
        lock.unlock()
        callback?()
    }

    /// Wipes all trusted device records cleanly for "Reset & Re-Pair".
    public func resetAllTrustedDevices() {
        lock.lock()
        try? FileManager.default.removeItem(at: trustedDevicesFileURL)
        if usesDefaultStorage {
            UserDefaults.standard.removeObject(forKey: defaultsTrustedKey)
        }
        let callback = onTrustStoreMutated
        lock.unlock()
        callback?()
    }

    /// Formats a base64-encoded X.509 DER certificate into standard 64-char-wrapped PEM text.
    public static func pemString(fromDERBase64 derBase64: String) -> String {
        let compact = derBase64
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard !compact.isEmpty, Data(base64Encoded: compact) != nil else { return "" }
        var lines: [String] = ["-----BEGIN CERTIFICATE-----"]
        var idx = compact.startIndex
        while idx < compact.endIndex {
            let next = compact.index(idx, offsetBy: 64, limitedBy: compact.endIndex) ?? compact.endIndex
            lines.append(String(compact[idx..<next]))
            idx = next
        }
        lines.append("-----END CERTIFICATE-----")
        return lines.joined(separator: "\n")
    }

    /// Extracts canonical base64 DER payload from a PEM certificate string.
    public static func derBase64(fromPEM pem: String) -> String? {
        let body = pem
            .replacingOccurrences(of: "-----BEGIN CERTIFICATE-----", with: "")
            .replacingOccurrences(of: "-----END CERTIFICATE-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard !body.isEmpty, Data(base64Encoded: body) != nil else { return nil }
        return body
    }

    /// `[FIX-2]` Projects current keychain trusted devices into `PairedDeviceRecord` snapshots for `DeviceTrustStore`.
    public func asPairedDeviceRecords() -> [PairedDeviceRecord] {
        loadTrustedDevices().map { dev in
            let pem = dev.certDERBase64.map { Self.pemString(fromDERBase64: $0) } ?? ""
            return PairedDeviceRecord(
                deviceId: dev.deviceId,
                deviceName: dev.name,
                deviceModel: dev.model,
                platform: "android",
                certFingerprint: dev.certFingerprint.lowercased(),
                certPem: pem,
                lastKnownIp: dev.lastKnownIP,
                wsPort: UInt16(clamping: dev.controlPort),
                filePort: UInt16(clamping: dev.transferPort),
                pairedAt: dev.pairedAt,
                lastConnectedAt: dev.lastSeenAt
            )
        }
    }

    /// `[FIX-2]` Replaces trusted devices from consolidated `DeviceTrustStore` records without triggering recursive mutation callbacks.
    public func syncTrustedDevices(from records: [PairedDeviceRecord]) {
        lock.lock()
        let existingById = Dictionary(uniqueKeysWithValues: loadTrustedDevicesLocked().map { ($0.deviceId, $0) })
        let mapped: [TrustedAndroidDevice] = records.compactMap { rec in
            let fp = rec.certFingerprint.uppercased()
            guard Validation.isValidSHA256Hex(fp), Validation.isSafeIdentifier(rec.deviceId) else { return nil }
            let derB64 = Self.derBase64(fromPEM: rec.certPem) ?? existingById[rec.deviceId]?.certDERBase64
            return TrustedAndroidDevice(
                deviceId: rec.deviceId,
                name: rec.deviceName,
                model: rec.deviceModel,
                certFingerprint: fp,
                lastKnownIP: rec.lastKnownIp,
                controlPort: Int(rec.wsPort),
                transferPort: Int(rec.filePort),
                pairedAt: rec.pairedAt,
                lastSeenAt: rec.lastConnectedAt ?? rec.pairedAt,
                certDERBase64: derB64
            )
        }
        persistTrustedDevicesLocked(mapped)
        lock.unlock()
    }

    public func isTrusted(fingerprint: String) -> TrustedAndroidDevice? {
        let target = DroidLinkCrypto.normalizeFingerprint(fingerprint)
        guard !target.isEmpty else { return nil }
        return loadTrustedDevices().first {
            DroidLinkCrypto.normalizeFingerprint($0.certFingerprint) == target
        }
    }

    public func trustedDevice(byId deviceId: String) -> TrustedAndroidDevice? {
        loadTrustedDevices().first { $0.deviceId == deviceId }
    }

    private func persistTrustedDevicesLocked(_ devices: [TrustedAndroidDevice]) {
        ensureProtectedDirectory()
        guard let encoded = try? JSONEncoder().encode(devices) else { return }
        writeProtectedFile(encoded, to: trustedDevicesFileURL)
        if usesDefaultStorage {
            UserDefaults.standard.set(encoded, forKey: defaultsTrustedKey)
        }
    }

    private func writeProtectedFile(_ data: Data, to url: URL) {
        ensureProtectedDirectory()
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: TLS ECDSA P-256 Identity + X.509 Certificate

    public func ensureIdentity() throws -> (secIdentity: SecIdentity, certDER: Data, fingerprint: String) {
        lock.lock(); defer { lock.unlock() }
        if let cachedIdentity { return cachedIdentity }

        let record = loadOrCreateIdentityRecordLocked()
        guard let keyRaw = Data(base64Encoded: record.privateKeyRawBase64),
              let p256Key = try? P256.Signing.PrivateKey(rawRepresentation: keyRaw),
              let certDER = Data(base64Encoded: record.certDERBase64) else {
            let regenerated = createFreshIdentityRecordLocked()
            return try materializeSecIdentityLocked(from: regenerated)
        }
        return try materializeSecIdentityLocked(from: (record, p256Key, certDER))
    }

    public static func sha256Fingerprint(ofDER der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined()
    }

    private func loadOrCreateIdentityRecordLocked() -> StoredLocalIdentityRecord {
        if let raw = try? Data(contentsOf: identityFileURL),
           let decoded = try? JSONDecoder().decode(StoredLocalIdentityRecord.self, from: raw),
           Validation.isSafeIdentifier(decoded.deviceId),
           let keyRaw = Data(base64Encoded: decoded.privateKeyRawBase64),
           (try? P256.Signing.PrivateKey(rawRepresentation: keyRaw)) != nil,
           let certDER = Data(base64Encoded: decoded.certDERBase64),
           SecCertificateCreateWithData(nil, certDER as CFData) != nil {
            return decoded
        }
        return createFreshIdentityRecordLocked().0
    }

    private func createFreshIdentityRecordLocked() -> (StoredLocalIdentityRecord, P256.Signing.PrivateKey, Data) {
        let freshId = UUID().uuidString.lowercased()
        let p256Key = P256.Signing.PrivateKey()
        let certDER = (try? X509SelfSignedBuilder.buildECDSAP256Certificate(
            privateKey: p256Key,
            commonName: "DroidLink-\(QuickShareReceiver.macName())"
        )) ?? Data()
        let kcPass = PairingQRCode.randomString(28, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")
        let record = StoredLocalIdentityRecord(
            deviceId: freshId,
            privateKeyRawBase64: p256Key.rawRepresentation.base64EncodedString(),
            certDERBase64: certDER.base64EncodedString(),
            keychainPassword: kcPass
        )
        if let encoded = try? JSONEncoder().encode(record) {
            writeProtectedFile(encoded, to: identityFileURL)
        }
        return (record, p256Key, certDER)
    }

    private func materializeSecIdentityLocked(
        from tuple: (StoredLocalIdentityRecord, P256.Signing.PrivateKey, Data)
    ) throws -> (secIdentity: SecIdentity, certDER: Data, fingerprint: String) {
        let (record, p256Key, certDER) = tuple
        let fingerprint = Self.sha256Fingerprint(ofDER: certDER)

        // Strategy 1: On macOS 15+, load PKCS#12 directly into RAM (kSecImportToMemoryOnly) — zero Keychain files or ACL prompts.
        if #available(macOS 15.0, *),
           let memIdentity = try? importViaPKCS12(privateKey: p256Key, certDER: certDER, password: record.keychainPassword ?? "droidlink-local-tls") {
            let result = (memIdentity, certDER, fingerprint)
            cachedIdentity = result
            lastIdentityError = nil
            return result
        }

        // Strategy 2: Direct Security.framework Keychain insertion (matches SubjectPublicKey SHA-1, no iOS-only kSecAttrAccessible).
        if let directIdentity = try? importDirectlyIntoKeychain(privateKey: p256Key, certDER: certDER, password: record.keychainPassword ?? "droidlink-local-tls") {
            let result = (directIdentity, certDER, fingerprint)
            cachedIdentity = result
            lastIdentityError = nil
            return result
        }

        // Strategy 3: PKCS#12 import via /usr/bin/openssl into an app-private Keychain (macOS 14 fallback).
        do {
            let p12Identity = try importViaPKCS12(privateKey: p256Key, certDER: certDER, password: record.keychainPassword ?? "droidlink-local-tls")
            let result = (p12Identity, certDER, fingerprint)
            cachedIdentity = result
            lastIdentityError = nil
            return result
        } catch {
            lastIdentityError = error.localizedDescription
            throw error
        }
    }

    private func importViaPKCS12(privateKey: P256.Signing.PrivateKey, certDER: Data, password: String) throws -> SecIdentity {
        let opensslURL = URL(fileURLWithPath: "/usr/bin/openssl")
        guard FileManager.default.isExecutableFile(atPath: opensslURL.path) else {
            throw NSError(domain: "DroidLinkKeychain", code: -20, userInfo: [NSLocalizedDescriptionKey: "openssl not available"])
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("droidlink-p12-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keyURL = tempDir.appendingPathComponent("key.pem")
        let certURL = tempDir.appendingPathComponent("cert.pem")
        let p12URL = tempDir.appendingPathComponent("identity.p12")

        let keyPEM = Data(privateKey.pemRepresentation.utf8)
        let certBase64Lines = certDER.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        let certPEM = Data("-----BEGIN CERTIFICATE-----\n\(certBase64Lines)\n-----END CERTIFICATE-----\n".utf8)

        try keyPEM.write(to: keyURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        try certPEM.write(to: certURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: certURL.path)

        let p12Pass = PairingQRCode.randomString(24, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")
        let proc = Process()
        proc.executableURL = opensslURL
        proc.arguments = [
            "pkcs12", "-export",
            "-inkey", keyURL.path,
            "-in", certURL.path,
            "-out", p12URL.path,
            "-passout", "pass:\(p12Pass)"
        ]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, let p12Data = try? Data(contentsOf: p12URL), !p12Data.isEmpty else {
            throw NSError(domain: "DroidLinkKeychain", code: -21, userInfo: [NSLocalizedDescriptionKey: "PKCS12 export failed"])
        }

        var options: [String: Any] = [kSecImportExportPassphrase as String: p12Pass]
        if #available(macOS 15.0, *) {
            options[kSecImportToMemoryOnly as String] = true
        } else if let appKC = (self as AppKeychainProvider).openAppKeychain(password: password) {
            options[kSecImportExportKeychain as String] = appKC
        }

        var items: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess,
              let array = items as? [[String: Any]],
              let first = array.first,
              let rawIdentity = first[kSecImportItemIdentity as String] else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return (rawIdentity as! SecIdentity)
    }

    private func importDirectlyIntoKeychain(privateKey: P256.Signing.PrivateKey, certDER: Data, password: String) throws -> SecIdentity {
        guard let secCert = SecCertificateCreateWithData(nil, certDER as CFData) else {
            throw NSError(domain: "DroidLinkKeychain", code: -10, userInfo: [NSLocalizedDescriptionKey: "Invalid X.509 DER certificate"])
        }

        let pubKeyBytes = privateKey.publicKey.x963Representation
        let pubKeySHA1 = Data(Insecure.SHA1.hash(data: pubKeyBytes))
        let appKC = (self as AppKeychainProvider).openAppKeychain(password: password)

        // Delete any stale entries from prior builds so ACLs match the current process.
        var delCert: [String: Any] = [kSecClass as String: kSecClassCertificate, kSecAttrLabel as String: identityLabel]
        var delKey1: [String: Any] = [kSecClass as String: kSecClassKey, kSecAttrLabel as String: identityLabel]
        var delKey2: [String: Any] = [kSecClass as String: kSecClassKey, kSecAttrApplicationLabel as String: pubKeySHA1]
        if let appKC {
            delCert[kSecUseKeychain as String] = appKC
            delKey1[kSecUseKeychain as String] = appKC
            delKey2[kSecUseKeychain as String] = appKC
        }
        SecItemDelete(delCert as CFDictionary)
        SecItemDelete(delKey1 as CFDictionary)
        SecItemDelete(delKey2 as CFDictionary)

        let keyAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 256,
        ]
        var error: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(privateKey.x963Representation as CFData, keyAttrs as CFDictionary, &error) else {
            throw error?.takeRetainedValue() as Error? ?? NSError(domain: "DroidLinkKeychain", code: -11)
        }

        var addKeyQuery: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: secKey,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrApplicationLabel as String: pubKeySHA1,
            kSecAttrApplicationTag as String: Data(identityLabel.utf8),
            kSecAttrLabel as String: identityLabel,
            kSecAttrIsPermanent as String: true,
        ]
        if let appKC { addKeyQuery[kSecUseKeychain as String] = appKC }
        let keyStatus = SecItemAdd(addKeyQuery as CFDictionary, nil)
        guard keyStatus == errSecSuccess || keyStatus == errSecDuplicateItem else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(keyStatus))
        }

        var addCertQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: secCert,
            kSecAttrLabel as String: identityLabel,
        ]
        if let appKC { addCertQuery[kSecUseKeychain as String] = appKC }
        let certStatus = SecItemAdd(addCertQuery as CFDictionary, nil)
        guard certStatus == errSecSuccess || certStatus == errSecDuplicateItem else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(certStatus))
        }

        var identity: SecIdentity?
        let idStatus = SecIdentityCreateWithCertificate(appKC, secCert, &identity)
        guard idStatus == errSecSuccess, let identity else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(idStatus))
        }
        return identity
    }
}

extension DroidLinkKeychain: AppKeychainProvider {
    @available(macOS, deprecated: 12.0)
    fileprivate func openAppKeychain(password: String) -> SecKeychain? {
        ensureProtectedDirectory()
        let path = privateKeychainURL.path
        var kc: SecKeychain?
        if FileManager.default.fileExists(atPath: path) {
            if SecKeychainOpen(path, &kc) == errSecSuccess, let kc {
                let unlockStatus = SecKeychainUnlock(kc, UInt32(password.utf8.count), password, true)
                if unlockStatus == errSecSuccess {
                    return kc
                }
            }
            try? FileManager.default.removeItem(at: privateKeychainURL)
        }
        if SecKeychainCreate(path, UInt32(password.utf8.count), password, false, nil, &kc) == errSecSuccess {
            return kc
        }
        return nil
    }
}

// MARK: - Standards-Compliant RFC 5280 X.509 v3 DER Self-Signed Certificate Builder (ECDSA P-256 + SHA-256)

enum X509SelfSignedBuilder {

    static func buildECDSAP256Certificate(privateKey: P256.Signing.PrivateKey, commonName: String) throws -> Data {
        var serialBytes = [UInt8](Data.random(16))
        serialBytes[0] &= 0x7F
        if serialBytes[0] == 0 { serialBytes[0] = 0x01 }

        let now = Date()
        let notBefore = now.addingTimeInterval(-3600)
        let notAfter = now.addingTimeInterval(10 * 365 * 24 * 3600) // 10 years

        // OID 1.2.840.10045.4.3.2 (ecdsa-with-SHA256)
        let ecdsaWithSHA256OID: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]
        // OID 1.2.840.10045.2.1 (ecPublicKey) + OID 1.2.840.10045.3.1.7 (prime256v1)
        let ecPublicKeyOID: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
        let prime256v1OID: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]
        // OID 2.5.4.3 (commonName)
        let commonNameOID: [UInt8] = [0x55, 0x04, 0x03]

        let sigAlg = derSequence(derOID(ecdsaWithSHA256OID))
        let safeCN = String(commonName.prefix(60)).filter { $0.isASCII && ($0.isLetter || $0.isNumber || " -_.".contains($0)) }
        let finalCN = safeCN.isEmpty ? "DroidLink-Mac" : safeCN
        let name = derSequence(
            derSet(
                derSequence(
                    derOID(commonNameOID) + derUTF8String(finalCN)
                )
            )
        )
        // RFC 5280 §4.1.2.5: dates prior to 2050 MUST use UTCTime (0x17)
        let validity = derSequence(derRFC5280Time(notBefore) + derRFC5280Time(notAfter))
        let pubKeyRaw = privateKey.publicKey.x963Representation
        let spki = derSequence(
            derSequence(derOID(ecPublicKeyOID) + derOID(prime256v1OID)) +
            derBitString(pubKeyRaw)
        )

        // X.509 v3 Extensions: SubjectKeyIdentifier + BasicConstraints (CA=false) + ExtendedKeyUsage (serverAuth + clientAuth)
        let subjectKeyIdOID: [UInt8] = [0x55, 0x1D, 0x0E]
        let basicConstraintsOID: [UInt8] = [0x55, 0x1D, 0x13]
        let extKeyUsageOID: [UInt8] = [0x55, 0x1D, 0x25]
        let serverAuthOID: [UInt8] = [0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01]
        let clientAuthOID: [UInt8] = [0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x02]

        let pubKeySHA1 = Data(Insecure.SHA1.hash(data: pubKeyRaw))
        let extensions = derExplicit(tag: 3, content: derSequence(
            derSequence(derOID(subjectKeyIdOID) + derOctetString(derOctetString(pubKeySHA1))) +
            derSequence(derOID(basicConstraintsOID) + derOctetString(derSequence(Data()))) +
            derSequence(derOID(extKeyUsageOID) + derOctetString(derSequence(derOID(serverAuthOID) + derOID(clientAuthOID))))
        ))

        let version = derExplicit(tag: 0, content: derInteger([0x02])) // v3 = 2
        let serial = derInteger(serialBytes)

        let tbsCertificate = derSequence(
            version + serial + sigAlg + name + validity + name + spki + extensions
        )

        let signature = try privateKey.signature(for: tbsCertificate)
        return derSequence(
            tbsCertificate + sigAlg + derBitString(signature.derRepresentation)
        )
    }

    private static func derLength(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var bytes: [UInt8] = []
        var n = count
        while n > 0 {
            bytes.insert(UInt8(n & 0xFF), at: 0)
            n >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    private static func derTag(_ tag: UInt8, _ content: Data) -> Data {
        Data([tag]) + derLength(content.count) + content
    }

    private static func derSequence(_ content: Data) -> Data { derTag(0x30, content) }
    private static func derSet(_ content: Data) -> Data { derTag(0x31, content) }
    private static func derOID(_ bytes: [UInt8]) -> Data { derTag(0x06, Data(bytes)) }
    private static func derOctetString(_ content: Data) -> Data { derTag(0x04, content) }
    private static func derUTF8String(_ text: String) -> Data { derTag(0x0C, Data(text.utf8)) }
    private static func derBitString(_ content: Data) -> Data { derTag(0x03, Data([0x00]) + content) }
    private static func derExplicit(tag: UInt8, content: Data) -> Data { derTag(0xA0 | tag, content) }

    private static func derInteger(_ bytes: [UInt8]) -> Data {
        var b = bytes
        if let first = b.first, (first & 0x80) != 0 { b.insert(0x00, at: 0) }
        return derTag(0x02, Data(b))
    }

    private static func derRFC5280Time(_ date: Date) -> Data {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let year = cal.component(.year, from: date)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        if year < 2050 {
            formatter.dateFormat = "yyMMddHHmmss'Z'"
            return derTag(0x17, Data(formatter.string(from: date).utf8))
        } else {
            formatter.dateFormat = "yyyyMMddHHmmss'Z'"
            return derTag(0x18, Data(formatter.string(from: date).utf8))
        }
    }
}
