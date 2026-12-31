import Foundation
import Testing
@testable @preconcurrency import DroidLink
@testable import DroidLinkCore

@Test func keychainPreservesLastKnownIPAndCertDERAcrossUSBReconnectAndRestart() {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("droidlink-reconnect-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fp = String(repeating: "AB", count: 32)
    let certDER = Data([0x30, 0x82, 0x01, 0x0A, 0x02, 0x01, 0x01]).base64EncodedString()

    let kc1 = DroidLinkKeychain(customStorageDirectory: tempDir)
    kc1.saveTrustedDevice(
        TrustedAndroidDevice(
            deviceId: "pixel-9-pro",
            name: "Pixel 9 Pro",
            model: "Pixel 9 Pro",
            certFingerprint: fp,
            lastKnownIP: "192.168.1.77",
            controlPort: Int(DroidLinkProtocol.defaultControlPort),
            transferPort: Int(DroidLinkProtocol.defaultTransferPort),
            pairedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastSeenAt: Date(timeIntervalSince1970: 1_700_000_100),
            certDERBase64: certDER
        )
    )

    // Simulate a USB reconnect update where IP is loopback/nil and certDERBase64 is omitted
    kc1.saveTrustedDevice(
        TrustedAndroidDevice(
            deviceId: "pixel-9-pro",
            name: "Pixel 9 Pro",
            model: "Pixel 9 Pro",
            certFingerprint: fp,
            lastKnownIP: "127.0.0.1",
            controlPort: Int(DroidLinkProtocol.defaultControlPort),
            transferPort: Int(DroidLinkProtocol.defaultTransferPort),
            pairedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastSeenAt: Date(timeIntervalSince1970: 1_700_000_500),
            certDERBase64: nil
        )
    )

    // Reload from disk (simulating app restart) and verify IP, fingerprint, and certDERBase64 survived
    let kc2 = DroidLinkKeychain(customStorageDirectory: tempDir)
    let reloaded = kc2.trustedDevice(byId: "pixel-9-pro")
    #expect(reloaded != nil)
    #expect(reloaded?.lastKnownIP == "192.168.1.77")
    #expect(reloaded?.certDERBase64 == certDER)
    #expect(kc2.isTrusted(fingerprint: fp) != nil)
}

@MainActor
@Test func deviceTrustStorePreservesCertPemLastKnownIpAndPairedAtOnReconnectUpsert() {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("droidlink-truststore-preserve-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = DeviceTrustStore(directory: tempDir)
    let originalDate = Date(timeIntervalSince1970: 1_700_000_000)
    let pem = "-----BEGIN CERTIFICATE-----\nMIIBAQ==\n-----END CERTIFICATE-----"
    let fp = String(repeating: "cd", count: 32)

    store.upsertPairedDevice(
        PairedDeviceRecord(
            deviceId: "pixel-9",
            deviceName: "Pixel 9",
            deviceModel: "Pixel 9",
            platform: "android",
            certFingerprint: fp,
            certPem: pem,
            lastKnownIp: "192.168.50.19",
            wsPort: DroidLinkPorts.wsPort,
            filePort: DroidLinkPorts.filePort,
            pairedAt: originalDate,
            lastConnectedAt: originalDate
        )
    )

    // Reconnect upsert over USB with empty certPem and loopback IP must preserve Wi-Fi IP, PEM, and pairedAt
    store.upsertPairedDevice(
        PairedDeviceRecord(
            deviceId: "pixel-9",
            deviceName: "Pixel 9",
            deviceModel: "Pixel 9",
            platform: "android",
            certFingerprint: fp,
            certPem: "",
            lastKnownIp: "127.0.0.1",
            wsPort: DroidLinkPorts.wsPort,
            filePort: DroidLinkPorts.filePort,
            pairedAt: Date(),
            lastConnectedAt: Date()
        )
    )

    let record = store.device(for: "pixel-9")
    #expect(record?.certPem == pem)
    #expect(record?.lastKnownIp == "192.168.50.19")
    #expect(record?.pairedAt == originalDate)
    #expect(store.verifyPinnedCertificate(deviceId: "pixel-9", presentedFingerprint: fp.uppercased()))
}

@MainActor
@Test func pairRevokeTriggersTrustResetWhileTransientDisconnectPreservesPinnedTrust() async {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("droidlink-session-revoke-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let kc = DroidLinkKeychain(customStorageDirectory: tempDir)
    let fp = String(repeating: "EF", count: 32)
    kc.saveTrustedDevice(
        TrustedAndroidDevice(
            deviceId: "android-peer-1",
            name: "Pixel",
            model: "Pixel 9",
            certFingerprint: fp,
            lastKnownIP: "192.168.1.99",
            controlPort: 47921,
            transferPort: 47922,
            pairedAt: Date(),
            lastSeenAt: Date()
        )
    )

    @MainActor final class MessageBox {
        var items: [String] = []
    }
    let session = DroidLinkSessionManager(keychain: kc)
    let trustResetMessages = MessageBox()
    session.callbacks.onTrustResetRequired = { msg in
        MainActor.assumeIsolated {
            trustResetMessages.items.append(msg)
        }
    }

    // Transient disconnect without pair_revoke must keep pinned trust intact
    session.disconnectActive()
    #expect(kc.isTrusted(fingerprint: fp) != nil)
    #expect(trustResetMessages.items.isEmpty)

    // Explicit pair_revoke must signal trust reset
    let revokeEnv = DroidLinkEnvelope(
        type: .pairRevoke,
        deviceId: "android-peer-1",
        payload: EmptyPayload()
    )
    let raw = try! JSONEncoder().encode(revokeEnv)
    session.dispatchAuthenticatedMessageForTesting(.pairRevoke, raw: raw)

    // Bounded wait for DispatchQueue.main callback delivery
    let deadline = Date().addingTimeInterval(2.0)
    while trustResetMessages.items.isEmpty && Date() < deadline {
        try? await Task.sleep(for: .milliseconds(25))
    }
    #expect(trustResetMessages.items.count == 1)
    #expect(trustResetMessages.items.first?.contains("Trust Reset") == true)

    // Explicit revokeAndDisconnect clears Keychain trust
    session.revokeAndDisconnect(deviceId: "android-peer-1")
    let revokeDeadline = Date().addingTimeInterval(2.0)
    while kc.trustedDevice(byId: "android-peer-1") != nil && Date() < revokeDeadline {
        try? await Task.sleep(for: .milliseconds(25))
    }
    #expect(kc.trustedDevice(byId: "android-peer-1") == nil)
}
