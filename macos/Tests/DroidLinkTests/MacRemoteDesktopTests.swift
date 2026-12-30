// Built with DroidLink by Vaibhav Tripathi.

import CoreGraphics
import DroidLinkCore
import Foundation
import Network
import Testing
@testable @preconcurrency import DroidLink

// MARK: - Deterministic Test Doubles

private final class MockRemoteDesktopRouter: DroidLinkTransportRouter, @unchecked Sendable {
    struct RecordedMessage: Sendable {
        let type: MessageType
        let payloadData: Data
        let targetDeviceId: String?
    }

    let localDeviceId: String
    private let lock = NSLock()
    private var messages: [RecordedMessage] = []

    init(localDeviceId: String = "mac-remote-desktop-test") {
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

    func waitForMessageCount(_ expected: Int, timeoutMs: Int = 5000) async {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            if snapshot().count >= expected { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class MockDisplayTopologyProbe: DisplayTopologyProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var physicalIDs: [CGDirectDisplayID]
    private var mainID: CGDirectDisplayID
    private var boundsByID: [CGDirectDisplayID: CGRect]

    init(
        physicalIDs: [CGDirectDisplayID],
        mainID: CGDirectDisplayID = 1,
        boundsByID: [CGDirectDisplayID: CGRect] = [:]
    ) {
        self.physicalIDs = physicalIDs
        self.mainID = mainID
        self.boundsByID = boundsByID
    }

    func physicalDisplayIDs() -> [CGDirectDisplayID] {
        lock.lock()
        defer { lock.unlock() }
        return physicalIDs
    }

    func mainDisplayID() -> CGDirectDisplayID {
        lock.lock()
        defer { lock.unlock() }
        return mainID
    }

    func displayBounds(for displayID: CGDirectDisplayID) -> CGRect {
        lock.lock()
        defer { lock.unlock() }
        return boundsByID[displayID] ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
    }
}

private final class MockVirtualDisplayLoader: VirtualDisplayLoading, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (VirtualDisplaySpec) -> Result<VirtualDisplayHandle, VirtualDisplayLoadError>
    private var recordedSpecs: [VirtualDisplaySpec] = []

    init(handler: @escaping @Sendable (VirtualDisplaySpec) -> Result<VirtualDisplayHandle, VirtualDisplayLoadError>) {
        self.handler = handler
    }

    func createVirtualDisplay(spec: VirtualDisplaySpec) -> Result<VirtualDisplayHandle, VirtualDisplayLoadError> {
        lock.lock()
        recordedSpecs.append(spec)
        lock.unlock()
        return handler(spec)
    }

    func specs() -> [VirtualDisplaySpec] {
        lock.lock()
        defer { lock.unlock() }
        return recordedSpecs
    }
}

private final class MockPowerAssertion: RemoteDesktopPowerAsserting, @unchecked Sendable {
    private let lock = NSLock()
    private var asserted: Bool = false
    private var acquireCalls: Int = 0
    private var releaseCalls: Int = 0
    private var lastReason: String?

    var isAsserted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return asserted
    }

    var acquireCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return acquireCalls
    }

    var releaseCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return releaseCalls
    }

    var acquiredReason: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastReason
    }

    @discardableResult
    func acquire(reason: String) -> Bool {
        lock.lock()
        asserted = true
        acquireCalls += 1
        lastReason = reason
        lock.unlock()
        return true
    }

    func release() {
        lock.lock()
        if asserted {
            releaseCalls += 1
        }
        asserted = false
        lock.unlock()
    }
}

private final class MockInputInjector: RemoteDesktopInputInjecting, @unchecked Sendable {
    enum RecordedEvent: Equatable, Sendable {
        case moveRel(dx: Double, dy: Double, bounds: CGRect)
        case touchAbs(normX: Double, normY: Double, bounds: CGRect)
        case mouseDown(button: Int, point: CGPoint?, clickCount: Int)
        case mouseUp(button: Int, point: CGPoint?, clickCount: Int)
        case click(button: Int, point: CGPoint?, clickCount: Int)
        case scroll(dx: Double, dy: Double)
        case key(code: UInt16, modifiers: UInt32, isDown: Bool)
        case text(String)
    }

    private let lock = NSLock()
    private var recorded: [RecordedEvent] = []

    func events() -> [RecordedEvent] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func moveRelative(dx: Double, dy: Double, displayBounds: CGRect) {
        lock.lock()
        recorded.append(.moveRel(dx: dx, dy: dy, bounds: displayBounds))
        lock.unlock()
    }

    func moveAbsoluteNormalized(normX: Double, normY: Double, displayBounds: CGRect) {
        lock.lock()
        recorded.append(.touchAbs(normX: normX, normY: normY, bounds: displayBounds))
        lock.unlock()
    }

    func mouseDown(button: Int, point: CGPoint?, clickCount: Int) {
        lock.lock()
        recorded.append(.mouseDown(button: button, point: point, clickCount: clickCount))
        lock.unlock()
    }

    func mouseUp(button: Int, point: CGPoint?, clickCount: Int) {
        lock.lock()
        recorded.append(.mouseUp(button: button, point: point, clickCount: clickCount))
        lock.unlock()
    }

    func click(button: Int, point: CGPoint?, clickCount: Int) {
        lock.lock()
        recorded.append(.click(button: button, point: point, clickCount: clickCount))
        lock.unlock()
    }

    func scroll(dx: Double, dy: Double) {
        lock.lock()
        recorded.append(.scroll(dx: dx, dy: dy))
        lock.unlock()
    }

    func keyEvent(macKeyCode: UInt16, modifiersMask: UInt32, isDown: Bool) {
        lock.lock()
        recorded.append(.key(code: macKeyCode, modifiers: modifiersMask, isDown: isDown))
        lock.unlock()
    }

    func injectUnicodeText(_ text: String) {
        lock.lock()
        recorded.append(.text(text))
        lock.unlock()
    }
}

@MainActor
private final class MockPrivacyCurtainController: PrivacyCurtainControlling {
    var isCurtainVisible: Bool = false
    var curtainWindowIDs: Set<CGWindowID> = []
    var configuredWindowIDs: Set<CGWindowID>
    var showCount: Int = 0
    var hideCount: Int = 0
    var lastExcludedVirtualDisplayID: CGDirectDisplayID?

    init(windowIDs: Set<CGWindowID> = [7001, 7002]) {
        self.configuredWindowIDs = windowIDs
    }

    func showCurtain(
        excludedVirtualDisplayID: CGDirectDisplayID?,
        onLocalEscapeRequested: @escaping @MainActor @Sendable () -> Void
    ) {
        showCount += 1
        lastExcludedVirtualDisplayID = excludedVirtualDisplayID
        curtainWindowIDs = configuredWindowIDs
        isCurtainVisible = true
    }

    func hideCurtain() {
        hideCount += 1
        curtainWindowIDs.removeAll()
        isCurtainVisible = false
    }
}

private final class MockLoginItemController: LoginItemControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var enabled: Bool

    init(enabled: Bool = false) {
        self.enabled = enabled
    }

    var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }

    func setEnabled(_ enabled: Bool) throws {
        lock.lock()
        self.enabled = enabled
        lock.unlock()
    }
}

private final class MockRemoteDesktopStreamPipeline: RemoteDesktopStreamPipelineControlling, @unchecked Sendable {
    private let lock = NSLock()
    var onFpsSample: (@Sendable (Double) -> Void)?
    var onPipelineError: (@Sendable (String) -> Void)?
    var onClientCountChanged: (@Sendable (Int) -> Void)?

    private var _lastPort: UInt16?
    private var _lastRequireTls13: Bool = false
    private var _lastDisplayID: CGDirectDisplayID?
    private var _lastWidth: Int = 0
    private var _lastHeight: Int = 0
    private var _lastFps: Int = 0
    private var _lastExcludingWindowIDs: Set<CGWindowID> = []
    private var _stopCount: Int = 0

    var lastPort: UInt16? { lock.lock(); defer { lock.unlock() }; return _lastPort }
    var lastRequireTls13: Bool { lock.lock(); defer { lock.unlock() }; return _lastRequireTls13 }
    var lastDisplayID: CGDirectDisplayID? { lock.lock(); defer { lock.unlock() }; return _lastDisplayID }
    var lastWidth: Int { lock.lock(); defer { lock.unlock() }; return _lastWidth }
    var lastHeight: Int { lock.lock(); defer { lock.unlock() }; return _lastHeight }
    var lastFps: Int { lock.lock(); defer { lock.unlock() }; return _lastFps }
    var lastExcludingWindowIDs: Set<CGWindowID> { lock.lock(); defer { lock.unlock() }; return _lastExcludingWindowIDs }
    var stopCount: Int { lock.lock(); defer { lock.unlock() }; return _stopCount }

    func startStreamServer(
        keychain: DroidLinkKeychain,
        port: UInt16,
        requireTls13: Bool,
        clientAuthorizer: (@Sendable (NWConnection) -> Bool)?
    ) -> Bool {
        lock.lock()
        _lastPort = port
        _lastRequireTls13 = requireTls13
        lock.unlock()
        return true
    }

    func startCapture(
        displayID: CGDirectDisplayID,
        width: Int,
        height: Int,
        fps: Int,
        bitrateBps: Int,
        preferredCodec: SidecarVideoCodec,
        excludingWindowIDs: Set<CGWindowID>
    ) async -> Result<SidecarVideoCodec, Error> {
        lock.lock()
        _lastDisplayID = displayID
        _lastWidth = width
        _lastHeight = height
        _lastFps = fps
        _lastExcludingWindowIDs = excludingWindowIDs
        lock.unlock()
        return .success(preferredCodec)
    }

    func stopAll() {
        lock.lock()
        _stopCount += 1
        lock.unlock()
    }
}

private func makeRemoteDesktopEnvelope<P: Codable>(
    deviceId: String,
    type: MessageType,
    payload: P
) throws -> RawWireEnvelope {
    let encoded = try ProtocolCodec.encoder.encode(payload)
    let dict = try ProtocolCodec.decoder.decode([String: JSONValue].self, from: encoded)
    return RawWireEnvelope(deviceId: deviceId, type: type, payload: dict)
}

private func makeIsolatedDefaults() -> UserDefaults {
    let suite = "com.droidlink.tests.remotedesktop.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

// MARK: - Batch 7D-1 Test Suite

@Suite("Batch 7D-1 — Mac Remote Desktop & Headless Mac mini Mode")
struct MacRemoteDesktopTests {

    // 1. Wire round-trip, partial-JSON backward compatibility, and capability negotiation
    @Test("Wire round-trip, partial-JSON defaults, and SharedProtocolNegotiator mac_remote_desktop_v3")
    func testWireRoundTripAndCapabilityNegotiation() throws {
        #expect(DroidLinkPorts.macRemoteDesktopStreamPort == 47930)
        #expect(DroidLinkCapabilities.macRemoteDesktopV3 == "mac_remote_desktop_v3")
        #expect(DroidLinkCapabilities.defaultFullV3.contains(DroidLinkCapabilities.macRemoteDesktopV3))
        #expect(DroidLinkCapabilities.defaultIOSV2.contains(DroidLinkCapabilities.macRemoteDesktopV3))
        #expect(MessageType.macRemoteDesktopConfig.rawValue == "mac_remote_desktop_config")
        #expect(MessageType.macRemoteDesktopStatus.rawValue == "mac_remote_desktop_status")
        #expect(MessageType.macRemoteDesktopInput.rawValue == "mac_remote_desktop_input")

        // Full round-trip: Config
        let cfg = MacRemoteDesktopConfigPayload(
            sessionId: "rd-sess-1",
            enabled: true,
            displayMode: "virtual_headless",
            width: 2560,
            height: 1600,
            hiDpi: true,
            fps: 60,
            bitrateBps: 18_000_000,
            streamPort: 47930,
            codec: "hevc",
            privacyCurtainEnabled: true,
            reverseAudioRequested: true
        )
        let cfgData = try ProtocolCodec.encoder.encode(cfg)
        let cfgDecoded = try ProtocolCodec.decoder.decode(MacRemoteDesktopConfigPayload.self, from: cfgData)
        #expect(cfgDecoded == cfg)

        // Partial-JSON decoding: Config defaults
        let partialCfg = try ProtocolCodec.decoder.decode(
            MacRemoteDesktopConfigPayload.self,
            from: Data(#"{"sessionId":"legacy-rd","enabled":true}"#.utf8)
        )
        #expect(partialCfg.sessionId == "legacy-rd")
        #expect(partialCfg.enabled == true)
        #expect(partialCfg.displayMode == "auto")
        #expect(partialCfg.width == 1920)
        #expect(partialCfg.height == 1080)
        #expect(partialCfg.hiDpi == true)
        #expect(partialCfg.fps == 60)
        #expect(partialCfg.bitrateBps == 14_000_000)
        #expect(partialCfg.streamPort == 47930)
        #expect(partialCfg.codec == "hevc")
        #expect(partialCfg.privacyCurtainEnabled == false)
        #expect(partialCfg.reverseAudioRequested == false)

        // Full round-trip & partial JSON: Status
        let status = MacRemoteDesktopStatusPayload(
            sessionId: "rd-sess-1",
            active: true,
            usingVirtualDisplay: true,
            headlessDetected: true,
            physicalDisplayCount: 0,
            actualWidth: 2560,
            actualHeight: 1600,
            hiDpi: true,
            actualFps: 59.8,
            bitrateBps: 18_000_000,
            codec: "hevc",
            streamPort: 47930,
            privacyCurtainActive: false,
            powerAssertionActive: true,
            unattendedAllowed: true,
            screenRecordingGranted: true,
            accessibilityGranted: true,
            message: "Headless Virtual Display Live",
            fallbackGuidance: nil
        )
        let statusDecoded = try ProtocolCodec.decoder.decode(
            MacRemoteDesktopStatusPayload.self,
            from: try ProtocolCodec.encoder.encode(status)
        )
        #expect(statusDecoded == status)

        let partialStatus = try ProtocolCodec.decoder.decode(
            MacRemoteDesktopStatusPayload.self,
            from: Data(#"{"sessionId":"s2","active":false}"#.utf8)
        )
        #expect(partialStatus.streamPort == 47930)
        #expect(partialStatus.codec == "hevc")
        #expect(partialStatus.hiDpi == true)
        #expect(partialStatus.screenRecordingGranted == true)
        #expect(partialStatus.accessibilityGranted == true)

        // Full round-trip & partial JSON: Input
        let input = MacRemoteDesktopInputPayload(
            sessionId: "rd-sess-1",
            seq: 42,
            kind: "key",
            dx: 0.0,
            dy: 0.0,
            normX: 0.5,
            normY: 0.5,
            button: 0,
            clickCount: 1,
            isDown: true,
            macKeyCode: Int(MacKeyCodes.keySpace),
            modifiersMask: Int(MacKeyModifiers.command.rawValue),
            text: nil
        )
        let inputDecoded = try ProtocolCodec.decoder.decode(
            MacRemoteDesktopInputPayload.self,
            from: try ProtocolCodec.encoder.encode(input)
        )
        #expect(inputDecoded == input)

        let partialInput = try ProtocolCodec.decoder.decode(
            MacRemoteDesktopInputPayload.self,
            from: Data(#"{"sessionId":"s3","kind":"click"}"#.utf8)
        )
        #expect(partialInput.seq == 0)
        #expect(partialInput.normX == 0.5)
        #expect(partialInput.normY == 0.5)
        #expect(partialInput.button == 0)
        #expect(partialInput.clickCount == 1)

        // SharedProtocolNegotiator negotiates mac_remote_desktop_v3 across v3 peers
        let negotiated = SharedProtocolNegotiator.negotiate(
            localVersion: DroidLinkPorts.protocolMaxVersion,
            peerVersion: 3,
            localCapabilities: DroidLinkCapabilities.defaultFullV3,
            peerCapabilities: [DroidLinkCapabilities.macRemoteDesktopV3, DroidLinkCapabilities.reverseAudioV2]
        )
        #expect(negotiated.isV3)
        #expect(negotiated.supports(DroidLinkCapabilities.macRemoteDesktopV3))
    }

    // 2. Primary physical display selection vs Headless Mac mini auto-virtual HiDPI display
    @Test("Selects primary physical display when present and auto-allocates even HiDPI virtual display on headless Mac mini")
    @MainActor
    func testPhysicalVsHeadlessAutoVirtualDisplaySelection() async {
        // Case A: Physical monitor attached (ID 1)
        let physicalRouter = MockRemoteDesktopRouter()
        let physicalPipeline = MockRemoteDesktopStreamPipeline()
        let physicalLoader = MockVirtualDisplayLoader { spec in
            .success(VirtualDisplayHandle(displayID: 99, width: spec.width, height: spec.height, refreshRateHz: spec.refreshRateHz))
        }
        let physicalManager = MacRemoteDesktopManager(
            router: physicalRouter,
            defaults: makeIsolatedDefaults(),
            topologyProbe: MockDisplayTopologyProbe(physicalIDs: [1], mainID: 1),
            displayLoader: physicalLoader,
            powerAssertion: MockPowerAssertion(),
            inputInjector: MockInputInjector(),
            privacyCurtain: MockPrivacyCurtainController(),
            loginItemController: MockLoginItemController(),
            streamPipeline: physicalPipeline,
            screenRecordingProbe: { true },
            accessibilityProbe: { true }
        )

        let physicalStarted = await physicalManager.startSession(
            sessionId: "phys-1",
            deviceId: "android-1",
            displayMode: .auto,
            width: 1920,
            height: 1080,
            hiDpi: true,
            fps: 60
        )
        #expect(physicalStarted)
        #expect(physicalManager.isActive)
        #expect(!physicalManager.headlessDetected)
        #expect(!physicalManager.usingVirtualDisplay)
        #expect(physicalManager.physicalDisplayCount == 1)
        #expect(physicalPipeline.lastDisplayID == 1)
        #expect(physicalPipeline.lastPort == DroidLinkPorts.macRemoteDesktopStreamPort)
        #expect(physicalPipeline.lastRequireTls13)
        #expect(physicalLoader.specs().isEmpty)

        // Case B: Headless Mac mini (zero physical monitors) -> auto-creates even-dimension HiDPI virtual display
        let headlessRouter = MockRemoteDesktopRouter()
        let headlessPipeline = MockRemoteDesktopStreamPipeline()
        let headlessLoader = MockVirtualDisplayLoader { spec in
            .success(VirtualDisplayHandle(displayID: 4201, width: spec.width, height: spec.height, refreshRateHz: spec.refreshRateHz))
        }
        let headlessManager = MacRemoteDesktopManager(
            router: headlessRouter,
            defaults: makeIsolatedDefaults(),
            topologyProbe: MockDisplayTopologyProbe(physicalIDs: [], mainID: 0),
            displayLoader: headlessLoader,
            powerAssertion: MockPowerAssertion(),
            inputInjector: MockInputInjector(),
            privacyCurtain: MockPrivacyCurtainController(),
            loginItemController: MockLoginItemController(),
            streamPipeline: headlessPipeline,
            screenRecordingProbe: { true },
            accessibilityProbe: { true }
        )

        let headlessStarted = await headlessManager.startSession(
            sessionId: "headless-1",
            deviceId: "android-1",
            displayMode: .auto,
            width: 2561, // odd dimension -> normalized to 2560
            height: 1601, // odd dimension -> normalized to 1600
            hiDpi: true,
            fps: 60
        )
        #expect(headlessStarted)
        #expect(headlessManager.isActive)
        #expect(headlessManager.headlessDetected)
        #expect(headlessManager.usingVirtualDisplay)
        #expect(headlessManager.physicalDisplayCount == 0)
        #expect(headlessPipeline.lastDisplayID == 4201)
        #expect(headlessPipeline.lastWidth == 2560)
        #expect(headlessPipeline.lastHeight == 1600)
        #expect(headlessLoader.specs().count == 1)
        #expect(headlessLoader.specs().first?.width == 2560)
        #expect(headlessLoader.specs().first?.height == 1600)
        #expect(headlessLoader.specs().first?.scaleFactor == 2.0)
        #expect(headlessLoader.specs().first?.name == "DroidLink Headless Workstation")
    }

    // 3. Graceful headless fallback status & HDMI dummy-plug guidance
    @Test("Reports actionable headless fallback status and HDMI dummy-plug guidance when CGVirtualDisplay fails")
    @MainActor
    func testHeadlessVirtualDisplayFailureFallbackGuidance() async {
        let router = MockRemoteDesktopRouter()
        let failingLoader = MockVirtualDisplayLoader { _ in
            .failure(.runtimeClassesMissing(["CGVirtualDisplay", "CGVirtualDisplayDescriptor"]))
        }
        var auditEvents: [(String, String, String?)] = []
        let manager = MacRemoteDesktopManager(
            router: router,
            defaults: makeIsolatedDefaults(),
            topologyProbe: MockDisplayTopologyProbe(physicalIDs: [], mainID: 0),
            displayLoader: failingLoader,
            powerAssertion: MockPowerAssertion(),
            inputInjector: MockInputInjector(),
            privacyCurtain: MockPrivacyCurtainController(),
            loginItemController: MockLoginItemController(),
            streamPipeline: MockRemoteDesktopStreamPipeline(),
            screenRecordingProbe: { true },
            accessibilityProbe: { true }
        )
        manager.onAuditEvent = { cat, summary, peer in
            auditEvents.append((cat, summary, peer))
        }

        let started = await manager.startSession(
            sessionId: "headless-fail",
            deviceId: "android-mini-peer",
            displayMode: .auto,
            width: 1920,
            height: 1080
        )
        #expect(!started)
        #expect(!manager.isActive)
        #expect(manager.headlessDetected)
        #expect(manager.fallbackGuidance == MacRemoteDesktopManager.headlessFallbackGuidance)
        #expect(manager.fallbackGuidance?.contains("HDMI/USB-C EDID dummy plug") == true)
        #expect(auditEvents.contains(where: { $0.0 == "remote_desktop_headless_fallback" }))

        await router.waitForMessageCount(1)
        let sent = router.snapshot().first
        #expect(sent?.type == .macRemoteDesktopStatus)
        if let data = sent?.payloadData,
           let status = try? ProtocolCodec.decoder.decode(MacRemoteDesktopStatusPayload.self, from: data) {
            #expect(!status.active)
            #expect(status.headlessDetected)
            #expect(status.fallbackGuidance == MacRemoteDesktopManager.headlessFallbackGuidance)
        } else {
            Issue.record("Expected MacRemoteDesktopStatusPayload broadcast on headless fallback")
        }
    }

    // 4. Unattended security gate & tamper-evident PrivacyShieldManager audit log integrity
    @Test("Enforces pinned-peer verification, unattended opt-in gate, and preserves PrivacyShield audit hash chain")
    @MainActor
    func testUnattendedSecurityGateAndAuditChainIntegrity() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("droidlink_rd_security_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let trustStore = DeviceTrustStore(directory: tempDir)
        let pinnedFp = String(repeating: "a1", count: 32)
        trustStore.upsertPairedDevice(
            PairedDeviceRecord(
                deviceId: "android-pinned-1",
                deviceName: "Pixel 9 Pro",
                deviceModel: "Pixel 9 Pro",
                platform: "android",
                certFingerprint: pinnedFp,
                certPem: ""
            )
        )

        let defaults = makeIsolatedDefaults()
        let auditURL = tempDir.appendingPathComponent("audit-chain.json")
        let privacyShield = PrivacyShieldManager(defaults: defaults, auditLogURL: auditURL)
        let router = MockRemoteDesktopRouter()
        let pipeline = MockRemoteDesktopStreamPipeline()

        let manager = MacRemoteDesktopManager(
            router: router,
            trustStore: trustStore,
            defaults: defaults,
            topologyProbe: MockDisplayTopologyProbe(physicalIDs: [1], mainID: 1),
            displayLoader: MockVirtualDisplayLoader { spec in
                .success(VirtualDisplayHandle(displayID: 77, width: spec.width, height: spec.height, refreshRateHz: spec.refreshRateHz))
            },
            powerAssertion: MockPowerAssertion(),
            inputInjector: MockInputInjector(),
            privacyCurtain: MockPrivacyCurtainController(),
            loginItemController: MockLoginItemController(),
            streamPipeline: pipeline,
            screenRecordingProbe: { true },
            accessibilityProbe: { true }
        )
        manager.onAuditEvent = { cat, summary, peer in
            privacyShield.recordAudit(category: cat, summary: summary, peerDeviceId: peer)
        }

        // Default must be OFF
        #expect(!manager.allowUnattendedPinnedPeers)

        // 4A. Unpinned peer is rejected immediately
        let unpinnedConfig = MacRemoteDesktopConfigPayload(sessionId: "s-unpinned", enabled: true)
        await manager.handle(envelope: try makeRemoteDesktopEnvelope(
            deviceId: "rogue-peer-99",
            type: .macRemoteDesktopConfig,
            payload: unpinnedConfig
        ))
        #expect(!manager.isActive)
        await router.waitForMessageCount(1)
        if let msg = router.snapshot().last,
           let status = try? ProtocolCodec.decoder.decode(MacRemoteDesktopStatusPayload.self, from: msg.payloadData) {
            #expect(!status.active)
            #expect(status.message == MacRemoteDesktopManager.unpinnedRejectedMessage)
        } else {
            Issue.record("Expected rejection status for unpinned peer")
        }

        // 4B. Pinned peer blocked while allowUnattendedPinnedPeers == false
        let pinnedConfigOff = MacRemoteDesktopConfigPayload(sessionId: "s-blocked", enabled: true)
        await manager.handle(envelope: try makeRemoteDesktopEnvelope(
            deviceId: "android-pinned-1",
            type: .macRemoteDesktopConfig,
            payload: pinnedConfigOff
        ))
        #expect(!manager.isActive)
        await router.waitForMessageCount(2)
        if let msg = router.snapshot().last,
           let status = try? ProtocolCodec.decoder.decode(MacRemoteDesktopStatusPayload.self, from: msg.payloadData) {
            #expect(!status.active)
            #expect(!status.unattendedAllowed)
            #expect(status.message == MacRemoteDesktopManager.unattendedDisabledMessage)
        } else {
            Issue.record("Expected unattended-off status for pinned peer")
        }

        // 4C. Enable unattended opt-in -> pinned peer starts hands-free
        manager.allowUnattendedPinnedPeers = true
        let pinnedConfigOn = MacRemoteDesktopConfigPayload(sessionId: "s-allowed", enabled: true)
        await manager.handle(envelope: try makeRemoteDesktopEnvelope(
            deviceId: "android-pinned-1",
            type: .macRemoteDesktopConfig,
            payload: pinnedConfigOn
        ))
        #expect(manager.isActive)
        #expect(manager.activeSessionId == "s-allowed")

        // Verify all expected audit categories and intact SHA-256 hash chain
        let categories = Set(privacyShield.auditLog.allEntries().map(\.category))
        #expect(categories.contains("remote_desktop_denied"))
        #expect(categories.contains("remote_desktop_blocked_unattended_off"))
        #expect(categories.contains("remote_desktop_policy"))
        #expect(categories.contains("remote_desktop_unattended_start"))
        #expect(privacyShield.auditLog.verifyChainIntegrity())
    }

    // 5. Scoped IOPMAssertion acquisition & immediate release on stop and disconnect
    @Test("Acquires scoped IOPMAssertion on session start and releases immediately on stopSession and disconnect")
    @MainActor
    func testScopedPowerAssertionLifecycle() async {
        let power = MockPowerAssertion()
        let manager = MacRemoteDesktopManager(
            router: MockRemoteDesktopRouter(),
            defaults: makeIsolatedDefaults(),
            topologyProbe: MockDisplayTopologyProbe(physicalIDs: [1], mainID: 1),
            displayLoader: MockVirtualDisplayLoader { _ in .failure(.creationFailed("unused")) },
            powerAssertion: power,
            inputInjector: MockInputInjector(),
            privacyCurtain: MockPrivacyCurtainController(),
            loginItemController: MockLoginItemController(),
            streamPipeline: MockRemoteDesktopStreamPipeline(),
            screenRecordingProbe: { true },
            accessibilityProbe: { true }
        )

        #expect(!power.isAsserted)
        #expect(!manager.powerAssertionActive)

        let started1 = await manager.startSession(sessionId: "pwr-1", deviceId: "android-1")
        #expect(started1)
        #expect(power.isAsserted)
        #expect(power.acquireCount == 1)
        #expect(manager.powerAssertionActive)

        manager.stopSession(notifyPeer: true)
        #expect(!power.isAsserted)
        #expect(power.releaseCount == 1)
        #expect(!manager.powerAssertionActive)

        let started2 = await manager.startSession(sessionId: "pwr-2", deviceId: "android-1")
        #expect(started2)
        #expect(power.isAsserted)
        #expect(power.acquireCount == 2)

        manager.handlePeerDisconnected()
        #expect(!power.isAsserted)
        #expect(power.releaseCount == 2)
        #expect(!manager.powerAssertionActive)
    }

    // 6. Privacy Curtain window ID exclusion set & guaranteed teardown
    @Test("Passes Privacy Curtain window IDs to ScreenCaptureKit filter and tears down curtain on session end")
    @MainActor
    func testPrivacyCurtainWindowExclusionAndTeardown() async {
        let curtain = MockPrivacyCurtainController(windowIDs: [7001, 7002])
        let pipeline = MockRemoteDesktopStreamPipeline()
        let manager = MacRemoteDesktopManager(
            router: MockRemoteDesktopRouter(),
            defaults: makeIsolatedDefaults(),
            topologyProbe: MockDisplayTopologyProbe(physicalIDs: [1], mainID: 1),
            displayLoader: MockVirtualDisplayLoader { _ in .failure(.creationFailed("unused")) },
            powerAssertion: MockPowerAssertion(),
            inputInjector: MockInputInjector(),
            privacyCurtain: curtain,
            loginItemController: MockLoginItemController(),
            streamPipeline: pipeline,
            screenRecordingProbe: { true },
            accessibilityProbe: { true }
        )

        let started = await manager.startSession(
            sessionId: "curtain-1",
            deviceId: "android-1",
            privacyCurtainEnabled: true
        )
        #expect(started)
        #expect(curtain.isCurtainVisible)
        #expect(manager.privacyCurtainActive)
        #expect(pipeline.lastExcludingWindowIDs == Set<CGWindowID>([7001, 7002]))

        manager.stopSession(notifyPeer: false)
        #expect(!curtain.isCurtainVisible)
        #expect(!manager.privacyCurtainActive)
        #expect(curtain.hideCount >= 1)
        #expect(pipeline.stopCount >= 1)
    }

    // 7. Input mapper & mock RemoteDesktopInputInjecting verification
    @Test("Maps and dispatches relative clamping, direct touch, L/R/M clicks, drag, scroll, Cmd+Space, Cmd+Tab, and text")
    @MainActor
    func testInputMapperAndInjectorDispatch() async throws {
        let bounds = CGRect(x: 1920, y: 0, width: 2560, height: 1440)

        // Pure coordinate mapper clamping & projection
        let clampedMin = MacRemoteDesktopInputMapper.applyRelativeMove(
            from: CGPoint(x: 1930, y: 10),
            dx: -200,
            dy: -50,
            within: bounds
        )
        #expect(clampedMin == CGPoint(x: 1920, y: 0))

        let clampedMax = MacRemoteDesktopInputMapper.applyRelativeMove(
            from: CGPoint(x: 4470, y: 1430),
            dx: 200,
            dy: 200,
            within: bounds
        )
        #expect(clampedMax == CGPoint(x: 1920 + 2559, y: 1439))

        let projected = MacRemoteDesktopInputMapper.projectNormalized(normX: 0.5, normY: 0.25, within: bounds)
        #expect(projected.x == 1920.0 + 0.5 * 2559.0)
        #expect(projected.y == 0.25 * 1439.0)

        let cmdFlags = MacRemoteDesktopInputMapper.cgEventFlags(fromModifiersMask: MacKeyModifiers.command.rawValue)
        #expect(cmdFlags.contains(.maskCommand))
        #expect(!cmdFlags.contains(.maskShift))

        // End-to-end envelope dispatch through MacRemoteDesktopManager
        let injector = MockInputInjector()
        let manager = MacRemoteDesktopManager(
            router: MockRemoteDesktopRouter(),
            defaults: makeIsolatedDefaults(),
            topologyProbe: MockDisplayTopologyProbe(physicalIDs: [1], mainID: 1, boundsByID: [1: bounds]),
            displayLoader: MockVirtualDisplayLoader { _ in .failure(.creationFailed("unused")) },
            powerAssertion: MockPowerAssertion(),
            inputInjector: injector,
            privacyCurtain: MockPrivacyCurtainController(),
            loginItemController: MockLoginItemController(),
            streamPipeline: MockRemoteDesktopStreamPipeline(),
            screenRecordingProbe: { true },
            accessibilityProbe: { true }
        )

        let started = await manager.startSession(sessionId: "in-1", deviceId: "android-1")
        #expect(started)

        let payloads: [MacRemoteDesktopInputPayload] = [
            MacRemoteDesktopInputPayload(sessionId: "in-1", seq: 1, kind: "move_rel", dx: 24, dy: -12),
            MacRemoteDesktopInputPayload(sessionId: "in-1", seq: 2, kind: "touch_abs", normX: 0.25, normY: 0.75),
            MacRemoteDesktopInputPayload(sessionId: "in-1", seq: 3, kind: "click", button: 0, clickCount: 1),
            MacRemoteDesktopInputPayload(sessionId: "in-1", seq: 4, kind: "click", button: 1, clickCount: 1),
            MacRemoteDesktopInputPayload(sessionId: "in-1", seq: 5, kind: "click", button: 2, clickCount: 1),
            MacRemoteDesktopInputPayload(sessionId: "in-1", seq: 6, kind: "mouse_down", button: 0, clickCount: 1),
            MacRemoteDesktopInputPayload(sessionId: "in-1", seq: 7, kind: "move_rel", dx: 80, dy: 40),
            MacRemoteDesktopInputPayload(sessionId: "in-1", seq: 8, kind: "mouse_up", button: 0, clickCount: 1),
            MacRemoteDesktopInputPayload(sessionId: "in-1", seq: 9, kind: "scroll", dx: -15, dy: 120),
            MacRemoteDesktopInputPayload(
                sessionId: "in-1",
                seq: 10,
                kind: "key",
                isDown: true,
                macKeyCode: Int(MacKeyCodes.keySpace),
                modifiersMask: Int(MacKeyModifiers.command.rawValue)
            ),
            MacRemoteDesktopInputPayload(
                sessionId: "in-1",
                seq: 11,
                kind: "key",
                isDown: true,
                macKeyCode: Int(MacKeyCodes.keyTab),
                modifiersMask: Int(MacKeyModifiers.command.rawValue)
            ),
            MacRemoteDesktopInputPayload(sessionId: "in-1", seq: 12, kind: "text", text: "Hello Mac mini!")
        ]

        for payload in payloads {
            await manager.handle(envelope: try makeRemoteDesktopEnvelope(
                deviceId: "android-1",
                type: .macRemoteDesktopInput,
                payload: payload
            ))
        }

        let events = injector.events()
        #expect(events.count == 12)
        #expect(events[0] == .moveRel(dx: 24, dy: -12, bounds: bounds))
        #expect(events[1] == .touchAbs(normX: 0.25, normY: 0.75, bounds: bounds))
        #expect(events[2] == .click(button: 0, point: nil, clickCount: 1))
        #expect(events[3] == .click(button: 1, point: nil, clickCount: 1))
        #expect(events[4] == .click(button: 2, point: nil, clickCount: 1))
        #expect(events[5] == .mouseDown(button: 0, point: nil, clickCount: 1))
        #expect(events[6] == .moveRel(dx: 80, dy: 40, bounds: bounds))
        #expect(events[7] == .mouseUp(button: 0, point: nil, clickCount: 1))
        #expect(events[8] == .scroll(dx: -15, dy: 120))
        #expect(events[9] == .key(code: MacKeyCodes.keySpace, modifiers: MacKeyModifiers.command.rawValue, isDown: true))
        #expect(events[10] == .key(code: MacKeyCodes.keyTab, modifiers: MacKeyModifiers.command.rawValue, isDown: true))
        #expect(events[11] == .text("Hello Mac mini!"))
    }

    // 8. Tailscale / Mesh VPN validation respecting LAN-Only Strict Mode without altering isPrivateLANIPv4
    @Test("Validation.isDirectContinuityPeerIPv4 permits Tailscale CGNAT when lanOnlyStrict is false and blocks when true")
    func testTailscaleDirectContinuityValidationAndLanOnlyInvariant() {
        #expect(Validation.isDirectContinuityPeerIPv4("100.64.12.34", lanOnlyStrict: false))
        #expect(!Validation.isDirectContinuityPeerIPv4("100.64.12.34", lanOnlyStrict: true))
        #expect(!Validation.isPrivateLANIPv4("100.64.12.34"))

        #expect(Validation.isDirectContinuityPeerIPv4("192.168.1.42", lanOnlyStrict: false))
        #expect(Validation.isDirectContinuityPeerIPv4("192.168.1.42", lanOnlyStrict: true))
        #expect(Validation.isDirectContinuityPeerIPv4("127.0.0.1", lanOnlyStrict: false))
        #expect(Validation.isDirectContinuityPeerIPv4("127.0.0.1", lanOnlyStrict: true))

        #expect(!Validation.isDirectContinuityPeerIPv4("8.8.8.8", lanOnlyStrict: false))
        #expect(!Validation.isDirectContinuityPeerIPv4("8.8.8.8", lanOnlyStrict: true))
    }
}
