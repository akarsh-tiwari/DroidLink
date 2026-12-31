// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Foundation
import Testing
@testable @preconcurrency import DroidLink

private final class MirrorTestRouter: DroidLinkTransportRouter, @unchecked Sendable {
    let localDeviceId: String = "mac-mirror-test"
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

@Suite("Zero-ADB Screen Mirroring Framing, Listener Ordering & Status Parity")
struct ZeroAdbMirrorTests {

    @Test("parseFrameHeader decodes 24-byte big-endian DLM3 video and DLA3 audio headers matching Android")
    func parsesDlm3AndDla3HeadersByteForByte() throws {
        // Build DLM3 video header matching Android ScreenMirrorService.encodeVideoFrameHeader
        var videoHdr = Data(capacity: 24)
        var magicVideo = ZeroAdbMirrorReceiver.frameMagicDLM3.bigEndian
        var w = UInt16(1080).bigEndian
        var h = UInt16(2400).bigEndian
        let rotCode: UInt8 = 1 // 90 deg
        let flags: UInt8 = 2   // keyframe
        var fps = UInt16(120).bigEndian
        var pts = Int64(123_456_789).bigEndian
        var len = UInt32(4096).bigEndian
        withUnsafeBytes(of: &magicVideo) { videoHdr.append(contentsOf: $0) }
        withUnsafeBytes(of: &w) { videoHdr.append(contentsOf: $0) }
        withUnsafeBytes(of: &h) { videoHdr.append(contentsOf: $0) }
        videoHdr.append(rotCode)
        videoHdr.append(flags)
        withUnsafeBytes(of: &fps) { videoHdr.append(contentsOf: $0) }
        withUnsafeBytes(of: &pts) { videoHdr.append(contentsOf: $0) }
        withUnsafeBytes(of: &len) { videoHdr.append(contentsOf: $0) }

        #expect(videoHdr.count == 24)
        let parsedVideo = ZeroAdbMirrorReceiver.parseFrameHeader(videoHdr)
        #expect(
            parsedVideo == .video(
                width: 1080,
                height: 2400,
                rotationDegrees: 90,
                flags: 2,
                targetFps: 120,
                ptsUs: 123_456_789,
                payloadLength: 4096
            )
        )

        // Build DLA3 48kHz stereo PCM16 audio header
        var audioHdr = Data(capacity: 24)
        var magicAudio = ZeroAdbMirrorReceiver.frameMagicDLA3.bigEndian
        var sr = UInt32(48_000).bigEndian
        var ch = UInt16(2).bigEndian
        var aFlags = UInt16(1).bigEndian
        var aPts = Int64(987_654_321).bigEndian
        var aLen = UInt32(1920).bigEndian
        withUnsafeBytes(of: &magicAudio) { audioHdr.append(contentsOf: $0) }
        withUnsafeBytes(of: &sr) { audioHdr.append(contentsOf: $0) }
        withUnsafeBytes(of: &ch) { audioHdr.append(contentsOf: $0) }
        withUnsafeBytes(of: &aFlags) { audioHdr.append(contentsOf: $0) }
        withUnsafeBytes(of: &aPts) { audioHdr.append(contentsOf: $0) }
        withUnsafeBytes(of: &aLen) { audioHdr.append(contentsOf: $0) }

        #expect(audioHdr.count == 24)
        let parsedAudio = ZeroAdbMirrorReceiver.parseFrameHeader(audioHdr)
        #expect(
            parsedAudio == .audio(
                sampleRate: 48_000,
                channels: 2,
                flags: 1,
                ptsUs: 987_654_321,
                payloadLength: 1920
            )
        )

        // Unknown magic or oversized payload must be rejected
        var badHdr = videoHdr
        badHdr[0] = 0x00
        #expect(ZeroAdbMirrorReceiver.parseFrameHeader(badHdr) == nil)
    }

    @Test("startMirrorSession starts listener BEFORE sending mirror_start with advertised targetHost and aborts on bind failure")
    @MainActor
    func listenerStartsBeforeMirrorStartSignal() async throws {
        let router = MirrorTestRouter()
        var events: [String] = []

        // 1. Listener fails -> mirror_start MUST NOT be sent and isStreaming remains false.
        let failingReceiver = ZeroAdbMirrorReceiver(
            router: router,
            streamPort: DroidLinkPorts.mirrorStreamPort,
            customServerStarter: {
                events.append("listener_fail")
                return false
            }
        )
        failingReceiver.localHostForPeerProvider = { "192.168.1.42" }
        failingReceiver.startMirrorSession(deviceId: "android-peer-1")

        let failDeadline = Date().addingTimeInterval(2.0)
        while Date() < failDeadline && events.isEmpty {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(events == ["listener_fail"])
        #expect(router.snapshot().isEmpty)
        #expect(failingReceiver.isStreaming == false)

        // 2. Listener succeeds -> mirror_start is sent AFTER listener ready with targetHost & port 47925.
        let okReceiver = ZeroAdbMirrorReceiver(
            router: router,
            streamPort: DroidLinkPorts.mirrorStreamPort,
            customServerStarter: {
                events.append("listener_ready")
                return true
            }
        )
        okReceiver.localHostForPeerProvider = { "192.168.1.42" }
        okReceiver.startMirrorSession(deviceId: "android-peer-1", fps: 60, includeAudio: true)

        let okDeadline = Date().addingTimeInterval(2.0)
        while Date() < okDeadline && router.snapshot().isEmpty {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        let sent = router.snapshot()
        #expect(sent.count == 1)
        #expect(sent[0].type == .mirrorStart)
        #expect(sent[0].targetDeviceId == "android-peer-1")
        #expect(okReceiver.isListening == true)
        #expect(okReceiver.isStreaming == false) // Never optimistic before video frames arrive

        let payload = try ProtocolCodec.decoder.decode(MirrorStartPayload.self, from: sent[0].rawPayload)
        #expect(payload.streamPort == Int(DroidLinkPorts.mirrorStreamPort))
        #expect(payload.targetHost == "192.168.1.42")
        #expect(payload.includeAudio == true)
    }

    @Test("mirror_status propagates accessibilityWarning and clears it when accessibilityReady becomes true")
    @MainActor
    func mirrorStatusPropagatesAndClearsAccessibilityWarning() async throws {
        let receiver = ZeroAdbMirrorReceiver(router: nil)

        let warnWire = WireEnvelope(
            deviceId: "android-peer-1",
            type: .mirrorStatus,
            payload: MirrorStatusPayload(
                active: true,
                width: 1080,
                height: 2400,
                accessibilityReady: false,
                message: "Enable DroidLink Accessibility Service on Android for remote touch & keys"
            )
        )
        let warnEnv = try ProtocolCodec.decoder.decode(
            RawWireEnvelope.self,
            from: try ProtocolCodec.encoder.encode(warnWire)
        )
        await receiver.handle(envelope: warnEnv)
        #expect(receiver.accessibilityReady == false)
        #expect(receiver.accessibilityWarning?.contains("Accessibility") == true)

        let readyWire = WireEnvelope(
            deviceId: "android-peer-1",
            type: .mirrorStatus,
            payload: MirrorStatusPayload(
                active: true,
                width: 1080,
                height: 2400,
                accessibilityReady: true,
                message: nil
            )
        )
        let readyEnv = try ProtocolCodec.decoder.decode(
            RawWireEnvelope.self,
            from: try ProtocolCodec.encoder.encode(readyWire)
        )
        await receiver.handle(envelope: readyEnv)
        #expect(receiver.accessibilityReady == true)
        #expect(receiver.accessibilityWarning == nil)
    }
}
