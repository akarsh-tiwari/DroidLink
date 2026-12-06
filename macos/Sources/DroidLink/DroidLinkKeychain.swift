import CryptoKit
import Foundation
import Security

/// Represents a paired & trusted Android device stored in macOS Keychain.
struct TrustedAndroidDevice: Codable, Equatable, Identifiable {
    var deviceId: String
    var name: String
    var model: String
    var certFingerprint: String // 64-char uppercase SHA-256 of DER X.509 certificate
    var lastKnownIP: String?
    var controlPort: Int
    var transferPort: Int
    var pairedAt: Date
    var lastSeenAt: Date

    var id: String { deviceId }
}

/// Manages DroidLink's local TLS ECDSA P-256 identity, self-signed X.509 certificate,
/// and trusted Android device certificates inside macOS Keychain.
final class DroidLinkKeychain: @unchecked Sendable {
    static let shared = DroidLinkKeychain()

    private let servicePrefix = "com.droidlink.macos"
    private let identityLabel = "com.droidlink.macos.tls-identity.v1"
    private let lock = NSLock()

    private var cachedIdentity: (secIdentity: SecIdentity, certDER: Data, fingerprint: String)?

    private init() {}

    // MARK: Persistent Device ID

    var localDeviceId: String {
        lock.lock(); defer { lock.unlock() }
        if let existing = readPassword(account: "local-device-id"),
           let id = String(data: existing, encoding: .utf8),
           Validation.isSafeIdentifier(id) {
            return id
        }
        let fresh = UUID().uuidString.lowercased()
        writePassword(Data(fresh.utf8), account: "local-device-id")
        return fresh
    }

    // MARK: Trusted Android Devices (Keychain-backed)

    func loadTrustedDevices() -> [TrustedAndroidDevice] {
        lock.lock(); defer { lock.unlock() }
        guard let raw = readPassword(account: "trusted-devices.json"),
              let list = try? JSONDecoder().decode([TrustedAndroidDevice].self, from: raw) else {
            return []
        }
        return list.filter { Validation.isValidSHA256Hex($0.certFingerprint) && Validation.isSafeIdentifier($0.deviceId) }
    }

    func saveTrustedDevice(_ device: TrustedAndroidDevice) {
        var current = loadTrustedDevices()
        current.removeAll { $0.deviceId == device.deviceId || $0.certFingerprint.caseInsensitiveCompare(device.certFingerprint) == .orderedSame }
        current.insert(device, at: 0)
        persistTrustedDevices(current)
    }

    func updateLastSeen(deviceId: String, ip: String?, controlPort: Int?, transferPort: Int?) {
        var current = loadTrustedDevices()
        guard let idx = current.firstIndex(where: { $0.deviceId == deviceId }) else { return }
        current[idx].lastSeenAt = Date()
        if let ip, Validation.isPrivateLANIPv4(ip) { current[idx].lastKnownIP = ip }
        if let controlPort, Validation.isValidPort(controlPort) { current[idx].controlPort = controlPort }
        if let transferPort, Validation.isValidPort(transferPort) { current[idx].transferPort = transferPort }
        persistTrustedDevices(current)
    }

    func revokeTrustedDevice(deviceId: String) {
        var current = loadTrustedDevices()
        current.removeAll { $0.deviceId == deviceId }
        persistTrustedDevices(current)
    }

    func isTrusted(fingerprint: String) -> TrustedAndroidDevice? {
        let target = fingerprint.uppercased()
        return loadTrustedDevices().first { $0.certFingerprint.uppercased() == target }
    }

    private func persistTrustedDevices(_ devices: [TrustedAndroidDevice]) {
        lock.lock(); defer { lock.unlock() }
        if let encoded = try? JSONEncoder().encode(devices) {
            writePassword(encoded, account: "trusted-devices.json")
        }
    }

    // MARK: TLS ECDSA P-256 Identity + X.509 Certificate in Keychain

    func ensureIdentity() throws -> (secIdentity: SecIdentity, certDER: Data, fingerprint: String) {
        lock.lock(); defer { lock.unlock() }
        if let cachedIdentity { return cachedIdentity }

        if let loaded = loadExistingIdentityFromKeychain() {
            cachedIdentity = loaded
            return loaded
        }

        let created = try generateAndStoreIdentity()
        cachedIdentity = created
        return created
    }

    static func sha256Fingerprint(ofDER der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined()
    }

    private func loadExistingIdentityFromKeychain() -> (SecIdentity, Data, String)? {
        let certQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: identityLabel,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(certQuery as CFDictionary, &item) == errSecSuccess,
              let certRef = item else { return nil }
        let cert = certRef as! SecCertificate
        var identity: SecIdentity?
        guard SecIdentityCreateWithCertificate(nil, cert, &identity) == errSecSuccess,
              let identity else { return nil }
        let der = SecCertificateCopyData(cert) as Data
        return (identity, der, Self.sha256Fingerprint(ofDER: der))
    }

    private func generateAndStoreIdentity() throws -> (SecIdentity, Data, String) {
        // Clean any stale items with our label first.
        SecItemDelete([kSecClass as String: kSecClassCertificate, kSecAttrLabel as String: identityLabel] as CFDictionary)
        SecItemDelete([kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: Data(identityLabel.utf8)] as CFDictionary)

        let p256Key = P256.Signing.PrivateKey()
        let certDER = try X509SelfSignedBuilder.buildECDSAP256Certificate(
            privateKey: p256Key,
            commonName: "DroidLink-\(QuickShareReceiver.macName())"
        )

        guard let secCert = SecCertificateCreateWithData(nil, certDER as CFData) else {
            throw NSError(domain: "DroidLinkKeychain", code: -10, userInfo: [NSLocalizedDescriptionKey: "Failed to parse generated X.509 DER certificate"])
        }

        // ANSI X9.63 representation: 0x04 || X (32B) || Y (32B) || K (32B)
        let x963 = p256Key.x963Representation
        let keyAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 256,
        ]
        var error: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(x963 as CFData, keyAttrs as CFDictionary, &error) else {
            throw error?.takeRetainedValue() as Error? ?? NSError(domain: "DroidLinkKeychain", code: -11)
        }

        // Add private key & certificate to user's login Keychain so SecIdentityCreateWithCertificate pairs them.
        let addKeyQuery: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: secKey,
            kSecAttrApplicationTag as String: Data(identityLabel.utf8),
            kSecAttrLabel as String: identityLabel,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let keyStatus = SecItemAdd(addKeyQuery as CFDictionary, nil)
        guard keyStatus == errSecSuccess || keyStatus == errSecDuplicateItem else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(keyStatus))
        }

        let addCertQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: secCert,
            kSecAttrLabel as String: identityLabel,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let certStatus = SecItemAdd(addCertQuery as CFDictionary, nil)
        guard certStatus == errSecSuccess || certStatus == errSecDuplicateItem else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(certStatus))
        }

        var identity: SecIdentity?
        let idStatus = SecIdentityCreateWithCertificate(nil, secCert, &identity)
        guard idStatus == errSecSuccess, let identity else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(idStatus))
        }

        return (identity, certDER, Self.sha256Fingerprint(ofDER: certDER))
    }

    // MARK: Generic Password Helpers

    private func readPassword(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: servicePrefix,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    private func writePassword(_ data: Data, account: String) {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: servicePrefix,
            kSecAttrAccount as String: account,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if SecItemUpdate(match as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var insert = match
            insert.merge(attrs) { _, new in new }
            SecItemAdd(insert as CFDictionary, nil)
        }
    }
}

// MARK: - Minimal Standards-Compliant X.509 v3 DER Self-Signed Certificate Builder (ECDSA P-256 + SHA-256)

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
        let safeCN = String(commonName.prefix(60))
        let name = derSequence(
            derSet(
                derSequence(
                    derOID(commonNameOID) + derUTF8String(safeCN)
                )
            )
        )
        let validity = derSequence(derGeneralizedTime(notBefore) + derGeneralizedTime(notAfter))
        let spki = derSequence(
            derSequence(derOID(ecPublicKeyOID) + derOID(prime256v1OID)) +
            derBitString(privateKey.publicKey.x963Representation)
        )

        // X.509 v3 Extensions: BasicConstraints (CA=false) + ExtendedKeyUsage (serverAuth + clientAuth)
        let basicConstraintsOID: [UInt8] = [0x55, 0x1D, 0x13]
        let extKeyUsageOID: [UInt8] = [0x55, 0x1D, 0x25]
        let serverAuthOID: [UInt8] = [0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01]
        let clientAuthOID: [UInt8] = [0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x02]

        let extensions = derExplicit(tag: 3, content: derSequence(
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

    private static func derGeneralizedTime(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        return derTag(0x18, Data(formatter.string(from: date).utf8))
    }
}
