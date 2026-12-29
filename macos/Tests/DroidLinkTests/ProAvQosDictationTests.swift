// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Foundation
import Testing
@testable @preconcurrency import DroidLink

private final class Batch7AMockRouter: DroidLinkTransportRouter, @unchecked Sendable {
    struct RecordedMessage: Sendable {
        let type: MessageType
        let payloadData: Data
        let targetDeviceId: String?
    }

    let localDeviceId: String
    private let lock = NSLock()
    private var messages: [RecordedMessage] = []

    init(localDeviceId: String = "mac-batch7a-test") {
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

private final class MockClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var currentSeconds: Double

    init(initialSeconds: Double = 100.0) {
        self.currentSeconds = initialSeconds
    }

    func now() -> Double {
        lock.lock()
        defer { lock.unlock() }
        return currentSeconds
    }

    func advance(by deltaSeconds: Double) {
        lock.lock()
        currentSeconds += deltaSeconds
        lock.unlock()
    }
}

private final class MockDictationInjector: DictationKeyEventInjector, @unchecked Sendable {
    private let lock = NSLock()
    private var granted: Bool
    private var typedBuffer: String = ""
    private var recordedActions: [DictationInjectionAction] = []

    init(granted: Bool = true) {
        self.granted = granted
    }

    func setGranted(_ value: Bool) {
        lock.lock()
        granted = value
        lock.unlock()
    }

    func isAccessibilityGranted() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return granted
    }

    func sendBackspaces(count: Int) {
        guard count > 0 else { return }
        lock.lock()
        let dropCount = min(count, typedBuffer.count)
        typedBuffer.removeLast(dropCount)
        recordedActions.append(DictationInjectionAction(backspaceCount: count, textToInsert: ""))
        lock.unlock()
    }

    func insertUnicodeText(_ text: String) {
        guard !text.isEmpty else { return }
        lock.lock()
        typedBuffer.append(text)
        recordedActions.append(DictationInjectionAction(backspaceCount: 0, textToInsert: text))
        lock.unlock()
    }

    func currentBuffer() -> String {
        lock.lock()
        defer { lock.unlock() }
        return typedBuffer
    }

    func actions() -> [DictationInjectionAction] {
        lock.lock()
        defer { lock.unlock() }
        return recordedActions
    }
}

private func makeBatch7AEnvelope<P: Codable>(
    deviceId: String = "android-batch7a-peer",
    type: MessageType,
    payload: P
) throws -> RawWireEnvelope {
    let encoded = try ProtocolCodec.encoder.encode(payload)
    let dict = try ProtocolCodec.decoder.decode([String: JSONValue].self, from: encoded)
    return RawWireEnvelope(deviceId: deviceId, type: type, payload: dict)
}

@Suite("Batch 7A — Pro Webcam Controls, Smart Bandwidth QoS & Voice-to-Mac Dictation")
struct ProAvQosDictationTests {

    // MARK: - [FEAT-20.1] Mac-Side Live Webcam Controls

    @Test("WebcamControlClamper clamps zoom strictly to 1.0x–4.0x, resolves unsupported lenses, and disables front torch")
    func testWebcamZoomLensAndTorchClamping() {
        #expect(WebcamControlClamper.clampZoom(0.2) == 1.0)
        #expect(WebcamControlClamper.clampZoom(1.0) == 1.0)
        #expect(WebcamControlClamper.clampZoom(2.345) == 2.35)
        #expect(WebcamControlClamper.clampZoom(9.8) == 4.0)
        #expect(WebcamControlClamper.clampZoom(.nan) == 1.0)
        #expect(WebcamControlClamper.clampZoom(.infinity) == 1.0)
        #expect(WebcamControlClamper.clampZoom(3.5, deviceMin: 1.0, deviceMax: 2.5) == 2.5)

        // Lens resolution falls back from ultrawide -> wide when hardware lacks ultrawide
        #expect(WebcamControlClamper.resolveLens(.ultrawide, supported: [.wide, .front]) == .wide)
        #expect(WebcamControlClamper.resolveLens(.ultrawide, supported: [.wide, .ultrawide, .front]) == .ultrawide)
        #expect(WebcamControlClamper.resolveLens(.front, supported: [.wide, .front]) == .front)

        // Front camera strictly disables hardware torch
        #expect(WebcamControlClamper.resolveTorch(requested: true, lens: .front) == false)
        #expect(WebcamControlClamper.resolveTorch(requested: true, lens: .wide) == true)
        #expect(WebcamControlClamper.resolveTorch(requested: true, lens: .ultrawide) == true)
    }

    @Test("WebcamLiveControlClient sends clamped control updates and reflects peer state acknowledgments")
    @MainActor
    func testWebcamLiveControlClientSendAndAck() async throws {
        let router = Batch7AMockRouter()
        let client = WebcamLiveControlClient(router: router)
        client.targetDeviceIdProvider = { "pixel-9-pro" }
        client.setWebcamActive(true, sessionId: "cam-sess-7a")
        client.updateSupportedLenses([.wide, .front])

        // Request unsupported ultrawide + out-of-range 8.0x zoom + torch + blur
        let sentPayload = client.sendControlUpdate(
            lens: .ultrawide,
            zoomRatio: 8.0,
            torchEnabled: true,
            backgroundBlurEnabled: true
        )
        #expect(sentPayload.cameraFacing == "wide")
        #expect(sentPayload.zoomRatio == 4.0)
        #expect(sentPayload.torchEnabled == true)
        #expect(sentPayload.portraitBlur == true)

        await router.waitForMessageCount(1)
        let messages = router.snapshot()
        #expect(messages.count == 1)
        #expect(messages[0].type == .webcamControlUpdate)
        #expect(messages[0].targetDeviceId == "pixel-9-pro")

        // Switch to front camera -> torch must automatically turn off
        let frontPayload = client.selectLens(.front)
        #expect(frontPayload.cameraFacing == "front")
        #expect(frontPayload.torchEnabled == false)
        #expect(client.snapshot.torchEnabled == false)

        // Incoming peer state ack advertising ultrawide via minZoomRatio < 0.85
        let ack = WebcamControlStatePayload(
            sessionId: "cam-sess-7a",
            cameraFacing: "ultrawide",
            zoomRatio: 1.5,
            minZoomRatio: 0.5,
            maxZoomRatio: 3.0,
            torchEnabled: true,
            portraitBlur: true
        )
        let envelope = try makeBatch7AEnvelope(type: .webcamControlState, payload: ack)
        await client.handle(envelope: envelope)

        #expect(client.snapshot.activeLens == .ultrawide)
        #expect(client.snapshot.supportedLenses.contains(.ultrawide))
        #expect(client.snapshot.zoomRatio == 1.5)
        #expect(client.snapshot.maxZoomRatio == 3.0)
        #expect(client.snapshot.torchEnabled == true)
        #expect(client.snapshot.backgroundBlurEnabled == true)
    }

    // MARK: - [FEAT-20.2] Smart Bandwidth Throttling (QoS)

    @Test("TokenBucketRateLimiter enforces deterministic burst and pacing delays and restores unlimited mode")
    func testTokenBucketRateLimiterDeterministic() {
        let clock = MockClockBox(initialSeconds: 500.0)
        let limiter = TokenBucketRateLimiter(burstWindowSeconds: 0.25, clockSeconds: { clock.now() })

        // Unlimited by default -> zero wait even on large chunk
        #expect(limiter.currentRateBytesPerSecond == nil)
        #expect(limiter.reserveDelaySeconds(forBytes: 4_000_000) == 0)

        // Cap at 16 Mbps = 2_000_000 B/s; burst capacity = 500_000 B (0.25s)
        limiter.setRateLimitBytesPerSecond(2_000_000.0)
        #expect(limiter.reserveDelaySeconds(forBytes: 500_000) == 0)

        // Next 1_000_000 B immediately exceeds bucket -> 0.5s exact wait
        let delay = limiter.reserveDelaySeconds(forBytes: 1_000_000)
        #expect(abs(delay - 0.5) < 0.001)

        // Advance clock by 0.75s -> bucket refills back to capacity (500_000 B)
        clock.advance(by: 0.75)
        #expect(limiter.reserveDelaySeconds(forBytes: 500_000) == 0)

        // Restore unlimited -> zero delay immediately
        limiter.setRateLimitBytesPerSecond(nil)
        #expect(limiter.currentRateBytesPerSecond == nil)
        #expect(limiter.reserveDelaySeconds(forBytes: 8_000_000) == 0)
    }

    @Test("BandwidthQosController automatically caps on calls/streams, picks strictest cap, and restores full speed")
    @MainActor
    func testBandwidthQosControllerLifecycleAndPrecedence() {
        let clock = MockClockBox(initialSeconds: 10.0)
        let qos = BandwidthQosController(clockSeconds: { clock.now() })

        #expect(qos.status == .unlimited)
        #expect(qos.currentEffectiveCapBytesPerSecond() == nil)

        // Live virtual webcam -> 24 Mbps cap
        qos.setWebcamStreamActive(true)
        #expect(qos.status.isThrottled == true)
        #expect(qos.status.effectiveCapMbps == 24.0)
        #expect(qos.status.badgeText.contains("24 Mbps"))

        // Conference call joins simultaneously -> stricter 16 Mbps wins
        qos.setConferenceCallActive(true, appName: "Zoom")
        #expect(qos.status.effectiveCapMbps == 16.0)
        #expect(qos.status.primaryReasonLabel == "Zoom Call Active")
        #expect(qos.status.activeReasons.contains(.virtualWebcam))
        #expect(qos.status.activeReasons.contains(.conferenceCall))

        // Conference ends while webcam remains live -> relaxes back to 24 Mbps
        qos.setConferenceCallActive(false)
        #expect(qos.status.effectiveCapMbps == 24.0)
        #expect(qos.status.primaryReasonLabel == "Webcam Stream Live")

        // Webcam ends -> full unlimited speed restored
        qos.setWebcamStreamActive(false)
        #expect(qos.status == .unlimited)
        #expect(qos.currentEffectiveCapBytesPerSecond() == nil)

        // Phone call + screen mirror -> cleared cleanly on disconnect
        qos.setPhoneCallActive(true)
        qos.setScreenMirrorActive(true)
        #expect(qos.status.effectiveCapMbps == 16.0)
        qos.clearAllAutomaticSignals()
        #expect(qos.status == .unlimited)
    }

    // MARK: - [FEAT-20.3] Voice-to-Mac Live Dictation

    @Test("DictationChunkDiffEngine diffs interim corrections cleanly with zero duplicate words and strips control chars")
    func testDictationDiffEngineAndSanitization() {
        // Control characters stripped while preserving spaces, tabs, and newlines
        let sanitized = DictationChunkDiffEngine.sanitize("Hello\u{0000}\u{0007} World\r\nNext\tLine\u{007F}")
        #expect(sanitized == "Hello World\nNext\tLine")

        var engine = DictationChunkDiffEngine()
        engine.startSession("dict-sess-1")

        // Interim 1: "hel"
        let a1 = engine.processChunk(sessionId: "dict-sess-1", seq: 1, text: "hel", isFinal: false)
        #expect(a1 == DictationInjectionAction(backspaceCount: 0, textToInsert: "hel"))

        // Interim 2 expands: "hello worl" -> only inserts "lo worl", zero backspaces
        let a2 = engine.processChunk(sessionId: "dict-sess-1", seq: 2, text: "hello worl", isFinal: false)
        #expect(a2 == DictationInjectionAction(backspaceCount: 0, textToInsert: "lo worl"))

        // Stale / duplicate seq is ignored
        let stale = engine.processChunk(sessionId: "dict-sess-1", seq: 2, text: "duplicate", isFinal: false)
        #expect(stale.isNoOp)

        // Interim 3 self-corrects: "hello world!" -> only replaces differing suffix
        let a3 = engine.processChunk(sessionId: "dict-sess-1", seq: 3, text: "hello world!", isFinal: true)
        #expect(a3 == DictationInjectionAction(backspaceCount: 0, textToInsert: "d!"))

        // Mid-word correction emits minimal backspace + suffix ("meet at fo" is preserved)
        let correction = DictationChunkDiffEngine.diff(previous: "meet at for", next: "meet at four")
        #expect(correction == DictationInjectionAction(backspaceCount: 1, textToInsert: "ur"))

        // Subsequent utterance automatically prefixes a single space
        let a4 = engine.processChunk(sessionId: "dict-sess-1", seq: 4, text: "Testing.", isFinal: true)
        #expect(a4 == DictationInjectionAction(backspaceCount: 0, textToInsert: " Testing."))

        // Stop carrying full finalText after final chunks were already committed -> no duplicate insertion
        let stopAction = engine.finalizeSession(sessionId: "dict-sess-1", finalText: "hello world! Testing.")
        #expect(stopAction.isNoOp)
    }

    @Test("LiveDictationReceiver checks Accessibility, injects diffed Unicode without duplication, and stops on disconnect")
    @MainActor
    func testLiveDictationReceiverAccessibilityDiffAndDisconnect() async throws {
        let clock = MockClockBox(initialSeconds: 1.0)
        let injector = MockDictationInjector(granted: false)
        let receiver = LiveDictationReceiver(
            injector: injector,
            minIntervalSeconds: 0.01,
            maxCharactersPerSecond: 500,
            clockSeconds: { clock.now() }
        )

        // Denied Accessibility -> refuses session and injects nothing
        let startedWhenDenied = receiver.processStart(VoiceDictationStartPayload(sessionId: "s-denied", locale: "en-US"))
        #expect(startedWhenDenied == false)
        #expect(receiver.isReceivingDictation == false)
        #expect(injector.currentBuffer().isEmpty)

        // Grant Accessibility -> stream interim + correction + final + unicode emoji
        injector.setGranted(true)
        let startEnv = try makeBatch7AEnvelope(
            type: .voiceDictationStart,
            payload: VoiceDictationStartPayload(sessionId: "s-ok", locale: "en-US")
        )
        await receiver.handle(envelope: startEnv)
        #expect(receiver.isReceivingDictation == true)

        clock.advance(by: 0.05)
        await receiver.handle(envelope: try makeBatch7AEnvelope(
            type: .voiceDictationChunk,
            payload: VoiceDictationChunkPayload(sessionId: "s-ok", seq: 1, text: "meet at for", isFinal: false)
        ))
        #expect(injector.currentBuffer() == "meet at for")

        clock.advance(by: 0.05)
        await receiver.handle(envelope: try makeBatch7AEnvelope(
            type: .voiceDictationChunk,
            payload: VoiceDictationChunkPayload(sessionId: "s-ok", seq: 2, text: "meet at four 🚀", isFinal: true)
        ))
        #expect(injector.currentBuffer() == "meet at four 🚀")

        // Automatic stop & cleanup on disconnect
        receiver.onDisconnected()
        #expect(receiver.isReceivingDictation == false)
        #expect(receiver.activeSessionId == nil)
    }
}
