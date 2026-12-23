// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import Foundation
import Security

/// Represents the local device's ECDSA P-256 mutual-TLS identity.
public struct DroidLinkIdentityMaterial: @unchecked Sendable {
    public let deviceId: String
    public let secIdentity: SecIdentity?
    public let certificateDER: Data
    public let certificatePEM: String
    public let sha256Fingerprint: String // 64-char lowercase hex

    public init(
        deviceId: String,
        secIdentity: SecIdentity?,
        certificateDER: Data,
        sha256Fingerprint: String
    ) {
        self.deviceId = deviceId
        self.secIdentity = secIdentity
        self.certificateDER = certificateDER
        let b64 = certificateDER.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        self.certificatePEM = "-----BEGIN CERTIFICATE-----\n\(b64)\n-----END CERTIFICATE-----\n"
        self.sha256Fingerprint = DroidLinkCrypto.normalizeFingerprint(sha256Fingerprint)
    }
}

/// Validates peer TLS leaf certificates against pinned X.509 SHA-256 fingerprints.
public enum CertificatePinValidator {
    public static func leafCertificateDER(from trust: SecTrust) -> Data? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            return nil
        }
        return SecCertificateCopyData(leaf) as Data
    }

    public static func leafFingerprint(from trust: SecTrust) -> String? {
        guard let der = leafCertificateDER(from: trust) else { return nil }
        return DroidLinkCrypto.sha256Hex(der, uppercase: false)
    }

    /// Strict constant-time SHA-256 certificate pin match.
    public static func verify(trust: SecTrust, expectedFingerprint: String) -> Bool {
        let normalizedExpected = DroidLinkCrypto.normalizeFingerprint(expectedFingerprint)
        guard DroidLinkValidation.isValidSHA256Hex(normalizedExpected),
              let actual = leafFingerprint(from: trust) else {
            return false
        }
        return DroidLinkCrypto.constantTimeEqual(Data(actual.utf8), Data(normalizedExpected.utf8))
    }

    /// Evaluates a pinned certificate or allows TOFU during an authenticated QR/PIN pairing exchange.
    public static func verify(
        secProtocolTrust trustRef: sec_trust_t,
        expectedFingerprint: String?,
        allowUnpinnedForPairing: Bool,
        onObservedFingerprint: ((String) -> Void)? = nil
    ) -> Bool {
        let secTrust = sec_trust_copy_ref(trustRef).takeRetainedValue()
        guard let actual = leafFingerprint(from: secTrust) else { return false }
        onObservedFingerprint?(actual)

        if let expectedFingerprint, !expectedFingerprint.isEmpty {
            let expected = DroidLinkCrypto.normalizeFingerprint(expectedFingerprint)
            guard DroidLinkValidation.isValidSHA256Hex(expected) else { return false }
            return DroidLinkCrypto.constantTimeEqual(Data(actual.utf8), Data(expected.utf8))
        }
        return allowUnpinnedForPairing
    }
}

private struct PersistedIdentityRecord: Codable {
    let deviceId: String
    let privateKeyRawBase64: String
    let certDERBase64: String
}

/// Cross-platform (iOS 16+ & macOS 14+) local mTLS ECDSA P-256 identity manager.
/// Generates a self-signed RFC 5280 v3 X.509 certificate and materializes a `SecIdentity` in the system Keychain.
public final class DroidLinkLocalIdentityManager: @unchecked Sendable {
    private let lock = NSLock()
    private let serviceIdentifier: String
    private let commonNamePrefix: String
    private let accessGroup: String?
    private let storageDirectory: URL
    private var cached: DroidLinkIdentityMaterial?

    public init(
        serviceIdentifier: String = "com.droidlink.shared.mtls.identity.v2",
        commonNamePrefix: String = "DroidLink",
        accessGroup: String? = nil,
        storageDirectory: URL? = nil
    ) {
        self.serviceIdentifier = serviceIdentifier
        self.commonNamePrefix = commonNamePrefix
        self.accessGroup = accessGroup
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageDirectory = appSupport.appendingPathComponent("DroidLinkIdentity", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.storageDirectory, withIntermediateDirectories: true)
    }

    private var fallbackRecordURL: URL {
        storageDirectory.appendingPathComponent("local-identity-v2.json")
    }

    public func ensureIdentity(deviceDisplayName: String) throws -> DroidLinkIdentityMaterial {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }

        let (record, privateKey, certDER) = try loadOrCreateRecordLocked(deviceDisplayName: deviceDisplayName)
        let fingerprint = DroidLinkCrypto.sha256Hex(certDER, uppercase: false)
        let secIdentity = materializeSecIdentity(privateKey: privateKey, certDER: certDER)
        let material = DroidLinkIdentityMaterial(
            deviceId: record.deviceId,
            secIdentity: secIdentity,
            certificateDER: certDER,
            sha256Fingerprint: fingerprint
        )
        self.cached = material
        return material
    }

    public func resetIdentity() {
        lock.lock()
        defer { lock.unlock() }
        cached = nil
        try? FileManager.default.removeItem(at: fallbackRecordURL)
        deleteKeychainRecord()
    }

    private func loadOrCreateRecordLocked(
        deviceDisplayName: String
    ) throws -> (PersistedIdentityRecord, P256.Signing.PrivateKey, Data) {
        if let existing = readPersistedRecord(),
           DroidLinkValidation.isSafeIdentifier(existing.deviceId),
           let keyData = Data(base64Encoded: existing.privateKeyRawBase64),
           let key = try? P256.Signing.PrivateKey(rawRepresentation: keyData),
           let der = Data(base64Encoded: existing.certDERBase64),
           SecCertificateCreateWithData(nil, der as CFData) != nil {
            return (existing, key, der)
        }

        let newId = UUID().uuidString.lowercased()
        let key = P256.Signing.PrivateKey()
        let cn = "\(commonNamePrefix)-\(deviceDisplayName)"
        let der = try DroidLinkX509Builder.buildECDSAP256Certificate(privateKey: key, commonName: cn)
        let record = PersistedIdentityRecord(
            deviceId: newId,
            privateKeyRawBase64: key.rawRepresentation.base64EncodedString(),
            certDERBase64: der.base64EncodedString()
        )
        writePersistedRecord(record)
        return (record, key, der)
    }

    private func readPersistedRecord() -> PersistedIdentityRecord? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceIdentifier,
            kSecAttrAccount as String: "identity-record",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data,
           let decoded = try? JSONDecoder().decode(PersistedIdentityRecord.self, from: data) {
            return decoded
        }
        if let fileData = try? Data(contentsOf: fallbackRecordURL),
           let decoded = try? JSONDecoder().decode(PersistedIdentityRecord.self, from: fileData) {
            return decoded
        }
        return nil
    }

    private func writePersistedRecord(_ record: PersistedIdentityRecord) {
        guard let encoded = try? JSONEncoder().encode(record) else { return }
        deleteKeychainRecord()
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceIdentifier,
            kSecAttrAccount as String: "identity-record",
            kSecValueData as String: encoded,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            try? encoded.write(to: fallbackRecordURL, options: .atomic)
            #if os(iOS)
            try? (fallbackRecordURL as NSURL).setResourceValue(
                URLFileProtection.completeUntilFirstUserAuthentication,
                forKey: .fileProtectionKey
            )
            #endif
        }
    }

    private func deleteKeychainRecord() {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceIdentifier,
            kSecAttrAccount as String: "identity-record"
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        SecItemDelete(query as CFDictionary)
    }

    /// Inserts the ECDSA P-256 private key and X.509 certificate into the Keychain and resolves a `SecIdentity`
    /// for `NWProtocolTLS` / `URLCredential` client authentication on both iOS 16+ and macOS 14+.
    private func materializeSecIdentity(privateKey: P256.Signing.PrivateKey, certDER: Data) -> SecIdentity? {
        guard let secCert = SecCertificateCreateWithData(nil, certDER as CFData) else { return nil }
        let label = "\(serviceIdentifier).secidentity"
        let pubKeyBytes = privateKey.publicKey.x963Representation
        let pubKeySHA1 = Data(Insecure.SHA1.hash(data: pubKeyBytes))

        var delKey: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationLabel as String: pubKeySHA1
        ]
        var delCert: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: label
        ]
        if let accessGroup {
            delKey[kSecAttrAccessGroup as String] = accessGroup
            delCert[kSecAttrAccessGroup as String] = accessGroup
        }
        SecItemDelete(delKey as CFDictionary)
        SecItemDelete(delCert as CFDictionary)

        let keyAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 256
        ]
        var cfError: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(privateKey.x963Representation as CFData, keyAttrs as CFDictionary, &cfError) else {
            return nil
        }

        var addKey: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: secKey,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrApplicationLabel as String: pubKeySHA1,
            kSecAttrApplicationTag as String: Data(label.utf8),
            kSecAttrLabel as String: label,
            kSecAttrIsPermanent as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var addCert: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: secCert,
            kSecAttrLabel as String: label,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        if let accessGroup {
            addKey[kSecAttrAccessGroup as String] = accessGroup
            addCert[kSecAttrAccessGroup as String] = accessGroup
        }

        _ = SecItemAdd(addKey as CFDictionary, nil)
        _ = SecItemAdd(addCert as CFDictionary, nil)

        var identityQuery: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: label,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if let accessGroup { identityQuery[kSecAttrAccessGroup as String] = accessGroup }
        var ref: CFTypeRef?
        let status = SecItemCopyMatching(identityQuery as CFDictionary, &ref)
        guard status == errSecSuccess, let ref else { return nil }
        return (ref as! SecIdentity)
    }
}

// MARK: - Standards-Compliant RFC 5280 X.509 v3 DER Self-Signed Certificate Builder

public enum DroidLinkX509Builder {
    public static func buildECDSAP256Certificate(privateKey: P256.Signing.PrivateKey, commonName: String) throws -> Data {
        var serialBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, serialBytes.count, &serialBytes)
        serialBytes[0] &= 0x7F
        if serialBytes[0] == 0 { serialBytes[0] = 0x01 }

        let now = Date()
        let notBefore = now.addingTimeInterval(-3600)
        let notAfter = now.addingTimeInterval(10 * 365 * 24 * 3600)

        let ecdsaWithSHA256OID: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]
        let ecPublicKeyOID: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
        let prime256v1OID: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]
        let commonNameOID: [UInt8] = [0x55, 0x04, 0x03]

        let sigAlg = derSequence(derOID(ecdsaWithSHA256OID))
        let safeCN = String(commonName.prefix(60)).filter { $0.isASCII && ($0.isLetter || $0.isNumber || " -_.".contains($0)) }
        let finalCN = safeCN.isEmpty ? "DroidLink-Peer" : safeCN
        let name = derSequence(derSet(derSequence(derOID(commonNameOID) + derUTF8String(finalCN))))
        let validity = derSequence(derRFC5280Time(notBefore) + derRFC5280Time(notAfter))
        let pubKeyRaw = privateKey.publicKey.x963Representation
        let spki = derSequence(derSequence(derOID(ecPublicKeyOID) + derOID(prime256v1OID)) + derBitString(pubKeyRaw))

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

        let version = derExplicit(tag: 0, content: derInteger([0x02]))
        let serial = derInteger(serialBytes)
        let tbsCertificate = derSequence(version + serial + sigAlg + name + validity + name + spki + extensions)
        let signature = try privateKey.signature(for: tbsCertificate)
        return derSequence(tbsCertificate + sigAlg + derBitString(signature.derRepresentation))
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

    private static func derTag(_ tag: UInt8, _ content: Data) -> Data { Data([tag]) + derLength(content.count) + content }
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
