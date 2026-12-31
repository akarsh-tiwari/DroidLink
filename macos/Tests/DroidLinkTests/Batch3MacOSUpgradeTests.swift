// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Foundation
import Testing
@testable @preconcurrency import DroidLink

// MARK: - Deterministic Test Helpers

private final class Batch3MockRouter: DroidLinkTransportRouter, @unchecked Sendable {
    struct RecordedMessage: Sendable {
        let type: MessageType
        let payloadData: Data
        let targetDeviceId: String?
    }

    let localDeviceId: String
    private let lock = NSLock()
    private var messages: [RecordedMessage] = []

    init(localDeviceId: String = "mac-test-device") {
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

    func waitForMessageCount(_ expected: Int, timeoutMs: Int = 1000) async {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            if snapshot().count >= expected {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ value: T) {
        self.storage = value
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func set(_ value: T) {
        lock.lock()
        storage = value
        lock.unlock()
    }

    func mutate(_ transform: (inout T) -> Void) {
        lock.lock()
        transform(&storage)
        lock.unlock()
    }
}

private func makeEnvelope<P: Codable>(
    deviceId: String = "android-peer-1",
    type: MessageType,
    payload: P
) throws -> RawWireEnvelope {
    let encoded = try ProtocolCodec.encoder.encode(payload)
    let dict = try ProtocolCodec.decoder.decode([String: JSONValue].self, from: encoded)
    return RawWireEnvelope(deviceId: deviceId, type: type, payload: dict)
}

private func makeTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// MARK: - [OPT-2] Event-Driven USB Direct, NWPathMonitor & Zero Idle Polling

@Test func opt2EventDrivenUsbAndNetworkMonitorsAndZeroIdleHeartbeat() async throws {
    let usbEvents = LockedBox<[Bool]>([])
    let usbMonitor = MacUsbDeviceMonitor()
    usbMonitor.onUsbTopologyChanged = { attached in
        usbEvents.mutate { $0.append(attached) }
    }
    usbMonitor.simulateUsbEvent(attached: true)
    usbMonitor.simulateUsbEvent(attached: false)
    let usbDeadline = Date().addingTimeInterval(2.0)
    while usbEvents.get().count < 2 && Date() < usbDeadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(usbEvents.get() == [true, false])

    let pathEvents = LockedBox<[MacNetworkPathMonitor.Snapshot]>([])
    let pathMonitor = MacNetworkPathMonitor()
    pathMonitor.onNetworkPathChanged = { snap in
        pathEvents.mutate { $0.append(snap) }
    }
    let snap1 = MacNetworkPathMonitor.Snapshot(isSatisfied: true, localIPv4s: ["192.168.1.42"], isExpensive: false)
    let snap2 = MacNetworkPathMonitor.Snapshot(isSatisfied: true, localIPv4s: ["192.168.2.15"], isExpensive: false)
    pathMonitor.simulatePathChange(snap1)
    pathMonitor.simulatePathChange(snap1) // Duplicate should be coalesced
    pathMonitor.simulatePathChange(snap2)
    let pathDeadline = Date().addingTimeInterval(2.0)
    while pathEvents.get().count < 2 && Date() < pathDeadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(pathEvents.get() == [snap1, snap2])

    let tempDir = try makeTempDir("droidlink_opt2_session")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let kc = DroidLinkKeychain(customStorageDirectory: tempDir)
    let session = DroidLinkSessionManager(keychain: kc)
    #expect(!session.isHeartbeatTimerRunning)
    session.updateHeartbeatInterval(ms: 30_000)
    try? await Task.sleep(for: .milliseconds(40))
    #expect(!session.isHeartbeatTimerRunning)
    #expect(DroidLinkPorts.usbWsPort == 47931)
    #expect(DroidLinkProtocol.usbForwardedControlPort == 47931)
    #expect(DroidLinkProtocol.usbForwardedTransferPort == 47932)
}

// MARK: - [OPT-4] Bounded 15s Burst Discovery, Connected Standby & Sleep Pause

@Test func opt4DiscoveryBurstStandbyAndDisplaySleepGating() async {
    let discovery = DroidLinkDiscovery(
        localDeviceId: "mac-local-opt4",
        observeSystemEvents: false,
        enableNetworkIO: false,
        burstDurationSeconds: 0.25
    )

    discovery.start()
    #expect(discovery.isBurstActive)
    #expect(discovery.lastBurstReason == "launch")
    #expect(discovery.burstTriggerCount == 1)

    // Connected standby immediately stops burst timers
    discovery.setConnectedStandby(true)
    #expect(discovery.isConnectedStandby)
    #expect(!discovery.isBurstActive)

    // Disconnecting triggers a fresh bounded burst
    discovery.setConnectedStandby(false)
    #expect(!discovery.isConnectedStandby)
    #expect(discovery.isBurstActive)
    #expect(discovery.lastBurstReason == "peer_disconnected")

    // Display/system sleep pauses discovery completely
    discovery.setSystemOrDisplaySleeping(true)
    #expect(discovery.isPausedForSleep)
    #expect(!discovery.isBurstActive)

    // Display wake resumes bounded discovery burst
    discovery.setSystemOrDisplaySleeping(false)
    #expect(!discovery.isPausedForSleep)
    #expect(discovery.isBurstActive)
    #expect(discovery.lastBurstReason == "display_wake")

    // Bounded burst automatically terminates after burstDurationSeconds
    let burstDeadline = Date().addingTimeInterval(3.0)
    while discovery.isBurstActive && Date() < burstDeadline {
        try? await Task.sleep(for: .milliseconds(20))
    }
    #expect(!discovery.isBurstActive)

    discovery.stop()
}

// MARK: - [OPT-5] Clipboard Gating, BLE 2 Hz Coalescing & Lazy PruneTimer Lifecycle

@MainActor
@Test func opt5ClipboardGatingAndBleRssiCoalescingAndPruneLifecycle() throws {
    let clip = ClipboardSyncManager(observeSystemEvents: false)
    clip.startMonitoring()
    // Disconnected -> pasteboard timer MUST NOT run
    #expect(!clip.isPollingTimerActive)

    clip.setConnectionActive(true)
    #expect(clip.isPollingTimerActive)
    #expect(clip.lastScheduledInterval == 1.2)
    #expect(clip.lastScheduledTolerance == 0.4)

    // Display sleep halts pasteboard timer immediately
    clip.setDisplayAwake(false)
    #expect(!clip.isPollingTimerActive)

    // Display wake resumes pasteboard timer while connected & enabled
    clip.setDisplayAwake(true)
    #expect(clip.isPollingTimerActive)

    // Disabling clipboard sync halts timer
    clip.isEnabled = false
    #expect(!clip.isPollingTimerActive)
    clip.stopMonitoring()

    // CoreBluetooth RSSI coalescer caps duplicate samples to max 2 Hz (0.5s) per peer
    let coalescer = BleRssiCoalescer(minIntervalSeconds: 0.5)
    #expect(coalescer.shouldAccept(peerKey: "peer-a", now: 100.0))
    #expect(!coalescer.shouldAccept(peerKey: "peer-a", now: 100.2))
    #expect(!coalescer.shouldAccept(peerKey: "peer-a", now: 100.49))
    #expect(coalescer.shouldAccept(peerKey: "peer-a", now: 100.51))
    #expect(coalescer.shouldAccept(peerKey: "peer-b", now: 100.1))

    // BleProximityEngine keeps pruneTimer stopped when tracked peer map is empty
    let tempDir = try makeTempDir("droidlink_opt5_ble")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let kc = DroidLinkKeychain(customStorageDirectory: tempDir)
    let localFp = try kc.ensureIdentity().fingerprint
    let peerFp = String(repeating: "AB", count: 32)
    let engine = BleProximityEngine(keychain: kc, observeSystemEvents: false)

    #expect(engine.pairedPeerCount == 0)
    #expect(!engine.isPruneTimerActive)

    kc.saveTrustedDevice(TrustedAndroidDevice(
        deviceId: "android-opt5",
        name: "Pixel 9 Pro",
        model: "Pixel 9 Pro",
        certFingerprint: peerFp,
        lastKnownIP: "192.168.1.50",
        controlPort: 47921,
        transferPort: 47922,
        pairedAt: Date(),
        lastSeenAt: Date()
    ))
    engine.refreshPairedPeers()
    #expect(engine.pairedPeerCount == 1)
    #expect(!engine.isPruneTimerActive)

    let nowSec: Int64 = 1_750_000_000
    let inbound = DroidLinkBleSpec.generateEphemeralPayload(
        localFingerprint: peerFp,
        peerFingerprint: localFp,
        epochSeconds: nowSec
    )
    engine.processDiscoveredAdvertisement(
        serviceData: inbound,
        localName: nil,
        rssiDbm: -64,
        now: TimeInterval(nowSec)
    )
    #expect(engine.activeTrackedPeerCount == 1)
    #expect(engine.isPruneTimerActive)

    // Pruning stale peers empties tracked map and stops pruneTimer
    let pruned = engine.pruneStalePeersNow(now: TimeInterval(nowSec) + 10.0)
    #expect(pruned.contains("android-opt5"))
    #expect(engine.activeTrackedPeerCount == 0)
    #expect(!engine.isPruneTimerActive)

    engine.setDisplayAwake(false)
    #expect(!engine.isDisplayAwake)
    #expect(!engine.isScanningActive)
    #expect(!engine.isAdvertisingActive)

    engine.applyEcoPolicy(EcoPowerStateMachine.policy(for: .awayDeepSleep, profile: .ultraEco))
    engine.stop()
}

// MARK: - [FIX-1] Compact 31-Byte BLE Beacons, Multi-Peer Rotation & ServiceData + LocalName Parsing

@MainActor
@Test func fix1BleCompact31ByteBeaconRotationAndDualParsing() throws {
    let tempDir = try makeTempDir("droidlink_fix1_ble")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let kc = DroidLinkKeychain(customStorageDirectory: tempDir)
    let localFp = try kc.ensureIdentity().fingerprint

    let alphaFp = String(repeating: "11", count: 32)
    let betaFp = String(repeating: "22", count: 32)
    kc.saveTrustedDevice(TrustedAndroidDevice(
        deviceId: "peer-alpha",
        name: "Pixel Alpha",
        model: "Pixel",
        certFingerprint: alphaFp,
        lastKnownIP: "192.168.1.21",
        controlPort: 47921,
        transferPort: 47922,
        pairedAt: Date(),
        lastSeenAt: Date()
    ))
    kc.saveTrustedDevice(TrustedAndroidDevice(
        deviceId: "peer-beta",
        name: "Galaxy Beta",
        model: "Galaxy",
        certFingerprint: betaFp,
        lastKnownIP: "192.168.1.22",
        controlPort: 47921,
        transferPort: 47922,
        pairedAt: Date(),
        lastSeenAt: Date()
    ))

    let engine = BleProximityEngine(keychain: kc, observeSystemEvents: false)
    let epoch: Int64 = 1_750_000_900

    let slot1 = try #require(engine.nextScheduledAdvertisement(epochSeconds: epoch))
    let slot2 = try #require(engine.nextScheduledAdvertisement(epochSeconds: epoch))

    // Rotates across ALL paired peers rather than pinning only the first
    #expect(slot1.peer.peerId != slot2.peer.peerId)
    #expect(Set([slot1.peer.peerId, slot2.peer.peerId]) == Set(["peer-alpha", "peer-beta"]))

    // Compact "DL:<22-char>" fits inside 31-byte legacy BLE advertisement packet (2-byte AD header + 25 bytes = 27 <= 31)
    #expect(slot1.compactLocalName.hasPrefix("DL:"))
    #expect(slot1.compactLocalName.utf8.count == 25)
    #expect(2 + slot1.compactLocalName.utf8.count <= DroidLinkBleSpec.maxBleLegacyAdvPayloadBytes)
    #expect(slot2.compactLocalName.hasPrefix("DL:"))
    #expect(slot2.compactLocalName.utf8.count == 25)

    // Verify matching against the second peer via LocalName AND via ServiceData
    var matchedPeers: [String] = []
    engine.onVerifiedPeerRssi = { peerId, _, _ in
        matchedPeers.append(peerId)
    }

    let betaInbound = DroidLinkBleSpec.generateEphemeralPayload(
        localFingerprint: betaFp,
        peerFingerprint: localFp,
        epochSeconds: epoch
    )
    let betaCompactName = DroidLinkBleSpec.encodeCompactLocalName(betaInbound)

    engine.processDiscoveredAdvertisement(
        serviceData: nil,
        localName: betaCompactName,
        rssiDbm: -60,
        now: TimeInterval(epoch)
    )
    engine.processDiscoveredAdvertisement(
        serviceData: betaInbound,
        localName: nil,
        rssiDbm: -58,
        now: TimeInterval(epoch) + 1.0
    )

    #expect(matchedPeers == ["peer-beta", "peer-beta"])
    engine.stop()
}

// MARK: - [FIX-2] Trust Store Consolidation & Compact dl2:// QR Pairing URI

@MainActor
@Test func fix2TrustStoreKeychainSyncAndCompactDl2QrUri() throws {
    let kcDir = try makeTempDir("droidlink_fix2_kc")
    let tsDir = try makeTempDir("droidlink_fix2_ts")
    defer {
        try? FileManager.default.removeItem(at: kcDir)
        try? FileManager.default.removeItem(at: tsDir)
    }

    let kc = DroidLinkKeychain(customStorageDirectory: kcDir)
    let trustStore = DeviceTrustStore(directory: tsDir)
    trustStore.attachKeychainSync(kc)

    let fp1 = String(repeating: "AA", count: 32)
    kc.saveTrustedDevice(TrustedAndroidDevice(
        deviceId: "pixel-9",
        name: "Pixel 9",
        model: "Pixel 9",
        certFingerprint: fp1,
        lastKnownIP: "192.168.1.44",
        controlPort: 47921,
        transferPort: 47922,
        pairedAt: Date(),
        lastSeenAt: Date()
    ))
    trustStore.syncFromKeychain(kc)
    #expect(trustStore.device(for: "pixel-9")?.certFingerprint == fp1.lowercased())

    let fp2 = String(repeating: "bb", count: 32)
    trustStore.upsertPairedDevice(PairedDeviceRecord(
        deviceId: "galaxy-s25",
        deviceName: "Galaxy S25",
        deviceModel: "SM-S931B",
        platform: "android",
        certFingerprint: fp2,
        certPem: "",
        lastKnownIp: "192.168.1.55"
    ))
    #expect(kc.trustedDevice(byId: "galaxy-s25")?.certFingerprint == fp2.uppercased())

    trustStore.unpair(deviceId: "pixel-9")
    #expect(trustStore.device(for: "pixel-9") == nil)
    #expect(kc.trustedDevice(byId: "pixel-9") == nil)

    // Verify canonical dl2:// QR pairing URI with full 64-hex SHA-256 DER fingerprint
    let session = DroidLinkSessionManager(keychain: kc)
    let identity = try kc.ensureIdentity()
    let uri = try session.buildCompactQRURI(hosts: ["192.168.1.44", "10.0.0.5"])
    #expect(uri.hasPrefix("dl2://"))
    let decoded = try CompactQRPayload.decodeURI(uri)
    #expect(decoded.v == DroidLinkPorts.protocolVersion)
    #expect(decoded.id == kc.localDeviceId)
    #expect(decoded.fp.caseInsensitiveCompare(identity.fingerprint) == .orderedSame)
    #expect(decoded.h == ["192.168.1.44", "10.0.0.5"])
}

// MARK: - [FIX-3] Zero-ADB Wireless FileBrowser Listing & Send Routing

@MainActor
@Test func fix3FileBrowserZeroAdbWirelessVfsListingAndSend() async {
    let browser = FileBrowser()
    browser.findPhone = { (nil, [], nil) }
    browser.isContinuityConnectedProvider = { true }
    browser.wirelessListFolder = { folder in
        let response = FsListResponsePayload(
            requestId: "vfs-req-1",
            path: folder.path,
            entries: [
                VfsEntryItem(
                    name: "QuarterlyReport.pdf",
                    path: "\(folder.path)/QuarterlyReport.pdf",
                    isDirectory: false,
                    sizeBytes: 24_576,
                    modifiedMs: 1_750_000_000_000
                ),
                VfsEntryItem(
                    name: ".nomedia",
                    path: "\(folder.path)/.nomedia",
                    isDirectory: false,
                    sizeBytes: 0,
                    modifiedMs: 1_750_000_000_000
                )
            ]
        )
        return FolderListing.from(vfsResponse: response)
    }

    var sentURLs: [URL] = []
    browser.wirelessSendFiles = { urls in
        sentURLs.append(contentsOf: urls)
    }

    browser.reload()
    let browserDeadline = Date().addingTimeInterval(3.0)
    while browser.isLoading && Date() < browserDeadline {
        try? await Task.sleep(for: .milliseconds(15))
    }

    #expect(browser.isUsingWirelessVfs)
    #expect(browser.linkLine == "DroidLink Wireless mTLS")
    #expect(browser.notice == nil)
    #expect(browser.files.count == 1)
    #expect(browser.files.first?.name == "QuarterlyReport.pdf")

    let sampleURL = URL(fileURLWithPath: "/tmp/droidlink_test_upload.txt")
    browser.send([sampleURL])
    #expect(sentURLs == [sampleURL])
    #expect(browser.resultLine?.contains("Wireless mTLS") == true)
}

// MARK: - [FIX-4] Focus Shortcuts Verification & 1-Click Guided Installer

@MainActor
@Test func fix4FocusShortcutsVerificationAndGuidedInstaller() async throws {
    let router = Batch3MockRouter()
    let installedList = LockedBox<[String]>(["Morning Routine"])
    let runHistory = LockedBox<[Bool]>([])
    let openedURLs = LockedBox<[URL]>([])

    let module = SystemSyncModule(
        router: router,
        shortcutRunner: { enabled in runHistory.mutate { $0.append(enabled) } },
        shortcutLister: { installedList.get() },
        shortcutInstaller: { url in
            openedURLs.mutate { $0.append(url) }
            return true
        }
    )

    let initialStatus = module.refreshFocusShortcutStatus()
    #expect(initialStatus == .missing(missingNames: [SystemSyncModule.focusOnShortcutName, SystemSyncModule.focusOffShortcutName]))

    // Incoming DND toggle MUST NOT invoke missing Focus Shortcut
    let dndOn = try makeEnvelope(type: .dndSet, payload: DndSetPayload(enabled: true, mode: "priority"))
    await module.handle(envelope: dndOn)
    #expect(runHistory.get().isEmpty)

    // 1-click guided Shortcut generator creates 2 valid Apple Shortcuts XML plists
    let tempDir = try makeTempDir("droidlink_fix4_shortcuts")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let generated = try module.generateAndInstallFocusShortcuts(in: tempDir)
    #expect(generated.count == 2)
    #expect(openedURLs.get().count == 2)
    for url in generated {
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        let actions = plist?["WFWorkflowActions"] as? [[String: Any]]
        #expect(actions?.first?["WFWorkflowActionIdentifier"] as? String == "is.workflow.actions.dnd.set")
    }

    // Once user imports shortcuts and verifies, Phone -> Mac DND invokes runner
    installedList.set([SystemSyncModule.focusOnShortcutName, SystemSyncModule.focusOffShortcutName])
    #expect(module.refreshFocusShortcutStatus() == .ready)

    let dndOff = try makeEnvelope(type: .dndSet, payload: DndSetPayload(enabled: false, mode: "off"))
    await module.handle(envelope: dndOff)
    #expect(runHistory.get() == [false])
}

// MARK: - [FIX-6] Protocol V2 Notification Actions, Call Controls & Dual-SIM SMS

@MainActor
@Test func fix6ProtocolV2NotificationActionsAndDualSimSmsAndCallControls() async throws {
    let router = Batch3MockRouter()
    let tempDir = try makeTempDir("droidlink_fix6_notif")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let notifModule = NotificationSyncModule(router: router, directory: tempDir)
    notifModule.sendInlineReply(deviceId: "android-1", notificationKey: "notif-k1", actionId: "act-reply", replyText: "On my way!")
    notifModule.triggerNotificationAction(deviceId: "android-1", notificationKey: "notif-k1", actionId: "act-mark-read")
    notifModule.dismissNotification(deviceId: "android-1", notificationKey: "notif-k1", packageName: "com.whatsapp")

    await router.waitForMessageCount(3)
    let notifMsgs = router.snapshot()
    #expect(notifMsgs.count >= 3)
    let notifTypes = Set(notifMsgs.map(\.type))
    #expect(notifTypes.contains(.notificationReply))
    #expect(notifTypes.contains(.notificationAction))
    #expect(notifTypes.contains(.notificationDismiss))

    let smsRouter = Batch3MockRouter()
    let smsCall = SmsAndCallModule(router: smsRouter)
    smsCall.selectedSimSlot = 1 // Dual-SIM Slot 2
    smsCall.sendSms(deviceId: "android-1", address: "+15551234567", body: "Hello from SIM 2", threadId: "thread-7")
    smsCall.performCallControl(deviceId: "android-1", callId: "call-42", command: .answer)
    smsCall.performCallControl(deviceId: "android-1", callId: "call-42", command: .decline(rejectSms: "In a meeting"))
    smsCall.performCallControl(deviceId: "android-1", callId: "call-42", command: .mute(true))
    smsCall.performCallControl(deviceId: "android-1", callId: "call-42", command: .end)

    await smsRouter.waitForMessageCount(5)
    let commMsgs = smsRouter.snapshot()
    #expect(commMsgs.count == 5)

    let smsEntry = try #require(commMsgs.first { $0.type == .smsSend })
    let decodedSms = try ProtocolCodec.decoder.decode(SmsSendPayload.self, from: smsEntry.payloadData)
    #expect(decodedSms.simSlot == 1)
    #expect(decodedSms.body == "Hello from SIM 2")

    let declineEntry = try #require(commMsgs.first { $0.type == .callDecline })
    let decodedDecline = try ProtocolCodec.decoder.decode(CallDeclinePayload.self, from: declineEntry.payloadData)
    #expect(decodedDecline.callId == "call-42")
    #expect(decodedDecline.rejectSms == "In a meeting")

    let muteEntry = try #require(commMsgs.first { $0.type == .callMute })
    let decodedMute = try ProtocolCodec.decoder.decode(CallMutePayload.self, from: muteEntry.payloadData)
    #expect(decodedMute.muted)
}

// MARK: - [FEAT-12] Smart Eco Power Coordinator FSM & Profile Sync

@MainActor
@Test func feat12EcoPowerCoordinatorTransitionsProfilesAndWireSync() async throws {
    let suiteName = "droidlink.test.eco.\(UUID().uuidString)"
    let suite = try #require(UserDefaults(suiteName: suiteName))
    defer { suite.removePersistentDomain(forName: suiteName) }

    let nowBox = LockedBox<Int64>(1_750_000_000)
    let router = Batch3MockRouter()
    let eco = EcoPowerCoordinator(
        router: router,
        defaults: suite,
        initialProfile: .balancedAuto,
        clock: { nowBox.get() },
        observeSystemEvents: false
    )

    eco.updatePeerReachable(true)
    #expect(eco.currentState == .activeSession)

    // Inactivity >= 120s -> CONNECTED_IDLE
    let tIdle = eco.evaluate(input: EcoPowerInput(
        nowEpochSeconds: 1_750_000_200,
        hasActiveStreamOrTransfer: false,
        isScreenOn: true,
        isPeerReachable: true,
        lastUserActivityEpochSeconds: 1_750_000_000
    ))
    #expect(tIdle.to == .connectedIdle)

    // Screen off -> SCREEN_OFF_STANDBY
    let tStandby = eco.evaluate(input: EcoPowerInput(
        nowEpochSeconds: 1_750_000_210,
        hasActiveStreamOrTransfer: false,
        isScreenOn: false,
        isPeerReachable: true,
        lastUserActivityEpochSeconds: 1_750_000_000
    ))
    #expect(tStandby.to == .screenOffStandby)

    // Screen off >= 900s -> AWAY_DEEP_SLEEP
    let tDeep = eco.evaluate(input: EcoPowerInput(
        nowEpochSeconds: 1_750_001_200,
        hasActiveStreamOrTransfer: false,
        isScreenOn: false,
        isPeerReachable: true,
        lastUserActivityEpochSeconds: 1_750_000_000
    ))
    #expect(tDeep.to == .awayDeepSleep)

    // Switching profile persists to defaults and sends eco_power_config
    eco.selectProfile(.ultraEco, syncToDeviceId: "android-1")
    #expect(eco.selectedProfile == .ultraEco)
    await router.waitForMessageCount(1)
    #expect(router.snapshot().contains { $0.type == .ecoPowerConfig })

    // Remote peer status sync updates peerReportedStatus
    let remoteStatus = EcoPowerStatusPayload(
        state: EcoPowerState.connectedIdle.rawValue,
        profile: EcoPowerProfile.performance.rawValue,
        heartbeatIntervalMs: 15_000,
        bleScanIntervalMs: 3_000,
        reason: "remote_sync"
    )
    await eco.handle(envelope: try makeEnvelope(type: .ecoPowerStatus, payload: remoteStatus))
    #expect(eco.peerReportedStatus?.state == EcoPowerState.connectedIdle.rawValue)
    #expect(eco.selectedProfile == .performance)
}

// MARK: - [FEAT-18] Privacy Shield, Blackout/Blur, 60s Auto-Expire, LAN-Only & Audit Log

@MainActor
@Test func feat18PrivacyShieldBlackoutAutoExpireLanOnlyAndTamperEvidentAuditLog() async throws {
    let suiteName = "droidlink.test.privacy.\(UUID().uuidString)"
    let suite = try #require(UserDefaults(suiteName: suiteName))
    defer { suite.removePersistentDomain(forName: suiteName) }

    let tempDir = try makeTempDir("droidlink_feat18_audit")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let auditURL = tempDir.appendingPathComponent("audit.json")

    let router = Batch3MockRouter()
    var mockChangeCount = 10
    var pasteboardClears = 0
    var blackoutCallbacks: [(Bool, Bool)] = []

    let shield = PrivacyShieldManager(
        router: router,
        defaults: suite,
        auditLogURL: auditURL,
        pasteboardChangeCountProvider: { mockChangeCount },
        pasteboardClearAction: { pasteboardClears += 1 }
    )
    shield.onMirrorBlackoutChanged = { blackout, blur in
        blackoutCallbacks.append((blackout, blur))
    }

    // ConcealedType & Sensitive Android App Exclusion
    #expect(shield.shouldSuppressLocalPasteboard(typeNames: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
    #expect(!shield.shouldSuppressLocalPasteboard(typeNames: ["public.utf8-plain-text"]))
    #expect(shield.isAndroidPackageExcluded("com.x8bit.bitwarden"))
    #expect(!shield.isAndroidPackageExcluded("com.example.notes"))

    // Mirroring Privacy Blackout & Blur
    shield.setMirrorPrivacyBlackout(enabled: true, blurLocally: true, dimBrightnessPercent: 0, deviceId: "android-1")
    #expect(shield.mirrorPrivacyBlackoutActive)
    #expect(shield.mirrorPrivacyBlurActive)
    #expect(blackoutCallbacks.last?.0 == true && blackoutCallbacks.last?.1 == true)
    await router.waitForMessageCount(1)
    #expect(router.snapshot().contains { $0.type == .privacyBlackoutSet })

    // 60s Clipboard Auto-Expire clears ONLY if changeCount is unchanged
    shield.scheduleClipboardAutoExpire(expectedChangeCount: 10, seconds: 60)
    mockChangeCount = 11 // User copied something newer locally
    #expect(!shield.expireTrackedClipboardIfUnchanged())
    #expect(pasteboardClears == 0)

    shield.scheduleClipboardAutoExpire(expectedChangeCount: 11, seconds: 60)
    #expect(shield.expireTrackedClipboardIfUnchanged())
    #expect(pasteboardClears == 1)

    // LAN-Only Strict Mode + nonisolated thread-safe snapshot
    shield.lanOnlyStrictMode = true
    #expect(shield.isLanOnlyStrictModeActive)
    #expect(!shield.allowsExternalP2pProbing)
    #expect(shield.isHostAllowed("192.168.1.10"))
    #expect(shield.isHostAllowed("127.0.0.1"))
    #expect(!shield.isHostAllowed("100.64.0.5"))
    #expect(!shield.isHostAllowed("8.8.8.8"))

    // Tamper-evident SHA-256 chained Security Audit Log
    #expect(shield.verifyAuditIntegrity())
    var tampered = shield.auditLog.allEntries()
    #expect(tampered.count >= 2)
    let first = tampered[0]
    tampered[0] = SecurityAuditEntry(
        id: first.id,
        sequence: first.sequence,
        timestampMs: first.timestampMs,
        category: first.category,
        summary: "TAMPERED ENTRY",
        peerDeviceId: first.peerDeviceId,
        previousHash: first.previousHash,
        entryHash: first.entryHash
    )
    #expect(!SecurityAuditLog.verifyChain(tampered))
}

// MARK: - [FEAT-19] Smart OTP 60s Expiry, Browser Tab Handoff & Offline Queue Delivery

@MainActor
@Test func feat19SmartOtp60sExpiryBrowserTabHandoffAndOfflineQueueDelivery() async throws {
    let router = Batch3MockRouter()
    let offlineQueue = OfflineQueueCoordinator(inMemory: true)
    let continuity = ContinuityV3Manager(router: router)
    continuity.offlineQueue = offlineQueue
    continuity.isConnectedProvider = { false }

    // Sending browser tab while disconnected queues into OfflineQueueCoordinator
    let queuedOk = continuity.sendBrowserTabHandoff(
        url: "https://example.com/docs",
        title: "DroidLink Docs",
        browserName: "Safari",
        toDeviceId: "android-1"
    )
    #expect(queuedOk)
    #expect(offlineQueue.pendingCount == 1)

    // Incoming OTP capped to 60s max lifetime and expires deterministically
    let farFutureMs = Int64((Date().timeIntervalSince1970 + 180) * 1000)
    let otpPayload = OtpCodeBridgePayload(
        otpId: "otp-1",
        code: "482910",
        sender: "GitHub",
        appName: "Messages",
        expiresAtMs: farFutureMs
    )
    await continuity.handle(envelope: try makeEnvelope(type: .otpCodeBridge, payload: otpPayload))
    #expect(continuity.activeOtp?.code == "482910")
    #expect(continuity.otpSecondsRemaining > 0 && continuity.otpSecondsRemaining <= 60)

    continuity.evaluateOtpExpiration(now: Date().addingTimeInterval(65))
    #expect(continuity.activeOtp == nil)
    #expect(continuity.otpSecondsRemaining == 0)

    // Re-deliver OTP and test 1-click paste synthesizer
    await continuity.handle(envelope: try makeEnvelope(type: .otpCodeBridge, payload: otpPayload))
    var pasteInvoked = false
    continuity.pasteKeystrokeSynthesizer = {
        pasteInvoked = true
        return true
    }
    #expect(continuity.pasteActiveOtp())
    #expect(pasteInvoked)
    #expect(continuity.activeOtp == nil)

    // Incoming browser tab handoff opens URL and replies with browser_tab_ack
    var openedTabURL: URL?
    continuity.urlOpener = { url in
        openedTabURL = url
        return true
    }
    let incomingTab = BrowserTabHandoffPayload(
        handoffId: "tab-99",
        url: "https://swift.org",
        title: "Swift.org",
        browserName: "Chrome",
        sourcePlatform: "android",
        openImmediately: true
    )
    await continuity.handle(envelope: try makeEnvelope(type: .browserTabHandoff, payload: incomingTab))
    #expect(openedTabURL?.absoluteString == "https://swift.org")
    await router.waitForMessageCount(1)
    #expect(router.snapshot().contains { $0.type == .browserTabAck })

    // Queue a local file + quick note and verify SHA-256 verified flush on reconnect
    let tempDir = try makeTempDir("droidlink_feat19_queue")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let fileURL = tempDir.appendingPathComponent("offline_payload.txt")
    try Data("DroidLink v3.1.0 Offline Queue Payload".utf8).write(to: fileURL)

    _ = try offlineQueue.enqueueFile(url: fileURL, peerDeviceId: "android-1")
    _ = try offlineQueue.enqueueQuickNote(title: "Sync Note", bodyMarkdown: "Queued offline", peerDeviceId: "android-1")
    #expect(offlineQueue.pendingCount == 3)

    var deliveredKinds: [String] = []
    offlineQueue.onDeliverLink = { link, _, entry in
        deliveredKinds.append("link:\(link.url)")
        return entry.sha256Hex
    }
    offlineQueue.onDeliverFile = { url, _, entry in
        deliveredKinds.append("file:\(url.lastPathComponent)")
        return entry.sha256Hex
    }
    offlineQueue.onDeliverNote = { note, _, entry in
        deliveredKinds.append("note:\(note.title)")
        return entry.sha256Hex
    }

    let delivered = await offlineQueue.flushQueue(forPeer: "android-1")
    #expect(delivered == 3)
    #expect(offlineQueue.pendingCount == 0)
    #expect(deliveredKinds.contains("link:https://example.com/docs"))
    #expect(deliveredKinds.contains("file:offline_payload.txt"))
    #expect(deliveredKinds.contains("note:Sync Note"))
}

// MARK: - [FEAT-17] & [FEAT-22] Diagnostics, Permission Health, Redaction & Extension Circuit-Breaker

@MainActor
@Test func feat17And22DiagnosticsPermissionHealthRedactionAndCircuitBreaker() throws {
    let nowBox = LockedBox<Int64>(1_750_000_000)
    let cb = ExtensionCircuitBreaker(
        crashThreshold: 3,
        slidingWindowSeconds: 120,
        cooldownSeconds: 300,
        clock: { nowBox.get() }
    )

    // Crashes below threshold keep circuit closed
    #expect(!cb.recordCrash(for: .cameraExtension, reason: "IPC timeout 1").isOpen)
    #expect(!cb.recordCrash(for: .cameraExtension, reason: "IPC timeout 2").isOpen)
    #expect(cb.allowExecution(for: .cameraExtension))

    // 3rd crash within window trips circuit open and publishes recovery banner
    let tripped = cb.recordCrash(for: .cameraExtension, reason: "CMIO crash 3")
    #expect(tripped.isOpen)
    #expect(!cb.allowExecution(for: .cameraExtension))
    #expect(cb.activeRecoveryBanners.count == 1)
    #expect(cb.activeRecoveryBanners.first?.extensionKind == .cameraExtension)

    // Diagnostics reflects open circuit as degraded permission health
    let diag = DiagnosticsAndHealthManager(
        circuitBreaker: cb,
        accessibilityProbe: { true },
        screenRecordingProbe: { false },
        cameraExtensionStatusProvider: { .granted },
        audioDriverStatusProvider: { .granted },
        fileProviderStatusProvider: { .needsSetup },
        focusShortcutsStatusProvider: { .granted }
    )
    diag.updateLiveTelemetry(transportMode: "Wi-Fi 5GHz", rttMs: 4.2, mtlsLabel: "mTLS 1.3 Pinned")
    diag.recordEvent("Handshake with 192.168.1.44 token=topsecret999 fp=0123456789ABCDEF0123456789ABCDEF")

    let items = diag.refreshPermissionHealth()
    #expect(items.first(where: { $0.id == "accessibility" })?.status == .granted)
    #expect(items.first(where: { $0.id == "screen_recording" })?.status == .needsSetup)
    #expect(items.first(where: { $0.id == "camera_extension" })?.status == .degraded)

    // Cooldown expiry moves circuit to half-open, and success restores healthy closed state
    nowBox.set(1_750_000_305)
    #expect(cb.allowExecution(for: .cameraExtension))
    #expect(cb.state(for: .cameraExtension) == .halfOpen)
    cb.recordSuccess(for: .cameraExtension)
    #expect(cb.state(for: .cameraExtension) == .closed)
    #expect(cb.activeRecoveryBanners.isEmpty)

    // Explicit user recovery resets tripped circuit immediately
    _ = cb.recordCrash(for: .audioDriver, reason: "HAL crash 1")
    _ = cb.recordCrash(for: .audioDriver, reason: "HAL crash 2")
    _ = cb.recordCrash(for: .audioDriver, reason: "HAL crash 3")
    #expect(cb.state(for: .audioDriver).isOpen)
    cb.resetAndRecover(.audioDriver)
    #expect(cb.state(for: .audioDriver) == .closed)

    // Redaction scrubs IPs, hex tokens/fingerprints, and secrets from exported JSON bundle
    let redacted = DiagnosticsAndHealthManager.redactSensitiveTokens(
        "peer 192.168.1.44 fp=0123456789ABCDEF0123456789ABCDEF token=abc123 pin=998877"
    )
    #expect(!redacted.contains("192.168.1.44"))
    #expect(!redacted.contains("0123456789ABCDEF"))
    #expect(!redacted.contains("abc123"))
    #expect(!redacted.contains("998877"))

    let tempDir = try makeTempDir("droidlink_feat17_diag")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let bundleURL = try diag.exportLocalDiagnosticBundle(to: tempDir)
    let rawText = try String(contentsOf: bundleURL, encoding: .utf8)
    #expect(!rawText.contains("192.168.1.44"))
    #expect(!rawText.contains("topsecret999"))
    #expect(!rawText.contains("0123456789ABCDEF"))

    let decoded = try JSONDecoder().decode(RedactedDiagnosticBundle.self, from: Data(rawText.utf8))
    #expect(decoded.appVersion == "3.1.0")
    #expect(decoded.transportMode == "Wi-Fi 5GHz")
}
