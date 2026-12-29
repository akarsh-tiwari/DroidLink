// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Foundation
import Testing
@testable @preconcurrency import DroidLink

private final class Batch6BMockRouter: DroidLinkTransportRouter, @unchecked Sendable {
    struct RecordedMessage: Sendable {
        let type: MessageType
        let payloadData: Data
        let targetDeviceId: String?
    }

    let localDeviceId: String
    private let lock = NSLock()
    private var messages: [RecordedMessage] = []

    init(localDeviceId: String = "mac-batch6b-test") {
        self.localDeviceId = localDeviceId
    }

    func send<P: Codable & Sendable>(
        type: MessageType,
        payload: P,
        toDeviceId targetDeviceId: String?
    ) async throws {
        let data = try ProtocolCodec.encoder.encode(payload)
        lock.lock()
        messages.append(RecordedMessage(type: type, payloadData: data, targetDeviceId: targetDeviceId))
        lock.unlock()
    }

    func snapshot() -> [RecordedMessage] {
        lock.lock()
        defer { lock.unlock() }
        return messages
    }

    func waitForMessageCount(_ expected: Int, timeoutMs: Int = 800) async {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            if snapshot().count >= expected { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class MockHotspotAssociator: HotspotWiFiAssociator, @unchecked Sendable {
    private let lock = NSLock()
    private var currentSsid: String?
    private var nextResult: Result<Void, InstantHotspotJoinError>
    private var attempts: [(ssid: String, passphrase: String)] = []

    init(currentSsid: String? = nil, nextResult: Result<Void, InstantHotspotJoinError> = .success(())) {
        self.currentSsid = currentSsid
        self.nextResult = nextResult
    }

    func currentWifiAssociatedSSID() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return currentSsid
    }

    func associate(ssid: String, passphrase: String) async -> Result<Void, InstantHotspotJoinError> {
        lock.lock()
        attempts.append((ssid, passphrase))
        let res = nextResult
        if case .success = res {
            currentSsid = ssid
        }
        lock.unlock()
        return res
    }

    func recordedAttempts() -> [(ssid: String, passphrase: String)] {
        lock.lock()
        defer { lock.unlock() }
        return attempts
    }
}

private func makeBatch6BEnvelope<P: Codable>(
    deviceId: String = "android-batch6b-peer",
    type: MessageType,
    payload: P
) throws -> RawWireEnvelope {
    let encoded = try ProtocolCodec.encoder.encode(payload)
    let dict = try ProtocolCodec.decoder.decode([String: JSONValue].self, from: encoded)
    return RawWireEnvelope(deviceId: deviceId, type: type, payload: dict)
}

@Suite("Batch 6B — BLE Instant Hotspot, Document Scanner/Markup, Call Audio HUD & Context Automation")
struct HotspotScannerAutomationTests {

    // MARK: - [FEAT-6] BLE Instant Hotspot Codec & CoreWLAN Auto-Join

    @Test("BLE Instant Hotspot encrypts/decrypts telemetry and credentials symmetrically and rejects tampered bytes")
    func testInstantHotspotBleCodecRoundTripAndTamperRejection() throws {
        let macFp = String(repeating: "A", count: 64)
        let phoneFp = String(repeating: "B", count: 64)
        let fixedNonce = Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])

        let telemetry = InstantHotspotTelemetry(
            networkType: .nr5G,
            signalBars: 4,
            batteryPercent: 87,
            hotspotActive: true,
            supports5Ghz: true,
            epochSeconds: 1_760_000_000
        )
        let encTelemetry = try InstantHotspotBleCodec.encryptTelemetry(
            telemetry,
            localFingerprint: phoneFp,
            peerFingerprint: macFp,
            nonce: fixedNonce
        )
        let decTelemetry = InstantHotspotBleCodec.decryptTelemetry(
            encTelemetry,
            localFingerprint: macFp,
            peerFingerprint: phoneFp
        )
        #expect(decTelemetry == telemetry)

        // Tamper a ciphertext byte — AES-256-GCM tag MUST fail
        var tampered = encTelemetry
        tampered[tampered.count - 3] ^= 0xFF
        #expect(InstantHotspotBleCodec.decryptTelemetry(tampered, localFingerprint: macFp, peerFingerprint: phoneFp) == nil)

        // Wrong peer fingerprint MUST fail
        let wrongFp = String(repeating: "C", count: 64)
        #expect(InstantHotspotBleCodec.decryptTelemetry(encTelemetry, localFingerprint: macFp, peerFingerprint: wrongFp) == nil)

        let creds = EphemeralHotspotCredentials(
            ssid: "DroidLink-Pixel9",
            passphrase: "ephemeral-secret-9482",
            band: "5GHz",
            epochSeconds: 1_760_000_042
        )
        let encCreds = try InstantHotspotBleCodec.encryptCredentials(
            creds,
            localFingerprint: phoneFp,
            peerFingerprint: macFp,
            nonce: fixedNonce
        )
        let decCreds = InstantHotspotBleCodec.decryptCredentials(
            encCreds,
            localFingerprint: macFp,
            peerFingerprint: phoneFp
        )
        #expect(decCreds == creds)
    }

    @Test("InstantHotspotClient shows prompt when Mac lacks Wi-Fi, auto-joins via CoreWLAN, and surfaces missing Location permission errors")
    @MainActor
    func testInstantHotspotClientAutoJoinAndPermissionError() async throws {
        let macFp = String(repeating: "1", count: 64)
        let phoneFp = String(repeating: "2", count: 64)
        let router = Batch6BMockRouter()
        let associator = MockHotspotAssociator(currentSsid: nil, nextResult: .success(()))

        let client = InstantHotspotClient(
            router: router,
            associator: associator,
            localFingerprintProvider: { macFp },
            peerNameResolver: { _ in "Pixel 9 Pro" }
        )
        #expect(client.isMacWithoutWifi == true)
        #expect(client.shouldShowConnectPrompt(for: "pixel-1") == true)
        #expect(client.connectButtonTitle(for: "pixel-1") == "Connect to Pixel 9 Pro Hotspot")

        let telePacket = try InstantHotspotBleCodec.encryptTelemetry(
            InstantHotspotTelemetry(networkType: .lte, signalBars: 3, batteryPercent: 64, hotspotActive: false),
            localFingerprint: phoneFp,
            peerFingerprint: macFp
        )
        let parsed = client.ingestEncryptedBleTelemetry(
            telePacket,
            peerDeviceId: "pixel-1",
            peerName: "Pixel 9 Pro",
            peerFingerprint: phoneFp
        )
        #expect(parsed?.networkType == .lte)
        #expect(client.peerStatusByDevice["pixel-1"]?.batteryPercent == 64)

        let credPacket = try InstantHotspotBleCodec.encryptCredentials(
            EphemeralHotspotCredentials(ssid: "DroidLink-5G", passphrase: "pass-auto-join", band: "5GHz"),
            localFingerprint: phoneFp,
            peerFingerprint: macFp
        )
        let joinRes = await client.ingestEncryptedBleCredentialsAndJoin(
            credPacket,
            peerDeviceId: "pixel-1",
            peerFingerprint: phoneFp
        )
        if case .success(let joined) = joinRes {
            #expect(joined.ssid == "DroidLink-5G")
        } else {
            Issue.record("Expected auto-join success")
        }
        #expect(client.connectionState == .connected(ssid: "DroidLink-5G", band: "5GHz"))
        #expect(associator.recordedAttempts().count == 1)

        // Verify missing location permission surfaces clear guidance
        let failingAssociator = MockHotspotAssociator(
            currentSsid: nil,
            nextResult: .failure(.locationPermissionMissing)
        )
        let restrictedClient = InstantHotspotClient(
            router: router,
            associator: failingAssociator,
            localFingerprintProvider: { macFp },
            peerNameResolver: { _ in "Pixel 9 Pro" }
        )
        let failRes = await restrictedClient.joinHotspot(ssid: "DroidLink-5G", passphrase: "pw")
        if case .failure(.locationPermissionMissing) = failRes {
            // expected
        } else {
            Issue.record("Expected .failure(.locationPermissionMissing), got \(failRes)")
        }
        #expect(restrictedClient.lastError?.localizedCaseInsensitiveContains("Location Services") == true)
    }

    // MARK: - [FEAT-7] Continuity Document Scanner & Live PDF Markup

    @Test("PdfMarkupMergeEngine merges strokes by updatedAtMs LWW and filters deleted annotations")
    func testPdfMarkupMergeEngineLwwAndDelete() {
        let stroke1 = PdfMarkupAnnotationItem(
            annotationId: "a1",
            kind: "ink",
            colorHex: "#0F172A",
            strokeWidth: 0.006,
            normPoints: [0.1, 0.2, 0.4, 0.5],
            updatedAtMs: 100
        )
        let stroke1Newer = PdfMarkupAnnotationItem(
            annotationId: "a1",
            kind: "signature",
            colorHex: "#10B981",
            strokeWidth: 0.008,
            normPoints: [0.1, 0.2, 0.8, 0.8],
            updatedAtMs: 250
        )
        let stroke2Deleted = PdfMarkupAnnotationItem(
            annotationId: "a2",
            kind: "ink",
            colorHex: "#38BDF8",
            strokeWidth: 0.005,
            normPoints: [0.2, 0.3],
            updatedAtMs: 300,
            isDeleted: true
        )
        let stroke3 = PdfMarkupAnnotationItem(
            annotationId: "a3",
            kind: "highlight",
            colorHex: "#F59E0B",
            strokeWidth: 0.015,
            normPoints: [0.1, 0.4, 0.9, 0.4],
            updatedAtMs: 180
        )

        let merged = PdfMarkupMergeEngine.merge(
            existing: [stroke1, PdfMarkupAnnotationItem(annotationId: "a2", kind: "ink", normPoints: [0.2, 0.3], updatedAtMs: 50)],
            incoming: [stroke1Newer, stroke2Deleted, stroke3]
        )
        #expect(merged.count == 2)
        #expect(merged[0].annotationId == "a3")
        #expect(merged[1].annotationId == "a1")
        #expect(merged[1].kind == "signature")
    }

    @Test("ContinuityScannerManager delivers scans to target folder and syncs signed Live Markup in-place")
    @MainActor
    func testContinuityScannerFolderDeliveryAndInPlaceMarkupSync() async throws {
        let router = Batch6BMockRouter()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("droidlink_batch6b_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manager = ContinuityScannerManager(router: router, defaultDestinationFolder: tempDir)
        let scanSession = manager.triggerDocumentScan(
            deviceId: "android-1",
            outputFormat: "pdf",
            destination: .targetFolder(tempDir)
        )
        await router.waitForMessageCount(1)
        #expect(router.snapshot().first?.type == .docScanRequest)

        let incomingPdf = tempDir.appendingPathComponent("incoming_raw.pdf")
        let scanBytes = Data("%PDF-1.4\nscan-body\n".utf8)
        try scanBytes.write(to: incomingPdf)

        let scanResult = DocScanResultPayload(
            scanId: scanSession.scanId,
            pageCount: 3,
            fileName: "Receipt_Bundle.pdf",
            mimeType: "application/pdf",
            sizeBytes: Int64(scanBytes.count),
            sha256: DroidLinkCrypto.sha256Hex(scanBytes),
            transferId: "tx-scan-1",
            success: true
        )
        let resultEnv = try makeBatch6BEnvelope(deviceId: "android-1", type: .docScanResult, payload: scanResult)
        await manager.handle(envelope: resultEnv)

        let matched = manager.onTransferredFileArrived(transferId: "tx-scan-1", localURL: incomingPdf)
        #expect(matched == true)
        #expect(manager.recentScans.first?.pageCount == 3)
        let savedDest = tempDir.appendingPathComponent("Receipt_Bundle.pdf")
        #expect(FileManager.default.fileExists(atPath: savedDest.path))

        // Live PDF Markup in-place writeback
        let originalContract = tempDir.appendingPathComponent("Contract.pdf")
        try Data("ORIGINAL_PDF".utf8).write(to: originalContract)
        let markupSession = try manager.pushFileForLiveMarkup(fileURL: originalContract, toDeviceId: "android-1")

        let signedReturn = tempDir.appendingPathComponent("signed_return.pdf")
        let signedBytes = Data("SIGNED_FLATTENED_PDF".utf8)
        try signedBytes.write(to: signedReturn)

        let returnPayload = DocScanResultPayload(
            scanId: markupSession.documentId,
            pageCount: 1,
            fileName: "Contract.pdf",
            mimeType: "application/pdf",
            sizeBytes: Int64(signedBytes.count),
            sha256: DroidLinkCrypto.sha256Hex(signedBytes),
            transferId: "tx-markup-1",
            success: true
        )
        _ = manager.finalizeReceivedArtifact(result: returnPayload, transferredURL: signedReturn)
        let overwritten = try Data(contentsOf: originalContract)
        #expect(overwritten == signedBytes)
    }

    // MARK: - [FEAT-3] & [FEAT-15] Call Audio HUD & Context-Aware Automation Rules

    @Test("Call-Media Auto-Pause/Resume state machine honors manual-pause guard and Reverse Audio state")
    func testCallMediaAutoPauseResumeStateMachineWithManualPauseGuard() {
        var sm = CallMediaPauseResumeStateMachine()

        // Case 1: Mac media playing + Reverse Audio streaming -> RINGING pauses both
        let d1 = sm.handleCallTransition(
            callId: "c1",
            callState: "ringing",
            isMacMediaCurrentlyPlaying: true,
            isReverseAudioCurrentlyStreaming: true
        )
        #expect(d1 == CallMediaAutomationDecision(pauseMacMedia: true, resumeMacMedia: false, pauseReverseAudio: true, resumeReverseAudio: false))

        // OFFHOOK for same call should not double-pause
        let d2 = sm.handleCallTransition(
            callId: "c1",
            callState: "offhook",
            isMacMediaCurrentlyPlaying: false,
            isReverseAudioCurrentlyStreaming: false
        )
        #expect(d2 == .none)

        // IDLE resumes both because DroidLink paused them
        let d3 = sm.handleCallTransition(
            callId: "c1",
            callState: "idle",
            isMacMediaCurrentlyPlaying: false,
            isReverseAudioCurrentlyStreaming: false
        )
        #expect(d3 == CallMediaAutomationDecision(pauseMacMedia: false, resumeMacMedia: true, pauseReverseAudio: false, resumeReverseAudio: true))

        // Case 2: Media was ALREADY paused manually before call -> IDLE must NOT resume!
        let d4 = sm.handleCallTransition(
            callId: "c2",
            callState: "ringing",
            isMacMediaCurrentlyPlaying: false,
            isReverseAudioCurrentlyStreaming: false
        )
        #expect(d4 == .none)
        let d5 = sm.handleCallTransition(
            callId: "c2",
            callState: "disconnected",
            isMacMediaCurrentlyPlaying: false,
            isReverseAudioCurrentlyStreaming: false
        )
        #expect(d5 == .none)

        // Case 3: DroidLink paused media, then user manually confirmed pause during call -> must NOT auto-resume
        let d6 = sm.handleCallTransition(
            callId: "c3",
            callState: "ringing",
            isMacMediaCurrentlyPlaying: true,
            isReverseAudioCurrentlyStreaming: false
        )
        #expect(d6.pauseMacMedia == true)
        sm.markUserManuallyPausedMedia()
        let d7 = sm.handleCallTransition(
            callId: "c3",
            callState: "idle",
            isMacMediaCurrentlyPlaying: false,
            isReverseAudioCurrentlyStreaming: false
        )
        #expect(d7.resumeMacMedia == false)
    }

    @Test("CallVoiceFrameCodec round-trips PCM16/Opus frames and CallAudioAndHfpHelper selects HFP or mTLS fallback")
    @MainActor
    func testCallVoiceCodecAndHfpHelperFallback() async {
        let frame = CallVoiceFrame(codec: .opus, sequenceNumber: 42, sampleRateHz: 16_000, payload: Data([0xAA, 0xBB, 0xCC, 0xDD]))
        let encoded = CallVoiceFrameCodec.encode(frame)
        #expect(encoded != nil)
        #expect(CallVoiceFrameCodec.decode(encoded!) == frame)

        let router = Batch6BMockRouter()
        let helperWithHfp = CallAudioAndHfpHelper(router: router, hfpScannerOverride: {
            [BluetoothHfpDeviceInfo(name: "Pixel 9 Pro", address: "AA:BB:CC:DD:EE:FF", isConnected: true, supportsHandsFree: true)]
        })
        let route1 = helperWithHfp.autoConnectHfpOrFallback(callId: "call-1", deviceId: "android-1", preferredPhoneName: "Pixel 9")
        #expect(route1 == .bluetoothHfp)

        let helperNoHfp = CallAudioAndHfpHelper(router: router, hfpScannerOverride: { [] })
        let route2 = helperNoHfp.autoConnectHfpOrFallback(callId: "call-2", deviceId: "android-1", preferredPhoneName: "Pixel 9")
        #expect(route2 == .macMtlsFallback)
        #expect(helperNoHfp.isFallbackAudioActive == true)

        helperNoHfp.sendDtmfDigit("9", callId: "call-2", deviceId: "android-1")
        #expect(helperNoHfp.sentDtmfDigits == "9")
    }

    @Test("Conference call detection and OPT-6 battery notification deduplicator emit deterministic triggers")
    @MainActor
    func testConferenceCallDndAndBatteryDeduplicator() async throws {
        let router = Batch6BMockRouter()
        let manager = ContextAutomationManager(router: router)

        // Zoom running WITHOUT active mic/camera -> NOT a conference
        let idleZoom = manager.evaluateConferenceTransition(
            runningBundleIds: ["us.zoom.xos"],
            isMicOrCameraActive: false,
            deviceId: "android-1"
        )
        #expect(idleZoom.isInConference == false)
        #expect(router.snapshot().isEmpty)

        // Zoom running WITH active mic/camera -> triggers Android Silent/DND
        let activeZoom = manager.evaluateConferenceTransition(
            runningBundleIds: ["us.zoom.xos"],
            isMicOrCameraActive: true,
            deviceId: "android-1"
        )
        #expect(activeZoom.isInConference == true)
        #expect(activeZoom.appName == "Zoom")
        await router.waitForMessageCount(1)
        let startTrigger = try ProtocolCodec.decoder.decode(AutomationTriggerPayload.self, from: router.snapshot()[0].payloadData)
        #expect(startTrigger.ruleId == "mac_conference_dnd")
        #expect(startTrigger.eventKind == "conference_started")

        // Ending conference triggers restore
        let endedZoom = manager.evaluateConferenceTransition(
            runningBundleIds: ["com.apple.Safari"],
            isMicOrCameraActive: false,
            deviceId: "android-1"
        )
        #expect(endedZoom.isInConference == false)
        await router.waitForMessageCount(2)
        let endTrigger = try ProtocolCodec.decoder.decode(AutomationTriggerPayload.self, from: router.snapshot()[1].payloadData)
        #expect(endTrigger.eventKind == "conference_ended")

        // Battery < 20% and 100% deduplication (respecting OPT-6)
        #expect(manager.ingestPhoneBattery(levelPercent: 20, isCharging: false) == nil)
        #expect(manager.ingestPhoneBattery(levelPercent: 19, isCharging: false) == .lowBattery(percent: 19))
        // Repeated 19% or dropping to 18% within same cycle must NOT spam
        #expect(manager.ingestPhoneBattery(levelPercent: 19, isCharging: false) == nil)
        #expect(manager.ingestPhoneBattery(levelPercent: 18, isCharging: false) == nil)
        // Charging to 100% fires fullyCharged once, then deduplicates
        #expect(manager.ingestPhoneBattery(levelPercent: 100, isCharging: true) == .fullyCharged)
        #expect(manager.ingestPhoneBattery(levelPercent: 100, isCharging: true) == nil)
    }
}
