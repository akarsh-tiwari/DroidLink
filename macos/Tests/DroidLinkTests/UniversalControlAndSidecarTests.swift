// Built with DroidLink by Vaibhav Tripathi.

import CoreGraphics
import DroidLinkCore
import Foundation
import Testing
@testable @preconcurrency import DroidLink

private final class Batch6AMockRouter: DroidLinkTransportRouter, @unchecked Sendable {
    struct RecordedMessage: Sendable {
        let type: MessageType
        let payloadData: Data
        let targetDeviceId: String?
    }

    let localDeviceId: String
    private let lock = NSLock()
    private var messages: [RecordedMessage] = []

    init(localDeviceId: String = "mac-batch6a-test") {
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

private func makeBatch6AEnvelope<P: Codable>(
    deviceId: String = "android-batch6a-peer",
    type: MessageType,
    payload: P
) throws -> RawWireEnvelope {
    let encoded = try ProtocolCodec.encoder.encode(payload)
    let dict = try ProtocolCodec.decoder.decode([String: JSONValue].self, from: encoded)
    return RawWireEnvelope(deviceId: deviceId, type: type, payload: dict)
}

@Suite("Batch 6A — Universal Control & Sidecar Wireless Second Display")
struct UniversalControlAndSidecarTests {

    // MARK: - Universal Control Edge Engine Tests

    @Test("Universal Control detects right, left, and bottom edge crossings with pressure threshold")
    func testEdgeCrossingTransitions() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)

        // Right edge
        var rightEngine = UniversalControlEdgeEngine(arrangedEdge: .right, edgeThresholdPoints: 2.0, pushPressureRequired: 16.0)
        #expect(rightEngine.evaluateLocalPointer(point: CGPoint(x: 1919, y: 540), deltaX: 8, deltaY: 0, screenBounds: screen) == nil)
        let enteredRight = rightEngine.evaluateLocalPointer(
            point: CGPoint(x: 1920, y: 540),
            deltaX: 10,
            deltaY: 0,
            screenBounds: screen,
            sessionIdFactory: { "sess-right" }
        )
        #expect(enteredRight == .entered(sessionId: "sess-right", edge: .right, normPosition: 0.5))
        #expect(rightEngine.isCaptured)

        // Left edge
        var leftEngine = UniversalControlEdgeEngine(arrangedEdge: .left, edgeThresholdPoints: 2.0, pushPressureRequired: 12.0)
        let enteredLeft = leftEngine.evaluateLocalPointer(
            point: CGPoint(x: 0, y: 270),
            deltaX: -14,
            deltaY: 0,
            screenBounds: screen,
            sessionIdFactory: { "sess-left" }
        )
        #expect(enteredLeft == .entered(sessionId: "sess-left", edge: .left, normPosition: 0.25))

        // Bottom edge
        var bottomEngine = UniversalControlEdgeEngine(arrangedEdge: .bottom, edgeThresholdPoints: 2.0, pushPressureRequired: 10.0)
        let enteredBottom = bottomEngine.evaluateLocalPointer(
            point: CGPoint(x: 960, y: 1080),
            deltaX: 0,
            deltaY: 12,
            screenBounds: screen,
            sessionIdFactory: { "sess-bottom" }
        )
        #expect(enteredBottom == .entered(sessionId: "sess-bottom", edge: .bottom, normPosition: 0.5))
    }

    @Test("Universal Control escape hotkey Ctrl+Option+Esc releases capture cleanly and clamps return point")
    func testEscapeHotkeyAndReturnClamping() {
        #expect(UniversalControlEdgeEngine.isEscapeHotkey(keyCode: 53, modifiers: [.control, .option]))
        #expect(!UniversalControlEdgeEngine.isEscapeHotkey(keyCode: 53, modifiers: [.control]))
        #expect(!UniversalControlEdgeEngine.isEscapeHotkey(keyCode: 36, modifiers: [.control, .option]))

        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        var engine = UniversalControlEdgeEngine(arrangedEdge: .right, pushPressureRequired: 5.0)
        _ = engine.evaluateLocalPointer(
            point: CGPoint(x: 1440, y: 450),
            deltaX: 10,
            deltaY: 0,
            screenBounds: screen,
            sessionIdFactory: { "sess-esc" }
        )
        #expect(engine.isCaptured)

        let exit = engine.release(reason: "escape_hotkey", normPosition: 1.5)
        #expect(exit == .exited(sessionId: "sess-esc", edge: .right, normPosition: 1.0, reason: "escape_hotkey"))
        #expect(!engine.isCaptured)
        #expect(engine.activeSessionId == nil)

        let returnPt = UniversalControlEdgeEngine.returnCursorPoint(edge: .right, normPosition: 2.0, screenBounds: screen, inset: 14.0)
        #expect(returnPt.x >= screen.minX && returnPt.x < screen.maxX)
        #expect(returnPt.y >= screen.minY && returnPt.y < screen.maxY)
    }

    // MARK: - Sidecar Dynamic dlopen Fallback & Framing Tests

    @Test("CGVirtualDisplayDynamicLoader handles missing dlopen handle and missing runtime classes gracefully")
    func testDynamicLoaderFallbackHandling() {
        let missingFrameworkLoader = CGVirtualDisplayDynamicLoader(
            openFramework: { _ in nil },
            lookupClass: { _ in nil }
        )
        let fwResult = missingFrameworkLoader.createVirtualDisplay(spec: VirtualDisplaySpec())
        if case .failure(let err) = fwResult {
            #expect(err.localizedDescription.contains("Virtual Display unavailable"))
        } else {
            Issue.record("Expected frameworkUnavailable error when dlopen returns nil")
        }

        let sentinelHandle = UnsafeMutableRawPointer(bitPattern: 0x42)!
        let missingClassesLoader = CGVirtualDisplayDynamicLoader(
            openFramework: { _ in sentinelHandle },
            lookupClass: { _ in nil }
        )
        let clsResult = missingClassesLoader.createVirtualDisplay(spec: VirtualDisplaySpec())
        if case .failure(let err) = clsResult {
            if case .runtimeClassesMissing(let missing) = err {
                #expect(missing.contains("CGVirtualDisplay"))
                #expect(missing.contains("CGVirtualDisplayDescriptor"))
            } else {
                Issue.record("Expected runtimeClassesMissing, got \(err)")
            }
        } else {
            Issue.record("Expected failure when CGVirtualDisplay runtime classes are absent")
        }
    }

    @Test("SidecarVirtualDisplayManager reports actionable fallback status when Screen Recording or CGVirtualDisplay is unavailable")
    @MainActor
    func testSidecarManagerGracefulFallbackAndStatusBroadcast() async {
        let router = Batch6AMockRouter()

        // Case 1: Screen Recording permission denied
        let deniedManager = SidecarVirtualDisplayManager(
            router: router,
            displayLoader: CGVirtualDisplayDynamicLoader(openFramework: { _ in nil }, lookupClass: { _ in nil }),
            screenRecordingProbe: { false }
        )
        deniedManager.targetDeviceIdProvider = { "tablet-peer-1" }
        let deniedStart = await deniedManager.startSession(width: 2560, height: 1600, fps: 120, codec: .hevc)
        #expect(!deniedStart)
        #expect(!deniedManager.isActive)
        #expect(deniedManager.statusError?.contains("Screen Recording") == true)
        await router.waitForMessageCount(1)
        #expect(router.snapshot().first?.type == .extDisplayStatus)

        // Case 2: Screen Recording granted, but CGVirtualDisplay runtime classes unavailable
        let router2 = Batch6AMockRouter()
        let sentinelHandle = UnsafeMutableRawPointer(bitPattern: 0x42)!
        let noSpiManager = SidecarVirtualDisplayManager(
            router: router2,
            displayLoader: CGVirtualDisplayDynamicLoader(openFramework: { _ in sentinelHandle }, lookupClass: { _ in nil }),
            screenRecordingProbe: { true }
        )
        let fallbackStart = await noSpiManager.startSession(deviceId: "ipad-peer-1", width: 1920, height: 1080, fps: 60, codec: .hevc)
        #expect(!fallbackStart)
        #expect(!noSpiManager.isActive)
        #expect(noSpiManager.statusError?.contains("CGVirtualDisplay") == true)
        await router2.waitForMessageCount(1)
        if let firstMsg = router2.snapshot().first,
           let status = try? ProtocolCodec.decoder.decode(ExtDisplayStatusPayload.self, from: firstMsg.payloadData) {
            #expect(!status.active)
            #expect(status.message?.contains("CGVirtualDisplay") == true)
        } else {
            Issue.record("Expected ExtDisplayStatusPayload fallback broadcast")
        }
    }

    @Test("SidecarFrameHeader DLE3 24-byte big-endian round-trip and Stylus Touch coordinate/tilt projection")
    func testSidecarHeaderAndStylusTiltProjection() throws {
        let header = SidecarFrameHeader(
            width: 2560,
            height: 1600,
            codec: .hevc,
            flags: SidecarFrameHeader.flagCodecConfig | SidecarFrameHeader.flagKeyframe,
            fps: 120,
            ptsUs: 98_765_432,
            payloadLength: 65_536
        )
        let encoded = header.encode()
        #expect(encoded.count == SidecarFrameHeader.byteCount)
        let decoded = SidecarFrameHeader.decode(from: encoded)
        #expect(decoded == header)

        // Verify backward-compatible decoding of legacy ExtDisplayTouchPayload without tilt/toolType
        let legacyJson = #"{"sessionId":"s1","action":"down","normX":0.5,"normY":0.25}"#
        let legacyDecoded = try ProtocolCodec.decoder.decode(ExtDisplayTouchPayload.self, from: Data(legacyJson.utf8))
        #expect(legacyDecoded.tiltX == 0.0)
        #expect(legacyDecoded.tiltY == 0.0)
        #expect(legacyDecoded.toolType == "finger")

        // Verify stylus pressure & tilt clamping onto virtual display bounds
        let stylusPayload = ExtDisplayTouchPayload(
            sessionId: "s1",
            action: "move",
            pointerId: 1,
            normX: 1.4,
            normY: -0.2,
            pressure: 1.35,
            tiltX: -1.8,
            tiltY: 0.72,
            toolType: "stylus"
        )
        let bounds = CGRect(x: 1920, y: 0, width: 2560, height: 1600)
        let projected = SidecarTouchCoordinateMapper.project(payload: stylusPayload, displayBounds: bounds)
        #expect(projected.isStylus)
        #expect(projected.point.x == CGFloat(1920 + 2559))
        #expect(projected.point.y == CGFloat(0))
        #expect(projected.pressure == 1.0)
        #expect(projected.tiltX == -1.0)
        #expect(projected.tiltY == 0.72)
    }

    @Test("UniversalControlManager handles remote uc_edge_exit cleanly")
    @MainActor
    func testUniversalControlRemoteEdgeExit() async throws {
        let router = Batch6AMockRouter()
        let manager = UniversalControlManager(router: router, arrangedEdge: .right)
        let exitPayload = UcEdgeExitPayload(sessionId: "sess-1", edge: .right, normPosition: 0.4, reason: "return_edge")
        let envelope = try makeBatch6AEnvelope(type: .ucEdgeExit, payload: exitPayload)
        await manager.handle(envelope: envelope)
        #expect(!manager.isCapturingRemote)
        #expect(manager.activeSessionId == nil)
    }
}
