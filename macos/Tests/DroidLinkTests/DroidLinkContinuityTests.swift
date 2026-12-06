import CryptoKit
import Foundation
import Security
import Testing
@testable @preconcurrency import DroidLink

@Test func sasCodeIsDeterministicAndSymmetricBetweenMacAndAndroid() {
    let macFp = String(repeating: "A1", count: 32)
    let androidFp = String(repeating: "B2", count: 32)

    let fromMac = DroidLinkProtocol.sasCode(fingerprintA: macFp, fingerprintB: androidFp)
    let fromAndroid = DroidLinkProtocol.sasCode(fingerprintA: androidFp, fingerprintB: macFp)

    #expect(fromMac == fromAndroid)
    #expect(fromMac.count == 6)
    #expect(fromMac.allSatisfy { $0.isASCII && $0.isNumber })
}

@Test func qrPairingProofVerifiesTokenAndBindsBothCertificateFingerprints() {
    let macFp = String(repeating: "0F", count: 32)
    let androidFp = String(repeating: "E4", count: 32)
    let token = "SecretOneTimeToken2026XY"

    let validProof = DroidLinkProtocol.qrPairingProof(token: token, clientFingerprint: androidFp, serverFingerprint: macFp)
    let wrongTokenProof = DroidLinkProtocol.qrPairingProof(token: "WrongToken1234567890", clientFingerprint: androidFp, serverFingerprint: macFp)
    let mitmFpProof = DroidLinkProtocol.qrPairingProof(token: token, clientFingerprint: macFp, serverFingerprint: macFp)

    #expect(Validation.isValidSHA256Hex(validProof))
    #expect(validProof != wrongTokenProof)
    #expect(validProof != mitmFpProof)
}

@Test func droidLinkPairingURIRoundTripsAndRejectsUntrustedEndpoints() {
    let fp = String(repeating: "9C", count: 32)
    let original = DroidLinkPairingURI(
        deviceId: "mac-1234-abcd",
        deviceName: "MacBook Pro",
        ip: "192.168.1.42",
        controlPort: 47921,
        transferPort: 47922,
        certFingerprint: fp,
        token: "TokenAbcDef234567"
    )

    let parsed = DroidLinkPairingURI.parse(original.uriString)
    #expect(parsed == original)

    // Public IPv4 must be rejected
    #expect(DroidLinkPairingURI.parse("droidlink://pair?v=1&id=mac1&name=Mac&ip=8.8.8.8&port=47921&xfer=47922&fp=\(fp)&token=TokenAbcDef234567") == nil)
    // Short/malformed certificate fingerprint must be rejected
    #expect(DroidLinkPairingURI.parse("droidlink://pair?v=1&id=mac1&name=Mac&ip=192.168.1.42&port=47921&xfer=47922&fp=ABCD&token=TokenAbcDef234567") == nil)
}

@Test func selfSignedECDSAP256CertificateBuildsValidAppleSecCertificate() throws {
    let key = P256.Signing.PrivateKey()
    let der = try X509SelfSignedBuilder.buildECDSAP256Certificate(privateKey: key, commonName: "DroidLink-UnitTest")
    let cert = try #require(SecCertificateCreateWithData(nil, der as CFData))
    let extractedDER = SecCertificateCopyData(cert) as Data
    #expect(extractedDER == der)
    let fp = DroidLinkKeychain.sha256Fingerprint(ofDER: der)
    #expect(Validation.isValidSHA256Hex(fp))
}

@Test func keychainEnsuresPersistentSecIdentityInIsolatedStorage() throws {
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("droidlink-kc-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let kc1 = DroidLinkKeychain(customStorageDirectory: tempDir)
    let id1 = try kc1.ensureIdentity()
    #expect(Validation.isValidSHA256Hex(id1.fingerprint))

    var extractedCert: SecCertificate?
    #expect(SecIdentityCopyCertificate(id1.secIdentity, &extractedCert) == errSecSuccess)

    let kc2 = DroidLinkKeychain(customStorageDirectory: tempDir)
    let id2 = try kc2.ensureIdentity()
    #expect(id1.fingerprint == id2.fingerprint)
    #expect(kc1.localDeviceId == kc2.localDeviceId)
}

@Test func shareExtensionIPCSpoolRoundTripsCleanly() throws {
    let job = ShareExtensionIPC.QueuedShareJob(
        jobId: "unit-\(UUID().uuidString)",
        targetDeviceId: "moto-g82",
        filePaths: ["/Users/test/Downloads/sample.pdf"],
        sharedURL: "https://developer.apple.com",
        sharedText: nil,
        createdAt: Date()
    )
    try ShareExtensionIPC.enqueueJob(job)
    let drained = ShareExtensionIPC.drainQueuedJobs()
    #expect(drained.contains(where: { $0.jobId == job.jobId && $0.targetDeviceId == "moto-g82" }))
}
