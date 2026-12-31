// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Foundation
import Testing
@testable @preconcurrency import DroidLink

private final class TrackpadTestRouter: DroidLinkTransportRouter, @unchecked Sendable {
    let localDeviceId: String = "mac-trackpad-test"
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

private final class RecordedTrackpadEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TrackpadPacket] = []

    func append(_ packet: TrackpadPacket) {
        lock.lock()
        items.append(packet)
        lock.unlock()
    }

    func snapshot() -> [TrackpadPacket] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

@Suite("Wireless Trackpad Codec, WebSocket Fallback & Accessibility Signaling")
struct WirelessTrackpadTests {

    @Test("TrackpadBinaryCodec round-trips every opcode byte-for-byte with Android protocol")
    func binaryCodecRoundTripAllOpcodes() throws {
        let packets: [TrackpadPacket] = [
            .move(seq: 1, dx: 12.5, dy: -7.25, flags: 3),
            .leftClick(seq: 2, clickCount: 2),
            .rightClick(seq: 3, clickCount: 1),
            .leftDown(seq: 4),
            .leftUp(seq: 5),
            .scroll(seq: 6, dx: -3.5, dy: 18.0, phase: 2),
            .pinchZoom(seq: 7, scaleDelta: 0.24),
            .keyEvent(
                seq: 8,
                macKeyCode: MacKeyCodes.keyC,
                modifiersMask: MacKeyModifiers.command.rawValue | MacKeyModifiers.shift.rawValue,
                isDown: true
            ),
            .unicodeText(seq: 9, text: "Hello DroidLink v3.1.0"),
            .mediaKey(seq: 10, nxKeyType: MacMediaKeys.playPause),
            .heartbeatPing(seq: 11, timestampMs: 1_750_000_123_456),
            .heartbeatPong(seq: 12, echoTimestampMs: 1_750_000_123_456)
        ]

        for packet in packets {
            let encoded = TrackpadBinaryCodec.encode(packet)
            #expect(encoded.first == TrackpadBinaryCodec.magic)
            let decoded = TrackpadBinaryCodec.decode(encoded)
            #expect(decoded == packet)
        }
    }

    @Test("WebSocket trackpad_packet fallback injects events even when UDP listener is not running")
    @MainActor
    func webSocketFallbackInjectsWithoutUdpListener() async throws {
        let router = TrackpadTestRouter()
        let recorded = RecordedTrackpadEvents()
        let receiver = WirelessTrackpadReceiver(
            router: router,
            port: 0,
            accessibilityChecker: { true },
            customEventInjector: { packet in
                recorded.append(packet)
            }
        )

        #expect(receiver.isListening == false)

        let packets: [(Int32, TrackpadPacket)] = [
            (1, .move(seq: 1, dx: 14.0, dy: -6.0, flags: 0)),
            (2, .leftClick(seq: 2, clickCount: 1))
        ]
        for (seq, packet) in packets {
            let raw = TrackpadBinaryCodec.encode(packet)
            let wire = WireEnvelope(
                deviceId: "android-pixel",
                type: .trackpadPacket,
                payload: TrackpadPacketFallbackPayload(
                    binaryBase64: raw.base64EncodedString(),
                    seq: seq
                )
            )
            let env = try ProtocolCodec.decoder.decode(
                RawWireEnvelope.self,
                from: try ProtocolCodec.encoder.encode(wire)
            )
            await receiver.handle(envelope: env)
        }

        // Poll deterministically up to 2s for MainActor counter update.
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline && receiver.packetsProcessed < 2 {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(recorded.snapshot() == packets.map(\.1))
        #expect(receiver.packetsProcessed == 2)
        #expect(receiver.lastEventSummary == "Left Click")
    }

    @Test("Accessibility denied reports trackpad_status warning back to Android and blocks injection")
    @MainActor
    func accessibilityDeniedSignalsWarningBackToAndroid() async throws {
        let router = TrackpadTestRouter()
        let recorded = RecordedTrackpadEvents()
        let receiver = WirelessTrackpadReceiver(
            router: router,
            port: 0,
            accessibilityChecker: { false },
            customEventInjector: { packet in
                recorded.append(packet)
            }
        )

        #expect(receiver.accessibilityGranted == false)

        // 1. trackpad_start must return trackpad_status with accessibilityGranted = false and guidance
        let startWire = WireEnvelope(
            deviceId: "android-pixel",
            type: .trackpadStart,
            payload: TrackpadStartPayload(udpPort: Int(DroidLinkPorts.trackpadUdpPort))
        )
        let startEnv = try ProtocolCodec.decoder.decode(
            RawWireEnvelope.self,
            from: try ProtocolCodec.encoder.encode(startWire)
        )
        await receiver.handle(envelope: startEnv)

        let statusFrames = router.snapshot().filter { $0.type == .trackpadStatus }
        #expect(!statusFrames.isEmpty)
        let status = try ProtocolCodec.decoder.decode(TrackpadStatusPayload.self, from: statusFrames[0].rawPayload)
        #expect(status.accessibilityGranted == false)
        #expect(status.guidanceMessage?.contains("Accessibility") == true)
        #expect(statusFrames[0].targetDeviceId == "android-pixel")

        // 2. trackpad_packet must NOT inject when accessibility is denied
        let moveRaw = TrackpadBinaryCodec.encode(.move(seq: 1, dx: 5, dy: 5, flags: 0))
        let packetWire = WireEnvelope(
            deviceId: "android-pixel",
            type: .trackpadPacket,
            payload: TrackpadPacketFallbackPayload(binaryBase64: moveRaw.base64EncodedString(), seq: 1)
        )
        let packetEnv = try ProtocolCodec.decoder.decode(
            RawWireEnvelope.self,
            from: try ProtocolCodec.encoder.encode(packetWire)
        )
        await receiver.handle(envelope: packetEnv)

        #expect(recorded.snapshot().isEmpty)
        #expect(receiver.packetsProcessed == 0)
    }
}
