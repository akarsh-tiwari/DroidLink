// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import DroidLinkCore
import Foundation
import Testing
@testable @preconcurrency import DroidLink

private final class Batch10CapturingRouter: DroidLinkTransportRouter, @unchecked Sendable {
    let localDeviceId: String = "mac-batch10-test"
    private let lock = NSLock()
    private var frames: [(type: MessageType, rawPayload: Data, targetDeviceId: String?)] = []

    func send<P: Codable & Sendable>(
        type: MessageType,
        payload: P,
        toDeviceId targetDeviceId: String?
    ) async throws {
        let data = try ProtocolCodec.encoder.encode(payload)
        lock.lock()
        frames.append((type: type, rawPayload: data, targetDeviceId: targetDeviceId))
        lock.unlock()
    }

    func snapshot() -> [(type: MessageType, rawPayload: Data, targetDeviceId: String?)] {
        lock.lock()
        defer { lock.unlock() }
        return frames
    }
}

@Suite("Batch 10A macOS Control-Plane Routing, Cert PEM, AV/Input & Protocol V2 Fixes")
struct Batch10MacOSControlPlaneTests {

    // MARK: - 1. Biometric Cert PEM Persistence

    @Test("DroidLinkKeychain.asPairedDeviceRecords preserves PEM from certDERBase64 for BiometricAuthCrypto")
    func keychainPersistsCertDERBase64AndExportsValidPEM() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidLinkBatch10A-Keychain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keychain = DroidLinkKeychain(customStorageDirectory: tempDir)
        let privateKey = P256.Signing.PrivateKey()
        let certDER = try X509SelfSignedBuilder.buildECDSAP256Certificate(
            privateKey: privateKey,
            commonName: "Android-Batch10-Peer"
        )
        let fingerprint = SHA256.hash(data: certDER).map { String(format: "%02X", $0) }.joined()
        let derBase64 = certDER.base64EncodedString()

        let now = Date()
        let device = TrustedAndroidDevice(
            deviceId: "android-peer-cert-1",
            name: "Pixel 9 Pro",
            model: "Pixel 9 Pro",
            certFingerprint: fingerprint,
            lastKnownIP: "192.168.1.55",
            controlPort: Int(DroidLinkPorts.wsPort),
            transferPort: Int(DroidLinkPorts.filePort),
            pairedAt: now,
            lastSeenAt: now,
            certDERBase64: derBase64
        )
        keychain.saveTrustedDevice(device)

        // Updating device metadata without certDERBase64 must preserve the previously stored DER.
        let updatedWithoutCert = TrustedAndroidDevice(
            deviceId: "android-peer-cert-1",
            name: "Pixel 9 Pro Updated",
            model: "Pixel 9 Pro",
            certFingerprint: fingerprint,
            lastKnownIP: "192.168.1.56",
            controlPort: Int(DroidLinkPorts.wsPort),
            transferPort: Int(DroidLinkPorts.filePort),
            pairedAt: now,
            lastSeenAt: now,
            certDERBase64: nil
        )
        keychain.saveTrustedDevice(updatedWithoutCert)

        let records = keychain.asPairedDeviceRecords()
        let record = try #require(records.first(where: { $0.deviceId == "android-peer-cert-1" }))
        #expect(record.certPem.contains("-----BEGIN CERTIFICATE-----"))
        #expect(record.certPem.contains("-----END CERTIFICATE-----"))

        let parsedDER = BiometricAuthCrypto.parseCertificateDER(fromPEM: record.certPem)
        #expect(parsedDER == certDER)
    }

    // MARK: - 2. Universal Control Arranged Edge Sync

    @Test("UniversalControlManager.handle syncs arrangedEdge from incoming uc_state envelopes")
    @MainActor
    func universalControlSyncsArrangedEdgeFromUcState() async throws {
        let manager = UniversalControlManager(router: nil, arrangedEdge: .right)
        #expect(manager.arrangedEdge == .right)

        for edge in [DisplayArrangementEdge.left, DisplayArrangementEdge.bottom, DisplayArrangementEdge.top] {
            let wire = WireEnvelope(
                deviceId: "android-tablet-1",
                type: .ucState,
                payload: UcStatePayload(
                    sessionId: "uc-sess-1",
                    active: true,
                    focusedDeviceId: "android-tablet-1",
                    arrangedEdge: edge
                )
            )
            let rawEnvelope = try ProtocolCodec.decoder.decode(
                RawWireEnvelope.self,
                from: try ProtocolCodec.encoder.encode(wire)
            )
            await manager.handle(envelope: rawEnvelope)
            #expect(manager.arrangedEdge == edge)
        }
    }

    // MARK: - 3. DroidLinkSessionManager V2 Envelope Forwarding

    @Test("DroidLinkSessionManager forwards pair_revoke, battery_status, and V2 notification frames to onV2Envelope")
    @MainActor
    func sessionManagerForwardsCriticalEventsToV2Envelope() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidLinkBatch10A-Session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keychain = DroidLinkKeychain(customStorageDirectory: tempDir)
        let session = DroidLinkSessionManager(keychain: keychain)

        var forwardedTypes: [MessageType] = []
        session.callbacks.onV2Envelope = { raw in
            if let env = try? ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: raw) {
                forwardedTypes.append(env.type)
            }
        }

        let revokeWire = try ProtocolCodec.encoder.encode(
            WireEnvelope(
                deviceId: "android-peer-1",
                type: .pairRevoke,
                payload: PairRevokePayload(reason: "Revoked in test")
            )
        )
        let batteryWire = try ProtocolCodec.encoder.encode(
            WireEnvelope(
                deviceId: "android-peer-1",
                type: .batteryStatus,
                payload: BatteryStatusPayload(levelPercent: 82, isCharging: true)
            )
        )
        let notifPostWire = try ProtocolCodec.encoder.encode(
            WireEnvelope(
                deviceId: "android-peer-1",
                type: .notificationPost,
                payload: NotificationPostPayload(
                    key: "0|com.example.chat|42|null|1000",
                    packageName: "com.example.chat",
                    appName: "Chat",
                    title: "Alice",
                    text: "Hello from V2",
                    timestamp: 1_700_000_000_000
                )
            )
        )
        let notifDismissWire = try ProtocolCodec.encoder.encode(
            WireEnvelope(
                deviceId: "android-peer-1",
                type: .notificationDismiss,
                payload: NotificationDismissPayload(key: "0|com.example.chat|42|null|1000")
            )
        )

        session.dispatchAuthenticatedMessageForTesting(.pairRevoke, raw: revokeWire)
        session.dispatchAuthenticatedMessageForTesting(.batteryStatus, raw: batteryWire)
        session.dispatchAuthenticatedMessageForTesting(.notificationPost, raw: notifPostWire)
        session.dispatchAuthenticatedMessageForTesting(.notificationDismiss, raw: notifDismissWire)

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { cont.resume() }
        }

        #expect(forwardedTypes.contains(.pairRevoke))
        #expect(forwardedTypes.contains(.batteryStatus))
        #expect(forwardedTypes.contains(.notificationPost))
        #expect(forwardedTypes.contains(.notificationDismiss))
    }

    // MARK: - 4. VirtualAvBridge Non-Optimistic State & Local Host Provider

    @Test("VirtualAvBridge.startStream waits for peer before setting isStreaming and uses localHostForPeerProvider")
    @MainActor
    func virtualAvBridgeDoesNotFlipStreamingOptimisticallyAndUsesHostProvider() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidLinkBatch10A-AV-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let router = Batch10CapturingRouter()
        let keychain = DroidLinkKeychain(customStorageDirectory: tempDir)
        let bridge = VirtualAvBridge(router: router, keychain: keychain)
        defer { bridge.stopStream() }

        bridge.localHostForPeerProvider = { "192.168.50.10" }
        bridge.startStream(deviceId: "android-cam-1", video: true, audio: false)

        #expect(bridge.isStreaming == false)
        #expect(bridge.isConnecting == true)
        #expect(bridge.lastOfferLocalHost == "192.168.50.10")

        // Wait for the signaling Task to flush into the capturing router (CI runners can take >50ms under parallel load).
        var frames = router.snapshot()
        for _ in 0..<100 where !frames.contains(where: { $0.type == .avStreamOffer }) {
            try await Task.sleep(nanoseconds: 20_000_000)
            frames = router.snapshot()
        }

        let offerFrame = try #require(frames.first(where: { $0.type == .avStreamOffer }))
        let offerPayload = try ProtocolCodec.decoder.decode(AvStreamSdpPayload.self, from: offerFrame.rawPayload)
        #expect(offerPayload.sdp.contains("c=IN IP4 192.168.50.10"))
    }

    // MARK: - 5. ClipboardHistoryModule Concealed Pasteboard Suppression & Connection-Gated Polling

    @Test("ClipboardHistoryModule suppresses concealed pasteboards and only polls while connected")
    @MainActor
    func clipboardHistorySuppressesConcealedAndGatesPollingOnConnection() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidLinkBatch10A-Clip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let module = ClipboardHistoryModule(router: nil, directory: tempDir)
        defer { module.stopMonitoring() }

        #expect(module.shouldSuppressPasteboard(typeNames: ["org.nspasteboard.ConcealedType"]) == true)
        #expect(module.shouldSuppressPasteboard(typeNames: ["com.agilebits.onepassword"]) == true)
        #expect(module.shouldSuppressPasteboard(typeNames: ["public.utf8-plain-text"], frontmostBundleId: "com.1password.1password") == true)
        #expect(module.shouldSuppressPasteboard(typeNames: ["public.utf8-plain-text"], frontmostBundleId: "com.apple.Notes") == false)

        // Disconnected: startMonitoring() must NOT start polling.
        module.isConnected = false
        module.startMonitoring()
        #expect(module.isPollingActive == false)

        // Connected: startMonitoring() activates polling; disconnecting immediately stops it.
        module.isConnected = true
        module.startMonitoring()
        #expect(module.isPollingActive == true)

        module.isConnected = false
        #expect(module.isPollingActive == false)
    }

    // MARK: - 6. SessionV2TransportRouter Throws When Disconnected

    @Test("SessionV2TransportRouter.send throws when DroidLinkSessionManager has no active connection")
    func sessionV2TransportRouterThrowsWhenDisconnected() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidLinkBatch10A-Router-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keychain = DroidLinkKeychain(customStorageDirectory: tempDir)
        let session = DroidLinkSessionManager(keychain: keychain)
        let router = SessionV2TransportRouter(localDeviceId: "mac-local-1", sessionManager: session)

        var didThrow = false
        do {
            try await router.send(
                type: .pairRevoke,
                payload: PairRevokePayload(reason: "Disconnected test"),
                toDeviceId: "android-peer-1"
            )
        } catch {
            didThrow = true
        }
        #expect(didThrow == true)
    }

    // MARK: - 7. Validation.isPrivateLANIPv4 Invariant Check

    @Test("Validation.isPrivateLANIPv4 rejects CGNAT 100.64.0.5 and accepts RFC1918 LAN IPv4")
    func validationPrivateLanRejectsCgnat() {
        #expect(Validation.isPrivateLANIPv4("100.64.0.5") == false)
        #expect(Validation.isPrivateLANIPv4("192.168.1.10") == true)
        #expect(Validation.isPrivateLANIPv4("10.0.0.42") == true)
    }

    // MARK: - 8. Protocol V2 Decode Resilience (Android Field Aliases & Optional Defaults)

    @Test("Protocol V2 payloads decode Android field aliases for AV telemetry, proximity handoff, and chunked transfer offer")
    func protocolV2DecodesAndroidAliasesAndOptionalDefaults() throws {
        let avStartJson = """
        {
          "sessionId": "av-1",
          "resolutionPreset": "1080p",
          "video": true,
          "audio": false
        }
        """
        let avStart = try ProtocolCodec.decoder.decode(AvStreamStartPayload.self, from: Data(avStartJson.utf8))
        #expect(avStart.sessionId == "av-1")
        #expect(avStart.resolutionPreset == "1080p")
        #expect(avStart.width == 1280)
        #expect(avStart.fps == 30)

        let telemetryJson = """
        {
          "sessionId": "av-1",
          "actualFps": 59.5,
          "bitrateKbps": 4200
        }
        """
        let telemetry = try ProtocolCodec.decoder.decode(AvStreamTelemetryPayload.self, from: Data(telemetryJson.utf8))
        #expect(telemetry.fps == 59.5)
        #expect(telemetry.bitrateKbps == 4200)
        #expect(telemetry.codecName == "h264")

        let handoffJson = """
        {
          "handoffId": "hf-10",
          "payloadKind": "file",
          "previewTitle": "Vacation.jpg"
        }
        """
        let handoff = try ProtocolCodec.decoder.decode(ProximityHandoffIntentPayload.self, from: Data(handoffJson.utf8))
        #expect(handoff.summaryTitle == "Vacation.jpg")
        #expect(handoff.totalBytes == 0)

        let offerJson = """
        {
          "transferId": "xfer-10",
          "fileName": "archive.zip",
          "totalBytes": 4096,
          "fileSha256": "abcd",
          "transferPort": 47926
        }
        """
        let offer = try ProtocolCodec.decoder.decode(ChunkedTransferOfferPayload.self, from: Data(offerJson.utf8))
        #expect(offer.transferId == "xfer-10")
        #expect(offer.dataPort == 47926)
        #expect(offer.sessionSecret == nil)
        #expect(offer.chunkSizeBytes == 1_048_576)
    }

    // MARK: - 9. Privacy Shield & Clipboard Remote Sensitive App Suppression Parity

    @Test("ClipboardHistoryModule suppresses incoming clipboard_push from excluded Android password managers")
    @MainActor
    func clipboardHistorySuppressesExcludedAndroidPackagePush() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidLinkBatch10A-ClipShield-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "droidlink.test.batch10.privacy.\(UUID().uuidString)"
        let suite = try #require(UserDefaults(suiteName: suiteName))
        defer { suite.removePersistentDomain(forName: suiteName) }

        let shield = PrivacyShieldManager(
            router: nil,
            defaults: suite,
            auditLogURL: tempDir.appendingPathComponent("audit.json")
        )
        #expect(shield.isAndroidPackageExcluded("com.onepassword.android") == true)
        #expect(shield.isAndroidPackageExcluded("com.x8bit.bitwarden") == true)
        #expect(shield.isAndroidPackageExcluded("com.example.notes") == false)

        let clip = ClipboardHistoryModule(router: nil, directory: tempDir)
        clip.privacyShield = shield
        clip.autoSyncEnabled = false

        let blockedPush = try ProtocolCodec.decoder.decode(
            RawWireEnvelope.self,
            from: try ProtocolCodec.encoder.encode(
                WireEnvelope(
                    deviceId: "android-peer-1",
                    type: .clipboardPush,
                    payload: ClipboardPushPayload(
                        mimeType: "text/plain",
                        text: "super-secret-password",
                        sourceApp: "com.onepassword.android"
                    )
                )
            )
        )
        await clip.handle(envelope: blockedPush)
        #expect(clip.history.isEmpty)
        #expect(shield.auditEntries.contains(where: { $0.category == "clipboard_privacy" }))

        let allowedPush = try ProtocolCodec.decoder.decode(
            RawWireEnvelope.self,
            from: try ProtocolCodec.encoder.encode(
                WireEnvelope(
                    deviceId: "android-peer-1",
                    type: .clipboardPush,
                    payload: ClipboardPushPayload(
                        mimeType: "text/plain",
                        text: "hello-from-notes",
                        sourceApp: "com.example.notes"
                    )
                )
            )
        )
        await clip.handle(envelope: allowedPush)
        #expect(clip.history.count == 1)
        #expect(clip.history.first?.text == "hello-from-notes")
    }

    // MARK: - 10. MediaAndRemoteModule Accessibility Permission Guard

    @Test("MediaAndRemoteModule surfaces accessibility warning instead of flipping presentationActive when AX is denied")
    @MainActor
    func mediaAndRemoteSurfacesAccessibilityWarningWhenDenied() async throws {
        let router = Batch10CapturingRouter()
        let module = MediaAndRemoteModule(router: router)
        module.accessibilityChecker = { false }

        let env = try ProtocolCodec.decoder.decode(
            RawWireEnvelope.self,
            from: try ProtocolCodec.encoder.encode(
                WireEnvelope(
                    deviceId: "android-peer-1",
                    type: .presentationCommand,
                    payload: PresentationCommandPayload(action: "next_slide")
                )
            )
        )
        await module.handle(envelope: env)

        #expect(module.presentationActive == false)
        #expect(module.accessibilityWarning?.contains("Accessibility") == true)

        var frames = router.snapshot()
        let deadline = Date().addingTimeInterval(2.0)
        while !frames.contains(where: { $0.type == .presentationState }) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
            frames = router.snapshot()
        }
        let stateFrame = try #require(frames.first(where: { $0.type == .presentationState }))
        let statePayload = try ProtocolCodec.decoder.decode(PresentationStatePayload.self, from: stateFrame.rawPayload)
        #expect(statePayload.active == false)
        #expect(statePayload.speakerNotes?.contains("Accessibility") == true)
    }
}
