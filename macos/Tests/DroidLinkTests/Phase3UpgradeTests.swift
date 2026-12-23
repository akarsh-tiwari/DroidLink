import Foundation
import Testing
@testable @preconcurrency import DroidLink

private final class RecordingV2Router: DroidLinkTransportRouter, @unchecked Sendable {
    let localDeviceId: String = "mac-test-1"
    private let lock = NSLock()
    private var _sentTypes: [MessageType] = []

    var sentTypes: [MessageType] {
        lock.lock()
        defer { lock.unlock() }
        return _sentTypes
    }

    func send<P: Codable & Sendable>(
        type: MessageType,
        payload: P,
        toDeviceId targetDeviceId: String?
    ) async throws {
        lock.withLock {
            _sentTypes.append(type)
        }
    }
}

private final class LockedBoolRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []

    func append(_ value: Bool) {
        lock.withLock { values.append(value) }
    }

    var isEmpty: Bool {
        lock.withLock { values.isEmpty }
    }
}

private final class FakeAudioController: SystemAudioVolumeControlling, @unchecked Sendable {
    private let lock = NSLock()
    var state: SystemAudioSnapshot
    var appliedStates: [SystemAudioSnapshot] = []

    init(initial: SystemAudioSnapshot) {
        self.state = initial
    }

    func readCurrentAudioState() -> SystemAudioSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func applyAudioState(volumePercent: Int, muted: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let snap = SystemAudioSnapshot(volumePercent: volumePercent, isMuted: muted)
        state = snap
        appliedStates.append(snap)
    }
}

@Test func phase3ProtocolKeepsVersion2AndDeclaresAllPhase3Capabilities() {
    #expect(DroidLinkPorts.protocolVersion == 2)
    #expect(DroidLinkProtocol.version == 2)
    let caps = DroidLinkProtocol.Capability.defaultV2
    #expect(caps.contains(DroidLinkProtocol.Capability.appNotificationFilterV2))
    #expect(caps.contains(DroidLinkProtocol.Capability.richNotificationActionsV2))
    #expect(caps.contains(DroidLinkProtocol.Capability.callHistoryDialerV2))
    #expect(caps.contains(DroidLinkProtocol.Capability.dndBidirectionalV2))
    #expect(caps.contains(DroidLinkProtocol.Capability.storageDashboardV2))
    #expect(caps.contains(DroidLinkProtocol.Capability.clipboardPinnedFileV2))
    #expect(caps.contains(DroidLinkProtocol.Capability.findMyMacV2))
    #expect(caps.contains(DroidLinkProtocol.Capability.screenshotAutoPushV2))
    #expect(caps.contains(DroidLinkProtocol.Capability.quickNotesV2))
    #expect(caps.contains(DroidLinkProtocol.Capability.scheduledBackupV2))
}

@Test @MainActor func notificationFilterAndRichActionsBuildUNActionsAndSuppressBlockedApps() async throws {
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dl_notif_test_\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let router = RecordingV2Router()
    let module = NotificationSyncModule(router: router, directory: tempDir)

    let actions = [
        NotificationActionItem(id: "a1", title: "Reply", isReply: true, semanticAction: "reply"),
        NotificationActionItem(id: "a2", title: "Mark as Read", isReply: false, semanticAction: "mark_read"),
        NotificationActionItem(id: "a3", title: "Archive", isReply: false, semanticAction: "archive"),
        NotificationActionItem(id: "a4", title: "Delete", isReply: false, semanticAction: "delete")
    ]
    let unActions = NotificationSyncModule.buildUNActions(for: actions, canReply: true)
    #expect(unActions.count == 5) // 4 rich actions + Dismiss on Phone

    // Block com.spam.app and confirm incoming notification is filtered out
    module.setAppAllowed(deviceId: "android-1", packageName: "com.spam.app", allowed: false)
    #expect(!module.isPackageAllowed("com.spam.app"))

    let blockedPayload = NotificationPostPayload(
        key: "k-spam",
        packageName: "com.spam.app",
        appName: "Spam",
        title: "Sale",
        text: "Buy now",
        subText: nil,
        bigText: nil,
        timestamp: 1000,
        canReply: false,
        replyActionLabel: nil,
        isOngoing: false,
        category: nil,
        groupKey: nil,
        appIconBase64: nil,
        actions: []
    )
    let raw = try ProtocolCodec.encode(type: .notificationPost, deviceId: "android-1", targetDeviceId: nil, payload: blockedPayload)
    await module.handle(envelope: try ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: raw))
    #expect(module.activeNotifications.isEmpty)
}

@Test @MainActor func smsAndCallModulePaginatesCallHistoryAndHandlesDialResults() async throws {
    let router = RecordingV2Router()
    let module = SmsAndCallModule(router: router)

    let page1 = CallHistoryResponsePayload(
        entries: [
            CallHistoryEntry(callId: "c1", phoneNumber: "+15551112222", contactName: "Sam", callType: "incoming", timestamp: 2000, durationSeconds: 95)
        ],
        offset: 0,
        limit: 1,
        hasMore: true,
        permissionGranted: true
    )
    let raw1 = try ProtocolCodec.encode(type: .callHistoryResponse, deviceId: "android-1", targetDeviceId: nil, payload: page1)
    await module.handle(envelope: try ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: raw1))
    #expect(module.callHistoryByDevice["android-1"]?.count == 1)
    #expect(module.hasMoreCallHistoryByDevice["android-1"] == true)

    let page2 = CallHistoryResponsePayload(
        entries: [
            CallHistoryEntry(callId: "c2", phoneNumber: "+15553334444", contactName: nil, callType: "missed", timestamp: 1000, durationSeconds: 0)
        ],
        offset: 1,
        limit: 1,
        hasMore: false,
        permissionGranted: true
    )
    let raw2 = try ProtocolCodec.encode(type: .callHistoryResponse, deviceId: "android-1", targetDeviceId: nil, payload: page2)
    await module.handle(envelope: try ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: raw2))
    #expect(module.callHistoryByDevice["android-1"]?.count == 2)
    #expect(module.hasMoreCallHistoryByDevice["android-1"] == false)
}

@Test @MainActor func systemSyncModuleEnforcesDndDirectionDeduplicatesLowBatteryAndStoresStorageTelemetry() async throws {
    let router = RecordingV2Router()
    let shortcutInvocations = LockedBoolRecorder()
    let module = SystemSyncModule(router: router) { enabled in
        shortcutInvocations.append(enabled)
    }

    module.setDndSyncDirection(.macToPhone)
    let phoneDndRaw = try ProtocolCodec.encode(
        type: .dndSet,
        deviceId: "android-1",
        targetDeviceId: nil,
        payload: DndSetPayload(enabled: true, mode: "priority", durationMinutes: nil)
    )
    await module.handle(envelope: try ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: phoneDndRaw))
    #expect(shortcutInvocations.isEmpty) // Ignored in mac_to_phone direction

    // Low-battery alert deduplicated by cycleId
    let alert = LowBatteryAlertPayload(levelPercent: 14, thresholdPercent: 15, isCharging: false, temperatureC: 33.2, cycleId: "cycle-A")
    let alertRaw = try ProtocolCodec.encode(type: .lowBatteryAlert, deviceId: "android-1", targetDeviceId: nil, payload: alert)
    let alertEnv = try ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: alertRaw)
    await module.handle(envelope: alertEnv)
    await module.handle(envelope: alertEnv)
    #expect(module.lowBatteryAlerts.count == 1)

    // Storage dashboard update
    let storage = StorageStatusPayload(
        internalTotalBytes: 256_000_000_000,
        internalUsedBytes: 120_000_000_000,
        internalFreeBytes: 136_000_000_000,
        photosMediaBytes: 24_000_000_000,
        batteryLevelPercent: 80,
        isCharging: true,
        batteryHealth: "good",
        temperatureC: 30.5,
        lowBatteryThresholdPercent: 15
    )
    let storageRaw = try ProtocolCodec.encode(type: .storageStatusResponse, deviceId: "android-1", targetDeviceId: nil, payload: storage)
    await module.handle(envelope: try ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: storageRaw))
    #expect(module.storageStatusByDevice["android-1"]?.internalTotalBytes == 256_000_000_000)
}

@Test @MainActor func findMyMacModuleOverridesMuteAndRestoresPreviousVolumeOnDismissal() async throws {
    let router = RecordingV2Router()
    let audio = FakeAudioController(initial: SystemAudioSnapshot(volumePercent: 20, isMuted: true))
    let module = FindMyMacModule(router: router, audioController: audio, enableUIAndSound: false)

    let ringRaw = try ProtocolCodec.encode(
        type: .findMacRing,
        deviceId: "android-1",
        targetDeviceId: nil,
        payload: FindMacRingPayload(durationSeconds: 30, overrideMute: true, message: "Locate Mac")
    )
    await module.handle(envelope: try ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: ringRaw))

    #expect(module.isRinging)
    #expect(audio.state.isMuted == false)
    #expect(audio.state.volumePercent >= 85)

    module.stopRinging(reason: "found_on_mac")
    #expect(!module.isRinging)
    #expect(audio.state == SystemAudioSnapshot(volumePercent: 20, isMuted: true))
}

@Test @MainActor func quickNotesLwwSyncAndScheduledBackupRelativePathSanitizationWorkCorrectly() async throws {
    let router = RecordingV2Router()
    let notes = QuickNotesModule(router: router, inMemoryOnly: true)

    let created = notes.upsertNote(noteId: "n1", title: "Ideas", bodyMarkdown: "# v2.5.0", updatedAtMs: 5_000)
    #expect(notes.notes.count == 1)

    // Stale remote edit rejected
    let stale = QuickNoteItem(noteId: "n1", title: "Stale", bodyMarkdown: "old", updatedAtMs: 1_000, createdAtMs: 1_000)
    let staleRaw = try ProtocolCodec.encode(type: .noteUpsert, deviceId: "android-1", targetDeviceId: nil, payload: NoteUpsertPayload(note: stale))
    await notes.handle(envelope: try ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: staleRaw))
    #expect(notes.notes.first?.title == "Ideas")

    // Newer remote edit wins
    let newer = QuickNoteItem(noteId: "n1", title: "Ideas Updated", bodyMarkdown: "# Ship", updatedAtMs: created.updatedAtMs + 1_000, createdAtMs: 5_000)
    let newerRaw = try ProtocolCodec.encode(type: .noteUpsert, deviceId: "android-1", targetDeviceId: nil, payload: NoteUpsertPayload(note: newer))
    await notes.handle(envelope: try ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: newerRaw))
    #expect(notes.notes.first?.title == "Ideas Updated")

    // Scheduled Auto-Backup YYYY/MM relative path sanitization blocks directory traversal
    let base = URL(fileURLWithPath: "/tmp/DroidLinkBackup", isDirectory: true)
    let validDest = ParallelChunkedTransferEngine.resolveDestinationURL(
        baseDirectory: base,
        fileName: "IMG_100.jpg",
        relativePath: "2026/05/IMG_100.jpg"
    )
    #expect(validDest.path == "/tmp/DroidLinkBackup/2026/05/IMG_100.jpg")

    let traversalDest = ParallelChunkedTransferEngine.resolveDestinationURL(
        baseDirectory: base,
        fileName: "evil.txt",
        relativePath: "../../etc/passwd"
    )
    #expect(traversalDest.path.hasPrefix("/tmp/DroidLinkBackup/"))
    #expect(!traversalDest.path.contains(".."))
}
