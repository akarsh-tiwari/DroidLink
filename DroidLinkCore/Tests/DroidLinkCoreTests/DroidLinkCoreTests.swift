// Built with DroidLink by Vaibhav Tripathi.

import CoreBluetooth
import CryptoKit
import DroidLinkCore
import Foundation
import Security
import XCTest

final class DroidLinkCoreTests: XCTestCase {

    // MARK: - Protocol Version & iOS Capability Negotiation

    func testProtocolVersionAndAppMetadataInvariants() {
        XCTAssertEqual(DroidLinkAppMetadata.appVersion, "3.1.0")
        XCTAssertEqual(DroidLinkAppMetadata.protocolVersion, 2)
        XCTAssertEqual(DroidLinkAppMetadata.protocolMaxVersion, 3)
        XCTAssertEqual(DroidLinkPorts.protocolVersion, 2)
        XCTAssertEqual(DroidLinkPorts.protocolMaxVersion, 3)
        XCTAssertEqual(DroidLinkPorts.wsPort, 47921)
        XCTAssertEqual(DroidLinkPorts.chunkedTransferPort, 47926)
        XCTAssertEqual(DroidLinkPorts.extendedDisplayStreamPort, 47927)
        XCTAssertEqual(DroidLinkPorts.trackpadUdpPort, 47928)
        XCTAssertEqual(DroidLinkPorts.virtualWebcamPort, 47924)
    }

    func testIOSCapabilityNegotiationExcludesAndroidOnlyCapabilities() {
        let negotiated = SharedProtocolNegotiator.negotiate(
            localVersion: DroidLinkPorts.protocolVersion,
            peerVersion: 2,
            localCapabilities: DroidLinkCapabilities.defaultIOSV2,
            peerCapabilities: DroidLinkCapabilities.defaultFullV2
        )

        XCTAssertEqual(negotiated.negotiatedVersion, 2)
        XCTAssertEqual(negotiated.protocolVersion, 2)
        XCTAssertTrue(negotiated.isV2)

        // Core iOS v2.5.0 capabilities must be active
        XCTAssertTrue(negotiated.supports(DroidLinkCapabilities.iosCompanionV2))
        XCTAssertTrue(negotiated.supports(DroidLinkCapabilities.parallelChunkedTransferV2))
        XCTAssertTrue(negotiated.supports(DroidLinkCapabilities.bleProximityChipkaoV2))
        XCTAssertTrue(negotiated.supports(DroidLinkCapabilities.wirelessTrackpadV2))
        XCTAssertTrue(negotiated.supports(DroidLinkCapabilities.virtualWebcamV2))
        XCTAssertTrue(negotiated.supports(DroidLinkCapabilities.quickNotesV2))
        XCTAssertTrue(negotiated.supports(DroidLinkCapabilities.scheduledBackupV2))
        XCTAssertTrue(negotiated.supports(DroidLinkCapabilities.findMyMacV2))
        XCTAssertTrue(negotiated.supports(DroidLinkCapabilities.clipboardPinnedFileV2))
        XCTAssertTrue(negotiated.supports(DroidLinkCapabilities.storageDashboardV2))

        // Android-only OS-restricted capabilities must not be negotiated on iOS
        for androidOnly in DroidLinkCapabilities.androidOnlyCapabilities {
            XCTAssertFalse(negotiated.supports(androidOnly), "iOS should not negotiate Android-only capability: \(androidOnly)")
            XCTAssertFalse(PlatformCapabilityProfile.iosDefault.supports(androidOnly))
        }
    }

    func testProtocolV1FallbackStripsV2Capabilities() {
        let negotiated = SharedProtocolNegotiator.negotiate(
            localVersion: 2,
            peerVersion: 1,
            localCapabilities: DroidLinkCapabilities.defaultIOSV2,
            peerCapabilities: DroidLinkCapabilities.defaultFullV2
        )
        XCTAssertEqual(negotiated.negotiatedVersion, 1)
        XCTAssertFalse(negotiated.isV2)
        XCTAssertTrue(negotiated.supports(DroidLinkCapabilities.files))
        XCTAssertFalse(negotiated.supports(DroidLinkCapabilities.iosCompanionV2))
        XCTAssertFalse(negotiated.supports(DroidLinkCapabilities.parallelChunkedTransferV2))
    }

    // MARK: - QR Pairing & Cryptographic Primitives

    func testCompactDL2AndLegacyDroidLinkQRCodeParsing() throws {
        let fp = String(repeating: "a1", count: 32)
        let compact = CompactQRPayload(
            v: 2,
            id: "mac-studio-01",
            n: "Studio Mac",
            h: ["192.168.1.42", "studio-mac.local"],
            p: 47921,
            fp: fp,
            t: "839201"
        )
        let dl2URI = try compact.encodeURI()
        XCTAssertTrue(dl2URI.hasPrefix("dl2://"))

        let parsedDL2 = try DroidLinkPairingInvitation.parse(uri: dl2URI)
        XCTAssertEqual(parsedDL2.macDeviceId, "mac-studio-01")
        XCTAssertEqual(parsedDL2.macName, "Studio Mac")
        XCTAssertEqual(parsedDL2.candidateHosts, ["192.168.1.42", "studio-mac.local"])
        XCTAssertEqual(parsedDL2.wsPort, 47921)
        XCTAssertEqual(parsedDL2.certFingerprint, fp)
        XCTAssertEqual(parsedDL2.pairingToken, "839201")
        XCTAssertEqual(parsedDL2.protocolVersion, 2)

        let legacyURI = "droidlink://pair?d=mac-home-02&n=Home%20MacBook&i=10.0.0.15,home.local&p=47921&x=47922&f=\(fp)&t=482910"
        let parsedLegacy = try DroidLinkPairingInvitation.parse(uri: legacyURI)
        XCTAssertEqual(parsedLegacy.macDeviceId, "mac-home-02")
        XCTAssertEqual(parsedLegacy.macName, "Home MacBook")
        XCTAssertEqual(parsedLegacy.candidateHosts, ["10.0.0.15", "home.local"])
        XCTAssertEqual(parsedLegacy.wsPort, 47921)
        XCTAssertEqual(parsedLegacy.filePort, 47922)
        XCTAssertEqual(parsedLegacy.certFingerprint, fp)
        XCTAssertEqual(parsedLegacy.pairingToken, "482910")

        // Reject invalid schemes and malformed fingerprints
        XCTAssertThrowsError(try DroidLinkPairingInvitation.parse(uri: "https://example.com/pair"))
        XCTAssertThrowsError(try DroidLinkPairingInvitation.parse(uri: "droidlink://pair?d=id&n=Mac&i=10.0.0.1&f=short&t=123456"))
    }

    func testSASCodeSymmetryPairingProofAndX509CertificateBuilder() throws {
        let fpA = String(repeating: "ab", count: 32)
        let fpB = String(repeating: "cd", count: 32)

        let sas1 = DroidLinkCrypto.sasCode(fingerprintA: fpA, fingerprintB: fpB)
        let sas2 = DroidLinkCrypto.sasCode(fingerprintA: fpB, fingerprintB: fpA)
        XCTAssertEqual(sas1, sas2)
        XCTAssertEqual(sas1.count, 6)

        let proof1 = DroidLinkCrypto.qrPairingProof(token: "654321", clientFingerprint: fpA, serverFingerprint: fpB)
        let proof2 = DroidLinkCrypto.qrPairingProof(token: "654321", clientFingerprint: fpA.uppercased(), serverFingerprint: fpB)
        let wrongProof = DroidLinkCrypto.qrPairingProof(token: "000000", clientFingerprint: fpA, serverFingerprint: fpB)
        XCTAssertEqual(proof1, proof2)
        XCTAssertEqual(proof1.count, 64)
        XCTAssertNotEqual(proof1, wrongProof)

        let key = P256.Signing.PrivateKey()
        let certDER = try DroidLinkX509Builder.buildECDSAP256Certificate(privateKey: key, commonName: "DroidLink-iPhone-Test")
        XCTAssertGreaterThan(certDER.count, 200)
        XCTAssertNotNil(SecCertificateCreateWithData(nil, certDER as CFData))
    }

    // MARK: - Multi-Mac Pairing Profile Store

    func testMultiMacHostProfileStoreHomeOfficeSwitchingAndPinRotation() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dl_profiles_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = MacHostProfileStore(storageDirectory: tempDir, useKeychain: false)
        let homeFP = String(repeating: "11", count: 32)
        let officeFP = String(repeating: "22", count: 32)

        let homeMac = MacHostProfile(
            deviceId: "mac-home",
            macName: "MacBook Pro Home",
            friendlyLabel: "Home Mac",
            locationPreset: .home,
            mdnsHostname: "home-mac.local",
            lastKnownIps: ["192.168.1.10"],
            pinnedCertFingerprint: homeFP,
            priority: 10
        )
        let officeMac = MacHostProfile(
            deviceId: "mac-office",
            macName: "Mac Studio Office",
            friendlyLabel: "Office Mac",
            locationPreset: .office,
            mdnsHostname: "office-mac.local",
            lastKnownIps: ["10.20.0.55"],
            pinnedCertFingerprint: officeFP,
            priority: 20
        )

        store.upsert(homeMac)
        store.upsert(officeMac)

        XCTAssertEqual(store.allProfiles().count, 2)
        XCTAssertEqual(store.activeDefaultProfile()?.deviceId, "mac-home")
        XCTAssertTrue(store.verifyPinnedCertificate(deviceId: "mac-home", presentedFingerprint: homeFP))
        XCTAssertFalse(store.verifyPinnedCertificate(deviceId: "mac-home", presentedFingerprint: officeFP))

        // Switch default to Office Mac
        store.setDefaultProfile(deviceId: "mac-office")
        XCTAssertEqual(store.activeDefaultProfile()?.deviceId, "mac-office")
        XCTAssertEqual(store.allProfiles().first?.deviceId, "mac-office")

        // Atomic pin overwrite on re-pair
        let rotatedFP = String(repeating: "99", count: 32)
        var repairedOffice = officeMac
        repairedOffice.pinnedCertFingerprint = rotatedFP
        store.upsert(repairedOffice)
        XCTAssertFalse(store.verifyPinnedCertificate(deviceId: "mac-office", presentedFingerprint: officeFP))
        XCTAssertTrue(store.verifyPinnedCertificate(deviceId: "mac-office", presentedFingerprint: rotatedFP))

        // Persistence reload check
        let reloaded = MacHostProfileStore(storageDirectory: tempDir, useKeychain: false)
        XCTAssertEqual(reloaded.allProfiles().count, 2)
        XCTAssertEqual(reloaded.activeDefaultProfile()?.deviceId, "mac-office")

        // Removing default promotes remaining Mac
        reloaded.remove(deviceId: "mac-office")
        XCTAssertEqual(reloaded.allProfiles().count, 1)
        XCTAssertEqual(reloaded.activeDefaultProfile()?.deviceId, "mac-home")
    }

    // MARK: - Chunked Transfer Planner & SQLite3 History Store

    func testChunkedTransferPlannerScalingTraversalGuardAndSQLiteResumeStore() {
        // Small file <= 5 MB stays single-stream
        let smallPlan = ChunkTransferPlanner.plan(forSize: 3 * 1024 * 1024)
        XCTAssertFalse(smallPlan.useParallelChunking)
        XCTAssertEqual(smallPlan.parallelStreams, 1)

        // Large file > 250 MB scales to 4 MB chunks & 6 streams
        let hugePlan = ChunkTransferPlanner.plan(forSize: 300 * 1024 * 1024)
        XCTAssertTrue(hugePlan.useParallelChunking)
        XCTAssertEqual(hugePlan.chunkSizeBytes, ChunkTransferPlanner.chunkSize4MB)
        XCTAssertEqual(hugePlan.parallelStreams, 6)
        XCTAssertEqual(hugePlan.chunks.count, 75)

        // Chunk frame header check
        let sample = Data("droidlink-chunk-payload".utf8)
        let frame = ChunkTransferPlanner.encodeChunkFrame(
            transferId: "tx-1",
            spec: ChunkSpec(index: 0, offsetBytes: 0, lengthBytes: sample.count),
            sha256Hex: ChunkTransferPlanner.sha256Hex(sample),
            payload: sample
        )
        XCTAssertEqual(frame.prefix(4), ChunkTransferPlanner.frameMagic)

        // Safe relative path resolution (YYYY/MM allowed, `..` stripped)
        let base = URL(fileURLWithPath: "/tmp/DroidLinkDownloads", isDirectory: true)
        let safeNested = ChunkTransferPlanner.resolveDestinationURL(baseDirectory: base, fileName: "IMG_001.JPG", relativePath: "2026/12/IMG_001.JPG")
        XCTAssertTrue(safeNested.path.hasSuffix("/2026/12/IMG_001.JPG"))

        let traversal = ChunkTransferPlanner.resolveDestinationURL(baseDirectory: base, fileName: "evil.txt", relativePath: "../../etc/passwd")
        XCTAssertTrue(traversal.path.hasPrefix(base.standardizedFileURL.path + "/"))
        XCTAssertFalse(traversal.path.contains(".."))

        // In-memory SQLite3 TransferHistoryStore resume bitmap & search
        let historyStore = TransferHistoryStore(databasePath: ":memory:")
        let record = TransferHistoryRecord(
            transferId: "tx-resume-1",
            fileName: "Presentation.key",
            mimeType: "application/octet-stream",
            direction: .outbound,
            peerDeviceId: "mac-office",
            peerName: "Office Mac",
            localPath: "/tmp/Presentation.key",
            totalBytes: 10 * 1024 * 1024,
            bytesTransferred: 0,
            chunkSizeBytes: ChunkTransferPlanner.chunkSize2MB,
            totalChunks: 5,
            verifiedChunks: 0,
            parallelStreams: 4,
            fileSha256: String(repeating: "00", count: 32),
            status: .running
        )
        historyStore.upsertRecord(record)

        let bytesAfterChunk0 = historyStore.markChunkVerified(
            transferId: "tx-resume-1",
            chunkIndex: 0,
            offsetBytes: 0,
            lengthBytes: ChunkTransferPlanner.chunkSize2MB,
            sha256Hex: String(repeating: "ab", count: 32)
        )
        let bytesAfterChunk2 = historyStore.markChunkVerified(
            transferId: "tx-resume-1",
            chunkIndex: 2,
            offsetBytes: Int64(ChunkTransferPlanner.chunkSize2MB * 2),
            lengthBytes: ChunkTransferPlanner.chunkSize2MB,
            sha256Hex: String(repeating: "cd", count: 32)
        )
        XCTAssertEqual(bytesAfterChunk0, Int64(ChunkTransferPlanner.chunkSize2MB))
        XCTAssertEqual(bytesAfterChunk2, Int64(ChunkTransferPlanner.chunkSize2MB * 2))
        XCTAssertEqual(historyStore.verifiedChunkIndices(for: "tx-resume-1"), Set([0, 2]))
        XCTAssertEqual(historyStore.search(query: "Presentation").count, 1)
        XCTAssertEqual(historyStore.search(query: "NonExistent").count, 0)
    }

    // MARK: - Quick Notes LWW Sync & Offline Controller

    @MainActor
    func testQuickNotesLWWConflictResolutionAndOfflineCRUD() {
        let local = QuickNoteItem(
            noteId: "note-1",
            title: "Draft",
            bodyMarkdown: "Old body",
            updatedAtMs: 1000,
            createdAtMs: 500,
            isPinned: false,
            isDeleted: false,
            authorDeviceId: "ios-a"
        )
        let newer = QuickNoteItem(
            noteId: "note-1",
            title: "Final",
            bodyMarkdown: "Updated body",
            updatedAtMs: 2000,
            createdAtMs: 500,
            isPinned: true,
            isDeleted: false,
            authorDeviceId: "mac-b"
        )
        let mergedNewer = QuickNoteSyncEngine.merge(local: local, incoming: newer)
        XCTAssertEqual(mergedNewer.title, "Final")

        // Equal-timestamp tombstone wins
        let tombstoneSameTs = QuickNoteItem(
            noteId: "note-1",
            title: "Final",
            bodyMarkdown: "Updated body",
            updatedAtMs: 2000,
            createdAtMs: 500,
            isPinned: false,
            isDeleted: true,
            authorDeviceId: "ios-a"
        )
        let mergedDelete = QuickNoteSyncEngine.merge(local: mergedNewer, incoming: tombstoneSameTs)
        XCTAssertTrue(mergedDelete.isDeleted)

        // Offline controller CRUD + search
        let controller = SharedQuickNotesController(
            persistence: JSONQuickNotePersistence(inMemoryOnly: true),
            defaultAuthorId: "ios-test"
        )
        let created = controller.upsertNote(title: "Grocery List", bodyMarkdown: "- Coffee\n- Oat Milk", isPinned: true, updatedAtMs: 5000)
        _ = controller.upsertNote(title: "Meeting Notes", bodyMarkdown: "Discuss v2.5.0 iOS launch", isPinned: false, updatedAtMs: 6000)

        // Pinned note sorts first even with older timestamp
        XCTAssertEqual(controller.notes.first?.noteId, created.noteId)

        controller.searchQuery = "coffee"
        XCTAssertEqual(controller.filteredNotes.count, 1)
        XCTAssertEqual(controller.filteredNotes.first?.title, "Grocery List")

        controller.searchQuery = ""
        controller.deleteNote(noteId: created.noteId, deletedAtMs: 7000)
        XCTAssertEqual(controller.notes.count, 1)
        XCTAssertEqual(controller.notes.first?.title, "Meeting Notes")
    }

    // MARK: - BLE Proximity Beacon & Hysteresis Filter

    func testBleProximityRotatingHmacVerificationAndHysteresis() {
        let iosFP = String(repeating: "aa", count: 32)
        let macFP = String(repeating: "bb", count: 32)
        let nowEpoch: Int64 = 1_760_000_000

        let beacon = DroidLinkBleSpec.generateEphemeralPayload(
            localFingerprint: iosFP,
            peerFingerprint: macFP,
            epochSeconds: nowEpoch
        )
        XCTAssertEqual(beacon.count, DroidLinkBleSpec.payloadLengthBytes)

        // Valid within current and adjacent 15-minute (900s) window
        XCTAssertEqual(DroidLinkBleSpec.rotationWindowSeconds, 900)
        XCTAssertTrue(DroidLinkBleSpec.verifyEphemeralPayload(beacon, localFingerprint: macFP, candidatePeerFingerprint: iosFP, nowEpochSeconds: nowEpoch))
        XCTAssertTrue(DroidLinkBleSpec.verifyEphemeralPayload(beacon, localFingerprint: macFP, candidatePeerFingerprint: iosFP, nowEpochSeconds: nowEpoch + 900))
        XCTAssertTrue(DroidLinkBleSpec.verifyEphemeralPayload(beacon, localFingerprint: macFP, candidatePeerFingerprint: iosFP, nowEpochSeconds: nowEpoch - 900))

        // Expired window (3 windows = 2700s away) rejected
        XCTAssertFalse(DroidLinkBleSpec.verifyEphemeralPayload(beacon, localFingerprint: macFP, candidatePeerFingerprint: iosFP, nowEpochSeconds: nowEpoch + 2_700))

        // Tampered byte rejected
        var tampered = beacon
        tampered[15] ^= 0xFF
        XCTAssertFalse(DroidLinkBleSpec.verifyEphemeralPayload(tampered, localFingerprint: macFP, candidatePeerFingerprint: iosFP, nowEpochSeconds: nowEpoch))

        // Hysteresis filter requires sustained > -52 dBm for 1.5s
        let filter = ProximityRssiFilter()
        let s1 = filter.onSample(peerId: "mac-home", rssiDbm: -45, now: 10.0)
        XCTAssertFalse(s1.isTriggered)
        XCTAssertEqual(s1.rangeBand, .immediate)

        let s2 = filter.onSample(peerId: "mac-home", rssiDbm: -44, now: 11.6)
        XCTAssertTrue(s2.isTriggered)

        // Dismiss applies cooldown
        filter.dismiss(peerId: "mac-home", now: 12.0)
        let duringCooldown = filter.onSample(peerId: "mac-home", rssiDbm: -42, now: 15.0)
        XCTAssertFalse(duringCooldown.isTriggered)
    }

    // MARK: - Trackpad & Virtual Webcam V2 Binary Codecs

    func testTrackpadAndAvStreamV2BinaryRoundTrips() {
        let packets: [TrackpadPacket] = [
            .move(seq: 1, dx: 12.5, dy: -6.25, flags: 1),
            .leftClick(seq: 2, clickCount: 2),
            .rightClick(seq: 3, clickCount: 1),
            .scroll(seq: 4, dx: 0.0, dy: -18.0, phase: 2),
            .pinchZoom(seq: 5, scaleDelta: 0.15),
            .keyEvent(seq: 6, macKeyCode: MacKeyCodes.keyC, modifiersMask: MacKeyModifiers.command.rawValue, isDown: true),
            .unicodeText(seq: 7, text: "Hello DroidLink"),
            .mediaKey(seq: 8, nxKeyType: MacMediaKeys.playPause),
            .heartbeatPing(seq: 9, timestampMs: 1_760_000_123),
            .heartbeatPong(seq: 10, echoTimestampMs: 1_760_000_123)
        ]

        for pkt in packets {
            let encoded = TrackpadBinaryCodec.encode(pkt)
            let decoded = TrackpadBinaryCodec.decode(encoded)
            XCTAssertEqual(decoded, pkt)
        }
        XCTAssertNil(TrackpadBinaryCodec.decode(Data([0x00, 0x01, 0x02])))

        let naluPayload = Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84])
        let avPacket = AvStreamV2Packet(
            kind: .videoH264AnnexB,
            flags: AvStreamV2Packet.flagKeyframe,
            orientationDegrees: 90,
            ptsUs: 42_000_000,
            payload: naluPayload
        )
        let encodedAv = avPacket.encode()
        XCTAssertEqual(AvStreamV2Packet.decode(encodedAv), avPacket)
    }

    // MARK: - App Group Share Extension IPC

    func testAppGroupShareIPCEnqueueDrainAndCleanup() throws {
        let spoolDir = FileManager.default.temporaryDirectory.appendingPathComponent("dl_spool_\(UUID().uuidString)", isDirectory: true)
        let sampleFile = FileManager.default.temporaryDirectory.appendingPathComponent("sample_\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: spoolDir)
            try? FileManager.default.removeItem(at: sampleFile)
        }

        try Data("Shared from iOS Share Sheet".utf8).write(to: sampleFile)
        let ipc = AppGroupShareIPC(customDirectory: spoolDir)

        let fileJob = try ipc.enqueueFile(sourceURL: sampleFile, suggestedName: "report.txt", mimeType: "text/plain", targetMacDeviceId: "mac-home")
        let urlJob = try ipc.enqueueURL("https://droidlink.local/docs", targetMacDeviceId: "mac-home")
        let textJob = try ipc.enqueueText("Quick snippet from Safari", targetMacDeviceId: nil)

        let pending = ipc.pendingJobs()
        XCTAssertEqual(pending.count, 3)
        XCTAssertNotNil(ipc.stagedFileURL(for: fileJob))

        ipc.completeJob(fileJob, removeStagedFile: true)
        ipc.completeJob(urlJob)
        ipc.completeJob(textJob)

        XCTAssertTrue(ipc.pendingJobs().isEmpty)
        XCTAssertNil(ipc.stagedFileURL(for: fileJob))
    }

    // MARK: - v3.1.0 Protocol V2/V3 Platform-Agnostic Negotiation & Typed Envelopes

    func testProtocolV2V3CapabilityNegotiationAndPlatformAgnosticHandshake() throws {
        // Verify all 5 platforms are first-class enum cases
        XCTAssertEqual(
            Set(DroidLinkPlatform.allCases.map(\.rawValue)),
            Set(["android", "macos", "ios", "windows", "linux"])
        )
        for platform in DroidLinkPlatform.allCases {
            let profile = PlatformCapabilityProfile.defaultProfile(for: platform)
            XCTAssertEqual(profile.platform, platform)
            XCTAssertTrue(profile.supports(DroidLinkCapabilities.vfsV3))
            XCTAssertTrue(profile.supports(DroidLinkCapabilities.deltaSyncV3))
            XCTAssertTrue(profile.supports(DroidLinkCapabilities.ecoPowerFsmV3))
            XCTAssertTrue(profile.supports(DroidLinkCapabilities.bleCompact15mV3))
        }

        let fpA = String(repeating: "aa", count: 32)
        let fpB = String(repeating: "bb", count: 32)

        // Windows v3.1.0 <-> Android v3.1.0 handshake negotiates protocol v3
        let winHello = AuthHelloPayload(
            protocolVersion: 2,
            minProtocolVersion: 2,
            maxProtocolVersion: 3,
            deviceId: "win-workstation",
            deviceName: "Workstation",
            deviceModel: "Windows 11 PC",
            platform: DroidLinkPlatform.windows.rawValue,
            osVersion: "11.24H2",
            appVersion: DroidLinkAppMetadata.appVersion,
            certFingerprint: fpA,
            ecoPowerProfile: EcoPowerProfile.balancedAuto.rawValue,
            capabilities: DroidLinkCapabilities.defaultDesktopCrossPlatformV3
        )
        let androidHello = AuthHelloPayload(
            protocolVersion: 2,
            minProtocolVersion: 2,
            maxProtocolVersion: 3,
            deviceId: "pixel-9",
            deviceName: "Pixel 9",
            deviceModel: "Pixel 9 Pro",
            platform: DroidLinkPlatform.android.rawValue,
            osVersion: "15",
            appVersion: DroidLinkAppMetadata.appVersion,
            certFingerprint: fpB,
            ecoPowerProfile: EcoPowerProfile.ultraEco.rawValue,
            capabilities: DroidLinkCapabilities.defaultFullV3
        )

        let negotiatedV3 = SharedProtocolNegotiator.negotiateHandshake(localHello: winHello, peerHello: androidHello)
        XCTAssertEqual(negotiatedV3.negotiatedVersion, 3)
        XCTAssertTrue(negotiatedV3.isV2)
        XCTAssertTrue(negotiatedV3.isV3)
        XCTAssertTrue(negotiatedV3.supports(DroidLinkCapabilities.vfsV3))
        XCTAssertTrue(negotiatedV3.supports(DroidLinkCapabilities.universalControlV3))
        XCTAssertTrue(negotiatedV3.supports(DroidLinkCapabilities.biometricSudoSshV3))
        XCTAssertTrue(negotiatedV3.supports(DroidLinkCapabilities.apkInstallV3))

        // 100% backward compatibility decoding legacy v2 auth_hello JSON (missing min/max/ecoPowerProfile)
        let legacyHelloJSON = """
        {
          "protocolVersion": 2,
          "deviceId": "linux-box",
          "deviceName": "ThinkPad",
          "deviceModel": "X1 Carbon",
          "platform": "linux",
          "osVersion": "6.12",
          "appVersion": "2.5.0",
          "certFingerprint": "\(fpA)",
          "capabilities": ["files", "vfs_v3"]
        }
        """
        let decodedLegacyHello = try ProtocolCodec.decoder.decode(AuthHelloPayload.self, from: Data(legacyHelloJSON.utf8))
        XCTAssertEqual(decodedLegacyHello.resolvedPlatform, .linux)
        XCTAssertNil(decodedLegacyHello.minProtocolVersion)
        XCTAssertNil(decodedLegacyHello.maxProtocolVersion)
        XCTAssertNil(decodedLegacyHello.ecoPowerProfile)

        let negotiatedBackCompat = SharedProtocolNegotiator.negotiateHandshake(localHello: androidHello, peerHello: decodedLegacyHello)
        XCTAssertEqual(negotiatedBackCompat.negotiatedVersion, 2)
        XCTAssertTrue(negotiatedBackCompat.isV2)
        XCTAssertFalse(negotiatedBackCompat.isV3)
        XCTAssertTrue(negotiatedBackCompat.supports(DroidLinkCapabilities.files))
        XCTAssertTrue(negotiatedBackCompat.supports(DroidLinkCapabilities.vfsV3))

        // v1 fallback strips both _v2 and _v3 capabilities
        let v1Fallback = SharedProtocolNegotiator.negotiate(
            localVersion: 3,
            peerVersion: 1,
            localCapabilities: DroidLinkCapabilities.defaultFullV3,
            peerCapabilities: [DroidLinkCapabilities.files, DroidLinkCapabilities.vfsV3, DroidLinkCapabilities.quickNotesV2]
        )
        XCTAssertEqual(v1Fallback.negotiatedVersion, 1)
        XCTAssertTrue(v1Fallback.supports(DroidLinkCapabilities.files))
        XCTAssertFalse(v1Fallback.supports(DroidLinkCapabilities.vfsV3))
        XCTAssertFalse(v1Fallback.supports(DroidLinkCapabilities.quickNotesV2))
    }

    func testProtocolV3AllTypedEnvelopesRoundTrip() throws {
        func assertRoundTrip<P: Codable & Equatable & Sendable>(
            type: MessageType,
            payload: P,
            file: StaticString = #filePath,
            line: UInt = #line
        ) throws {
            let encoded = try ProtocolCodec.encode(type: type, deviceId: "dev-host", targetDeviceId: "dev-mobile", payload: payload)
            let raw = try ProtocolCodec.decodeRaw(from: encoded)
            XCTAssertEqual(raw.type, type, file: file, line: line)
            XCTAssertEqual(raw.deviceId, "dev-host", file: file, line: line)
            XCTAssertEqual(raw.targetDeviceId, "dev-mobile", file: file, line: line)
            let decoded = try raw.decodePayload(P.self)
            XCTAssertEqual(decoded, payload, file: file, line: line)
        }

        let sampleSha = String(repeating: "ab", count: 32)
        let sampleEntry = VfsEntryItem(name: "notes.md", path: "/Documents/notes.md", isDirectory: false, sizeBytes: 1024, modifiedMs: 1_760_000_000_000, mimeType: "text/markdown", sha256: sampleSha)

        // 1. Virtual File System (VFS)
        try assertRoundTrip(type: .fsList, payload: FsListPayload(requestId: "r1", path: "/Documents", includeHidden: false, cursor: nil, limit: 100))
        try assertRoundTrip(type: .fsListResponse, payload: FsListResponsePayload(requestId: "r1", path: "/Documents", entries: [sampleEntry], nextCursor: "c2"))
        try assertRoundTrip(type: .fsStat, payload: FsStatPayload(requestId: "r2", path: "/Documents/notes.md", computeSha256: true))
        try assertRoundTrip(type: .fsStatResponse, payload: FsStatResponsePayload(requestId: "r2", exists: true, entry: sampleEntry))
        try assertRoundTrip(type: .fsThumbnail, payload: FsThumbnailPayload(requestId: "r3", path: "/DCIM/IMG_1.jpg", maxWidth: 256, maxHeight: 256, quality: 80))
        try assertRoundTrip(type: .fsThumbnailResponse, payload: FsThumbnailResponsePayload(requestId: "r3", path: "/DCIM/IMG_1.jpg", width: 256, height: 192, thumbnailBase64: "AAEC"))
        try assertRoundTrip(type: .fsMkdir, payload: FsMkdirPayload(requestId: "r4", path: "/Documents/Archive"))
        try assertRoundTrip(type: .fsRename, payload: FsRenamePayload(requestId: "r5", sourcePath: "/a.txt", destinationPath: "/b.txt", overwrite: true))
        try assertRoundTrip(type: .fsDelete, payload: FsDeletePayload(requestId: "r6", path: "/b.txt", recursive: false, moveToTrash: true))
        try assertRoundTrip(type: .fsOpResult, payload: FsOpResultPayload(requestId: "r6", operation: "delete", success: true, resultingPath: nil))
        try assertRoundTrip(type: .fsRangePull, payload: FsRangePullPayload(requestId: "r7", path: "/big.bin", offsetBytes: 4096, lengthBytes: 8192))
        try assertRoundTrip(type: .fsRangePullResponse, payload: FsRangePullResponsePayload(requestId: "r7", path: "/big.bin", offsetBytes: 4096, totalBytes: 12288, dataBase64: "AQID", chunkSha256: sampleSha, eof: true))
        try assertRoundTrip(type: .fsRangePush, payload: FsRangePushPayload(requestId: "r8", path: "/big.bin", offsetBytes: 0, totalBytes: 4, dataBase64: "AQIDBA==", chunkSha256: sampleSha, truncate: true, commit: true))
        try assertRoundTrip(type: .fsRangePushAck, payload: FsRangePushAckPayload(requestId: "r8", path: "/big.bin", acceptedOffsetBytes: 4, bytesWritten: 4, verifiedSha256: sampleSha, success: true))

        // 2. Delta Sync
        try assertRoundTrip(type: .deltaSig, payload: DeltaSigPayload(syncRootId: "sync-1", relativePath: "docs/spec.txt", blockSizeBytes: 4096, totalBytes: 4096, fileSha256: sampleSha, modifiedMs: 1000, revisionId: "rev-1", blocks: [DeltaBlockSigWireItem(blockIndex: 0, offsetBytes: 0, lengthBytes: 4096, weakRollingHash: 12345, strongSha256: sampleSha)]))
        try assertRoundTrip(type: .deltaPatch, payload: DeltaPatchPayload(syncRootId: "sync-1", relativePath: "docs/spec.txt", baseFileSha256: sampleSha, targetFileSha256: sampleSha, baseRevisionId: "rev-1", targetRevisionId: "rev-2", blockSizeBytes: 4096, targetTotalBytes: 4100, operations: [DeltaPatchWireOp(kind: "copy", blockIndex: 0, offsetBytes: 0, lengthBytes: 4096), DeltaPatchWireOp(kind: "literal", lengthBytes: 4, dataBase64: "dGVzdA==")], savedBytes: 4096, literalBytes: 4))
        try assertRoundTrip(type: .deltaPatchAck, payload: DeltaPatchAckPayload(syncRootId: "sync-1", relativePath: "docs/spec.txt", appliedRevisionId: "rev-2", verifiedSha256: sampleSha, success: true))
        try assertRoundTrip(type: .deltaConflict, payload: DeltaConflictPayload(syncRootId: "sync-1", relativePath: "docs/spec.txt", commonAncestorSha256: sampleSha, localSha256: sampleSha, remoteSha256: String(repeating: "cd", count: 32), localModifiedMs: 1000, remoteModifiedMs: 2000, localDeviceId: "mac-1", remoteDeviceId: "android-1", resolution: "conflict", conflictCopyPath: "docs/spec.conflict-android-1-2000.txt"))

        // 3. Camera Roll Lazy Preview
        try assertRoundTrip(type: .cameraRollList, payload: CameraRollListPayload(requestId: "cr-1", limit: 30, includeVideos: true))
        try assertRoundTrip(type: .cameraRollListResponse, payload: CameraRollListResponsePayload(requestId: "cr-1", items: [CameraRollMediaItem(mediaId: "m1", fileName: "IMG_001.HEIC", mimeType: "image/heic", sizeBytes: 2_500_000, width: 4032, height: 3024, takenAtMs: 1_760_000_000_000)]))
        try assertRoundTrip(type: .cameraRollThumb, payload: CameraRollThumbPayload(requestId: "cr-2", mediaIds: ["m1"], maxDimensionPx: 240, quality: 75))
        try assertRoundTrip(type: .cameraRollThumbResponse, payload: CameraRollThumbResponsePayload(requestId: "cr-2", thumbnails: [CameraRollThumbItem(mediaId: "m1", width: 240, height: 180, thumbnailBase64: "AQID")]))
        try assertRoundTrip(type: .cameraRollFetch, payload: CameraRollFetchPayload(requestId: "cr-3", mediaId: "m1", originalQuality: true, preferredTransferPort: 47926))
        try assertRoundTrip(type: .cameraRollFetchResponse, payload: CameraRollFetchResponsePayload(requestId: "cr-3", mediaId: "m1", transferId: "tx-9", fileName: "IMG_001.HEIC", mimeType: "image/heic", sizeBytes: 2_500_000, sha256: sampleSha, accepted: true))

        // 4. Outbound Quick Share & APK Install
        try assertRoundTrip(type: .quickShareSend, payload: QuickShareSendPayload(shareId: "qs-1", targetNearbyName: "Pixel Tablet", fileNames: ["deck.pdf"], mimeTypes: ["application/pdf"], totalBytes: 512_000, transferIds: ["tx-qs-1"]))
        try assertRoundTrip(type: .quickShareStatus, payload: QuickShareStatusPayload(shareId: "qs-1", state: "transferring", targetNearbyName: "Pixel Tablet", progressFraction: 0.65, message: "Sending"))
        try assertRoundTrip(type: .apkInstallRequest, payload: ApkInstallRequestPayload(installId: "apk-1", transferId: "tx-apk-1", fileName: "app-release.apk", packageName: "com.example.demo", sha256: sampleSha, sizeBytes: 18_000_000, allowDowngrade: false))
        try assertRoundTrip(type: .apkInstallStatus, payload: ApkInstallStatusPayload(installId: "apk-1", packageName: "com.example.demo", state: "awaiting_user_confirmation"))

        // 5. Universal Control & Extended Display
        try assertRoundTrip(type: .ucEdgeEnter, payload: UcEdgeEnterPayload(sessionId: "uc-1", edge: .right, normPosition: 0.42, sourcePlatform: "macos", targetDeviceId: "pixel-9", cursorSpeedScale: 1.1))
        try assertRoundTrip(type: .ucInput, payload: UcInputPayload(sessionId: "uc-1", seq: 7, eventKind: "move", dx: 14.5, dy: -3.25))
        try assertRoundTrip(type: .ucEdgeExit, payload: UcEdgeExitPayload(sessionId: "uc-1", edge: .left, normPosition: 0.44, reason: "returned_to_host"))
        try assertRoundTrip(type: .ucState, payload: UcStatePayload(sessionId: "uc-1", active: true, focusedDeviceId: "pixel-9", arrangedEdge: .right))
        try assertRoundTrip(type: .extDisplayConfig, payload: ExtDisplayConfigPayload(sessionId: "ed-1", enabled: true, width: 2560, height: 1600, scaleFactor: 2.0, fps: 60, bitrateBps: 15_000_000, arrangementEdge: .right, codec: "hevc"))
        try assertRoundTrip(type: .extDisplayStatus, payload: ExtDisplayStatusPayload(sessionId: "ed-1", active: true, actualWidth: 2560, actualHeight: 1600, actualFps: 59.8, bitrateBps: 14_500_000, latencyMs: 11.4))
        try assertRoundTrip(type: .extDisplayTouch, payload: ExtDisplayTouchPayload(sessionId: "ed-1", action: "move", pointerId: 1, normX: 0.5, normY: 0.25, pressure: 0.8))

        // 6. BLE Instant Hotspot, Document Scanner & PDF Markup
        try assertRoundTrip(type: .hotspotRequest, payload: HotspotRequestPayload(requestId: "hs-1", action: "enable", prefer5Ghz: true, bleEphemeralTokenHex: "0200"))
        try assertRoundTrip(type: .hotspotStatus, payload: HotspotStatusPayload(requestId: "hs-1", enabled: true, ssid: "PixelHotspot", passphrase: "secret-passphrase", band: "5GHz", batteryPercent: 84, cellularSignalBars: 4))
        try assertRoundTrip(type: .docScanRequest, payload: DocScanRequestPayload(scanId: "ds-1", outputFormat: "pdf", autoCrop: true, enhanceContrast: true, runOcr: true, maxPages: 10))
        try assertRoundTrip(type: .docScanResult, payload: DocScanResultPayload(scanId: "ds-1", pageCount: 3, fileName: "Receipt.pdf", sizeBytes: 420_000, sha256: sampleSha, transferId: "tx-doc-1", extractedText: "Total $42.00"))
        try assertRoundTrip(type: .pdfMarkupSync, payload: PdfMarkupSyncPayload(documentId: "pdf-1", fileSha256: sampleSha, pageIndex: 0, annotations: [PdfMarkupAnnotationItem(annotationId: "a1", kind: "highlight", colorHex: "#FFEE00", strokeWidth: 4.0, normPoints: [0.1, 0.2, 0.8, 0.2], updatedAtMs: 1000)]))

        // 7. Biometric sudo/SSH & Single-App Mirror
        try assertRoundTrip(type: .bioAuthChallenge, payload: BioAuthChallengePayload(challengeId: "bio-1", kind: "sudo", promptTitle: "Approve sudo", commandSummary: "sudo brew services restart", hostName: "studio.local", userName: "vaibhav", nonceBase64URL: "abc123_-", expiresAtMs: 1_760_000_060_000))
        try assertRoundTrip(type: .bioAuthResponse, payload: BioAuthResponsePayload(challengeId: "bio-1", approved: true, signatureBase64URL: "sig_xyz", publicKeyFingerprint: sampleSha, biometricMethod: "fingerprint"))
        try assertRoundTrip(type: .singleAppMirrorLaunch, payload: SingleAppMirrorLaunchPayload(sessionId: "sam-1", packageName: "com.whatsapp", virtualDisplayWidth: 1080, virtualDisplayHeight: 1920))
        try assertRoundTrip(type: .singleAppMirrorStatus, payload: SingleAppMirrorStatusPayload(sessionId: "sam-1", packageName: "com.whatsapp", active: true, virtualDisplayId: 4, width: 1080, height: 1920, fallbackFullScreen: false))

        // 8. On-Device OCR, Live Webcam Controls & Voice-to-Mac Dictation
        try assertRoundTrip(type: .ocrRequest, payload: OcrRequestPayload(requestId: "ocr-1", sourceKind: "screenshot", imageBase64: "AQID", languageHints: ["en", "hi"]))
        try assertRoundTrip(type: .ocrResult, payload: OcrResultPayload(requestId: "ocr-1", fullText: "DroidLink v3.1.0", blocks: [OcrTextBlockItem(text: "DroidLink v3.1.0", confidence: 0.98, normX: 0.1, normY: 0.1, normWidth: 0.5, normHeight: 0.1)], detectedLanguage: "en", engine: "mlkit", latencyMs: 42))
        try assertRoundTrip(type: .webcamControlUpdate, payload: WebcamControlUpdatePayload(sessionId: "wc-1", cameraFacing: "back", zoomRatio: 2.0, exposureBias: 0.5, torchEnabled: false, autoFraming: true, portraitBlur: true, studioLight: true, micGainDb: 3.0, noiseSuppression: true))
        try assertRoundTrip(type: .webcamControlState, payload: WebcamControlStatePayload(sessionId: "wc-1", cameraFacing: "back", zoomRatio: 2.0, minZoomRatio: 0.5, maxZoomRatio: 10.0, exposureBias: 0.5, autoFraming: true, portraitBlur: true, studioLight: true, micGainDb: 3.0))
        try assertRoundTrip(type: .voiceDictationStart, payload: VoiceDictationStartPayload(sessionId: "vd-1", locale: "en-US", autoPunctuate: true, insertMode: "type_active_field"))
        try assertRoundTrip(type: .voiceDictationChunk, payload: VoiceDictationChunkPayload(sessionId: "vd-1", seq: 1, text: "Hello from Android", isFinal: true, confidence: 0.96))
        try assertRoundTrip(type: .voiceDictationStop, payload: VoiceDictationStopPayload(sessionId: "vd-1", finalText: "Hello from Android."))

        // 9. Smart OTP Auto-Fill, Browser Tab Handoff, Macro Deck & Privacy Blackout
        try assertRoundTrip(type: .otpAutofillRequest, payload: OtpAutofillRequestPayload(requestId: "otp-1", domain: "github.com", appName: "Safari", maxAgeSeconds: 90))
        try assertRoundTrip(type: .otpAutofillResult, payload: OtpAutofillResultPayload(requestId: "otp-1", otpId: "o1", code: "482910", sender: "GitHub", domainHint: "github.com", autoTyped: true, expiresAtMs: 1_760_000_090_000))
        try assertRoundTrip(type: .browserTabHandoff, payload: BrowserTabHandoffPayload(handoffId: "tab-1", url: "https://swift.org", title: "Swift.org", browserName: "Safari", scrollFraction: 0.35, sourcePlatform: "macos", openImmediately: true))
        try assertRoundTrip(type: .browserTabAck, payload: BrowserTabAckPayload(handoffId: "tab-1", opened: true, targetBrowser: "Chrome"))
        try assertRoundTrip(type: .macroDeckState, payload: MacroDeckStatePayload(deckId: "deck-1", profileName: "Dev", columns: 4, rows: 2, buttons: [MacroDeckButtonItem(buttonId: "b1", label: "Build", iconName: "hammer.fill", accentHex: "#007AFF", actionKind: "run_shortcut", isToggle: false, isActive: false)]))
        try assertRoundTrip(type: .macroDeckTrigger, payload: MacroDeckTriggerPayload(invocationId: "inv-1", deckId: "deck-1", buttonId: "b1", pressKind: "tap"))
        try assertRoundTrip(type: .macroDeckResult, payload: MacroDeckResultPayload(invocationId: "inv-1", buttonId: "b1", success: true, isActive: true, feedbackMessage: "Build started"))
        try assertRoundTrip(type: .privacyBlackoutSet, payload: PrivacyBlackoutSetPayload(enabled: true, dimBrightnessPercent: 0, lockScreenOnExit: false, reason: "mirroring"))
        try assertRoundTrip(type: .privacyBlackoutStatus, payload: PrivacyBlackoutStatusPayload(active: true, previousBrightnessPercent: 65, supported: true))

        // 10. Call Audio, Automation Triggers, Diagnostics & Eco Power
        try assertRoundTrip(type: .callAudioRoute, payload: CallAudioRoutePayload(callId: "call-1", route: "host_mic_speaker", hostAudioPort: 47929, sampleRateHz: 48_000, isActive: true))
        try assertRoundTrip(type: .automationTrigger, payload: AutomationTriggerPayload(triggerId: "at-1", ruleId: "rule-ble-near", eventKind: "ble_near", parameters: ["rssi": "-48"], triggeredAtMs: 1_760_000_000_000))
        try assertRoundTrip(type: .automationResult, payload: AutomationResultPayload(triggerId: "at-1", ruleId: "rule-ble-near", executed: true, message: "Unlocked"))
        try assertRoundTrip(type: .diagnosticsRequest, payload: DiagnosticsRequestPayload(requestId: "diag-1", includeTransportMetrics: true, includeRecentLogs: false))
        try assertRoundTrip(type: .diagnosticsReport, payload: DiagnosticsReportPayload(requestId: "diag-1", platform: "macos", transportMode: "wifi", rttMs: 4.2, packetLossPercent: 0.0, throughputMbps: 420.5, ecoPowerState: EcoPowerState.activeSession.rawValue, ecoPowerProfile: EcoPowerProfile.balancedAuto.rawValue, bleActive: true, pendingOfflineQueueCount: 2, uptimeSeconds: 3600, warnings: [], sampledAtMs: 1_760_000_000_000))
        try assertRoundTrip(type: .ecoPowerConfig, payload: EcoPowerConfigPayload(profile: EcoPowerProfile.ultraEco.rawValue, autoSleepEnabled: true, lowBatteryThresholdPercent: 20))
        try assertRoundTrip(type: .ecoPowerStatus, payload: EcoPowerStatusPayload(state: EcoPowerState.screenOffStandby.rawValue, profile: EcoPowerProfile.ultraEco.rawValue, heartbeatIntervalMs: 120_000, bleScanIntervalMs: 30_000, reason: "screen_off_standby", updatedAtMs: 1_760_000_000_000))
    }

    // MARK: - Compact Multi-Peer 15-Minute BLE Codec ([OPT-1] & [FIX-1])

    func testBleCompactBase64UrlMultiPeer15MinuteCodecAndScheduler() {
        let localFP = String(repeating: "10", count: 32)
        let peer1 = BlePairedPeer(peerId: "peer-mac-home", certFingerprint: String(repeating: "21", count: 32), displayName: "Home Mac")
        let peer2 = BlePairedPeer(peerId: "peer-win-office", certFingerprint: String(repeating: "32", count: 32), displayName: "Office PC")
        let peer3 = BlePairedPeer(peerId: "peer-linux-lab", certFingerprint: String(repeating: "43", count: 32), displayName: "Linux Lab")
        let allPeers = [peer1, peer2, peer3]
        let epoch: Int64 = 1_760_000_400

        // Verify 15-minute (900s) rotation window and compact 25-byte Base64URL encoding ("DL:" + 22 chars)
        XCTAssertEqual(DroidLinkBleSpec.rotationWindowSeconds, 900)

        let peer3Beacon = DroidLinkBleSpec.generateEphemeralPayload(
            localFingerprint: peer3.certFingerprint,
            peerFingerprint: localFP,
            epochSeconds: epoch
        )
        XCTAssertEqual(peer3Beacon.count, 16)

        let compactName = DroidLinkBleSpec.encodeCompactLocalName(peer3Beacon)
        XCTAssertTrue(compactName.hasPrefix("DL:"))
        XCTAssertEqual(compactName.count, 25) // "DL:" (3) + 22 Base64URL chars
        XCTAssertFalse(compactName.contains("="))
        XCTAssertFalse(compactName.contains("+"))
        XCTAssertFalse(compactName.contains("/"))
        // 2-byte BLE AD header + 25-byte LocalName = 27 bytes <= 31-byte BLE legacy advertisement packet
        XCTAssertLessThanOrEqual(compactName.utf8.count + 2, DroidLinkBleSpec.maxBleLegacyAdvPayloadBytes)

        // Decode from compact LocalName ("DL:<22-b64url>")
        XCTAssertEqual(DroidLinkBleSpec.decodeLocalName(compactName), peer3Beacon)

        // Decode backward-compatible legacy LocalName ("DL2:<32-hex>")
        let legacyName = "DL2:\(DroidLinkBleSpec.hexString(peer3Beacon))"
        XCTAssertEqual(DroidLinkBleSpec.decodeLocalName(legacyName), peer3Beacon)

        // Parse BOTH ServiceData and LocalName via CoreBluetooth advertisement dictionary
        let serviceDataAdv: [String: Any] = [
            CBAdvertisementDataServiceDataKey: [DroidLinkBleSpec.serviceUUID: peer3Beacon]
        ]
        let localNameAdv: [String: Any] = DroidLinkBleSpec.buildAdvertisementData(payload: peer3Beacon)

        let matchedFromServiceData = DroidLinkBleSpec.matchAdvertisement(
            fromAdvertisementData: serviceDataAdv,
            localFingerprint: localFP,
            pairedPeers: allPeers,
            nowEpochSeconds: epoch
        )
        XCTAssertEqual(matchedFromServiceData?.peer, peer3)

        let matchedFromLocalName = DroidLinkBleSpec.matchAdvertisement(
            fromAdvertisementData: localNameAdv,
            localFingerprint: localFP,
            pairedPeers: allPeers,
            nowEpochSeconds: epoch + 900 // adjacent 15-minute window allowed
        )
        XCTAssertEqual(matchedFromLocalName?.peer, peer3)

        // Must NOT match past +/- 1 window (2700s = 3 windows later)
        XCTAssertNil(
            DroidLinkBleSpec.matchAdvertisement(
                fromAdvertisementData: localNameAdv,
                localFingerprint: localFP,
                pairedPeers: allPeers,
                nowEpochSeconds: epoch + 2_700
            )
        )

        // MultiPeerBleRotationScheduler cycles fairly across ALL paired peers (never stuck on peer 1)
        let scheduler = MultiPeerBleRotationScheduler(localFingerprint: localFP, pairedPeers: allPeers)
        let ad0 = scheduler.nextAdvertisement(epochSeconds: epoch)
        let ad1 = scheduler.nextAdvertisement(epochSeconds: epoch)
        let ad2 = scheduler.nextAdvertisement(epochSeconds: epoch)
        let ad3 = scheduler.nextAdvertisement(epochSeconds: epoch)

        XCTAssertEqual(ad0?.peer, peer1)
        XCTAssertEqual(ad1?.peer, peer2)
        XCTAssertEqual(ad2?.peer, peer3)
        XCTAssertEqual(ad3?.peer, peer1)
        XCTAssertEqual(ad1?.compactLocalName.count, 25)

        // Scheduler inbound matching resolves second peer (not just first peer)
        let peer2Beacon = DroidLinkBleSpec.generateEphemeralPayload(
            localFingerprint: peer2.certFingerprint,
            peerFingerprint: localFP,
            epochSeconds: epoch
        )
        let matchedPeer2 = scheduler.matchInbound(
            serviceData: nil,
            localName: DroidLinkBleSpec.encodeCompactLocalName(peer2Beacon),
            nowEpochSeconds: epoch
        )
        XCTAssertEqual(matchedPeer2?.peer, peer2)
    }

    // MARK: - Smart Eco Power FSM (FEAT-12)

    func testEcoPowerFsmTransitionsAcrossProfiles() {
        let fsm = EcoPowerStateMachine(initialState: .activeSession, profile: .balancedAuto, nowEpochSeconds: 1_000)

        // Active user stays ACTIVE_SESSION
        let t1 = fsm.evaluate(input: EcoPowerInput(
            nowEpochSeconds: 1_050,
            hasActiveStreamOrTransfer: false,
            isScreenOn: true,
            isPeerReachable: true,
            lastUserActivityEpochSeconds: 1_040
        ))
        XCTAssertEqual(t1.to, .activeSession)
        XCTAssertFalse(t1.didChangeState)
        XCTAssertEqual(t1.policy.heartbeatIntervalMs, 10_000)

        // Idle >= 120s in Balanced Auto transitions to CONNECTED_IDLE
        let t2 = fsm.evaluate(input: EcoPowerInput(
            nowEpochSeconds: 1_200,
            hasActiveStreamOrTransfer: false,
            isScreenOn: true,
            isPeerReachable: true,
            lastUserActivityEpochSeconds: 1_040
        ))
        XCTAssertEqual(t2.from, .activeSession)
        XCTAssertEqual(t2.to, .connectedIdle)
        XCTAssertEqual(t2.policy.heartbeatIntervalMs, 30_000)

        // Screen off transitions to SCREEN_OFF_STANDBY
        let t3 = fsm.evaluate(input: EcoPowerInput(
            nowEpochSeconds: 1_250,
            hasActiveStreamOrTransfer: false,
            isScreenOn: false,
            isPeerReachable: true,
            lastUserActivityEpochSeconds: 1_040
        ))
        XCTAssertEqual(t3.to, .screenOffStandby)
        XCTAssertTrue(t3.policy.aggressiveDoze)

        // Screen off past deepSleepTimeout (900s in Balanced Auto) transitions to AWAY_DEEP_SLEEP
        let t4 = fsm.evaluate(input: EcoPowerInput(
            nowEpochSeconds: 2_200,
            hasActiveStreamOrTransfer: false,
            isScreenOn: false,
            isPeerReachable: true,
            lastUserActivityEpochSeconds: 1_040
        ))
        XCTAssertEqual(t4.to, .awayDeepSleep)
        XCTAssertFalse(t4.policy.allowBackgroundSync)

        // Active transfer wakes straight back to ACTIVE_SESSION
        let t5 = fsm.evaluate(input: EcoPowerInput(
            nowEpochSeconds: 2_210,
            hasActiveStreamOrTransfer: true,
            isScreenOn: false,
            isPeerReachable: true,
            lastUserActivityEpochSeconds: 1_040
        ))
        XCTAssertEqual(t5.to, .activeSession)

        // Performance profile while charging keeps screen-off in CONNECTED_IDLE (low latency)
        fsm.setProfile(.performance)
        let t6 = fsm.evaluate(input: EcoPowerInput(
            nowEpochSeconds: 2_300,
            hasActiveStreamOrTransfer: false,
            isScreenOn: false,
            isPeerReachable: true,
            lastUserActivityEpochSeconds: 2_200,
            batteryPercent: 95,
            isCharging: true
        ))
        XCTAssertEqual(t6.to, .connectedIdle)
        XCTAssertEqual(t6.policy.heartbeatIntervalMs, 15_000)

        // Ultra Eco throttles aggressively on low battery when idle, and goes to AWAY_DEEP_SLEEP if unreachable
        fsm.setProfile(.ultraEco)
        let t7 = fsm.evaluate(input: EcoPowerInput(
            nowEpochSeconds: 2_400,
            hasActiveStreamOrTransfer: false,
            isScreenOn: true,
            isPeerReachable: true,
            lastUserActivityEpochSeconds: 2_300,
            batteryPercent: 12,
            isCharging: false
        ))
        XCTAssertEqual(t7.to, .screenOffStandby)

        let t8 = fsm.evaluate(input: EcoPowerInput(
            nowEpochSeconds: 2_450,
            hasActiveStreamOrTransfer: false,
            isScreenOn: true,
            isPeerReachable: false,
            lastUserActivityEpochSeconds: 2_440
        ))
        XCTAssertEqual(t8.to, .awayDeepSleep)
        let wireStatus = t8.toWireStatusPayload()
        XCTAssertEqual(wireStatus.state, "AWAY_DEEP_SLEEP")
        XCTAssertEqual(wireStatus.profile, "Ultra Eco")
    }

    // MARK: - Delta Sync Rolling-Hash Diff/Patch & Conflict Detection (FEAT-21)

    func testDeltaSyncRollingHashDiffPatchAndConflictDetection() throws {
        // 1. Verify O(1) rollHash matches full rollingHash at every byte offset
        let sampleBytes = Array("The quick brown fox jumps over the lazy dog while syncing blocks over mTLS 1.3!".utf8)
        let win = 16
        var rolled = DeltaSyncEngine.rollingHash(sampleBytes[0..<win])
        for i in 1...(sampleBytes.count - win) {
            rolled = DeltaSyncEngine.rollHash(
                rolled,
                removing: sampleBytes[i - 1],
                adding: sampleBytes[i + win - 1],
                windowSize: win
            )
            let direct = DeltaSyncEngine.rollingHash(sampleBytes[i..<(i + win)])
            XCTAssertEqual(rolled, direct, "Rolling hash mismatch at offset \(i)")
        }

        // 2. Construct multi-block base file and mutate with insertion at front + middle edit + trailing bytes
        var baseData = Data()
        for blockIdx in 0..<8 {
            let chunk = Data(repeating: UInt8(65 + blockIdx), count: 128)
            baseData.append(chunk)
        }
        baseData.append(Data("TAIL_BLOCK_19_BYTES".utf8))

        let sig = try DeltaSyncEngine.computeSignature(
            data: baseData,
            relativePath: "Projects/report.txt",
            blockSize: 128,
            modifiedMs: 1_000,
            revisionId: "rev-1"
        )
        XCTAssertEqual(sig.blocks.count, 9)

        // Shift entire file by prepending 17 bytes, modifying block 3, keeping rest intact
        var targetData = Data("INSERTED_HEADER__".utf8)
        targetData.append(baseData.subdata(in: 0..<(3 * 128)))
        targetData.append(Data("EDITED_MIDDLE_CONTENT".utf8))
        targetData.append(baseData.subdata(in: (4 * 128)..<baseData.count))

        let patch = DeltaSyncEngine.computePatch(baseSignature: sig, targetData: targetData, targetRevisionId: "rev-2")
        XCTAssertGreaterThan(patch.savedBytes, 6 * 128)
        XCTAssertLessThan(patch.literalBytes, 100)

        // Wire round-trip of signature & patch
        let wireSig = sig.toWirePayload(syncRootId: "root-1")
        XCTAssertEqual(DeltaFileSignature.fromWirePayload(wireSig), sig)
        let wirePatch = patch.toWirePayload(syncRootId: "root-1")
        let roundTrippedPatch = try DeltaPatch.fromWirePayload(wirePatch)
        XCTAssertEqual(roundTrippedPatch, patch)

        // Apply patch -> bit-exact reconstruction
        let reconstructed = try DeltaSyncEngine.applyPatch(roundTrippedPatch, to: baseData)
        XCTAssertEqual(reconstructed, targetData)

        // Tampered base rejected
        var badBase = baseData
        badBase[0] ^= 0xFF
        XCTAssertThrowsError(try DeltaSyncEngine.applyPatch(patch, to: badBase))

        // 3. 3-way conflict detection
        let shaBase = DroidLinkCrypto.sha256Hex(baseData)
        let shaLocal = DroidLinkCrypto.sha256Hex(Data("local-edit".utf8))
        let shaRemote = DroidLinkCrypto.sha256Hex(Data("remote-edit".utf8))

        let identical = DeltaSyncEngine.detectConflict(
            relativePath: "Notes/a.md",
            commonAncestorSha256: shaBase,
            localSha256: shaLocal,
            remoteSha256: shaLocal,
            localModifiedMs: 2000,
            remoteModifiedMs: 2000,
            localDeviceId: "mac-1",
            remoteDeviceId: "android-1"
        )
        XCTAssertEqual(identical.resolution, .identical)
        XCTAssertNil(identical.conflictCopyPath)

        let ffLocal = DeltaSyncEngine.detectConflict(
            relativePath: "Notes/a.md",
            commonAncestorSha256: shaBase,
            localSha256: shaBase,
            remoteSha256: shaRemote,
            localModifiedMs: 1000,
            remoteModifiedMs: 2000,
            localDeviceId: "mac-1",
            remoteDeviceId: "android-1"
        )
        XCTAssertEqual(ffLocal.resolution, .fastForwardLocal)

        let ffRemote = DeltaSyncEngine.detectConflict(
            relativePath: "Notes/a.md",
            commonAncestorSha256: shaBase,
            localSha256: shaLocal,
            remoteSha256: shaBase,
            localModifiedMs: 2000,
            remoteModifiedMs: 1000,
            localDeviceId: "mac-1",
            remoteDeviceId: "android-1"
        )
        XCTAssertEqual(ffRemote.resolution, .fastForwardRemote)

        let trueConflict = DeltaSyncEngine.detectConflict(
            relativePath: "Notes/a.md",
            commonAncestorSha256: shaBase,
            localSha256: shaLocal,
            remoteSha256: shaRemote,
            localModifiedMs: 2000,
            remoteModifiedMs: 2500,
            localDeviceId: "mac-1",
            remoteDeviceId: "android-1"
        )
        XCTAssertEqual(trueConflict.resolution, .conflict)
        XCTAssertEqual(trueConflict.conflictCopyPath, "Notes/a.conflict-android-1-2500.md")
    }

    // MARK: - Offline Queue Ordering, SHA-256 Verification & Persistence (FEAT-19)

    func testOfflineQueueOrderingSha256VerificationRetriesAndPersistence() throws {
        let queueFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("dl_offline_queue_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: queueFile) }

        let store = OfflineQueueStore(storageURL: queueFile)

        // Reject mismatched SHA-256 on enqueue
        XCTAssertThrowsError(
            try store.enqueue(
                id: "bad-sha",
                peerDeviceId: "mac-1",
                kind: .clipboardPush,
                payloadData: Data("hello".utf8),
                expectedSha256Hex: String(repeating: "00", count: 32),
                nowMs: 1_000
            )
        )

        // Enqueue with varied priorities & timestamps to test deterministic ordering:
        // priority DESC -> createdAtMs ASC -> sequenceNumber ASC
        let low = try store.enqueue(id: "q-low", peerDeviceId: "mac-1", kind: .fileTransfer, priority: 10, payloadData: Data("low".utf8), nowMs: 1_000)
        let highSecond = try store.enqueue(id: "q-high-2", peerDeviceId: "mac-1", kind: .deltaPatch, priority: 90, payloadData: Data("high-2".utf8), nowMs: 1_050)
        let highFirst = try store.enqueue(id: "q-high-1", peerDeviceId: "mac-1", kind: .smsSend, priority: 90, payloadData: Data("high-1".utf8), nowMs: 1_010)
        let highTieA = try store.enqueue(id: "q-tie-a", peerDeviceId: "mac-1", kind: .command, priority: 90, payloadData: Data("tie-a".utf8), nowMs: 1_010)

        // Idempotency deduplication returns existing entry
        let dup = try store.enqueue(id: "q-dup", peerDeviceId: "mac-1", kind: .smsSend, priority: 90, payloadData: Data("high-1".utf8), nowMs: 1_020, idempotencyKey: highFirst.idempotencyKey)
        XCTAssertEqual(dup.id, highFirst.id)

        let orderedIds = store.orderedEntries(forPeer: "mac-1").map(\.id)
        XCTAssertEqual(orderedIds, [highFirst.id, highTieA.id, highSecond.id, low.id])

        // Dequeue highest priority ready item & verify SHA-256 integrity
        let dequeued = store.dequeueNextReady(forPeer: "mac-1", nowMs: 1_100)
        XCTAssertEqual(dequeued?.id, highFirst.id)
        XCTAssertEqual(dequeued?.decodeVerifiedPayloadData(), Data("high-1".utf8))

        // Reject wrong SHA-256 acknowledgement
        XCTAssertThrowsError(try store.markVerified(entryId: highFirst.id, observedSha256Hex: String(repeating: "ff", count: 32), nowMs: 1_150))

        // Accept matching SHA-256 acknowledgement
        let verified = try store.markVerified(entryId: highFirst.id, observedSha256Hex: highFirst.sha256Hex, nowMs: 1_150)
        XCTAssertEqual(verified.status, .verified)

        // Failure triggers exponential backoff and eventually dead-letter
        let retryEntry = try store.enqueue(id: "q-retry", peerDeviceId: "mac-2", kind: .command, priority: 50, payloadData: Data("cmd".utf8), nowMs: 2_000, maxAttempts: 2)
        _ = store.dequeueNextReady(forPeer: "mac-2", nowMs: 2_000)
        let failed1 = store.markFailed(entryId: retryEntry.id, errorMessage: "offline", nowMs: 2_100)
        XCTAssertEqual(failed1?.status, .failed)
        XCTAssertEqual(failed1?.nextRetryAtMs, 3_100) // +1000ms backoff
        XCTAssertNil(store.dequeueNextReady(forPeer: "mac-2", nowMs: 2_500))

        let retried = store.dequeueNextReady(forPeer: "mac-2", nowMs: 3_200)
        XCTAssertEqual(retried?.id, retryEntry.id)
        let dead = store.markFailed(entryId: retryEntry.id, errorMessage: "still offline", nowMs: 3_300)
        XCTAssertEqual(dead?.status, .deadLetter)

        // Reload from disk verifies persistence
        let reloaded = OfflineQueueStore(storageURL: queueFile)
        XCTAssertEqual(reloaded.orderedEntries(forPeer: "mac-1").map(\.id), [highTieA.id, highSecond.id, low.id])
        XCTAssertEqual(reloaded.entry(byId: highFirst.id)?.status, .verified)
        XCTAssertEqual(reloaded.entry(byId: retryEntry.id)?.status, .deadLetter)
    }

    // MARK: - 100% Offline Ed25519 License Verifier (FEAT-22)

    func testOfflineEd25519LicenseVerifierMatchingCommercialLicenseTerms() throws {
        let issuerKey = Curve25519.Signing.PrivateKey()
        let wrongKey = Curve25519.Signing.PrivateKey()
        let verifier = OfflineEd25519LicenseVerifier(keyId: "dl-prod-2026", publicKey: issuerKey.publicKey)
        let now: Int64 = 1_760_000_000

        // 1. Valid Enterprise Commercial license with mandatory COMMERCIAL_LICENSE.md attribution
        let enterprisePayload = DroidLinkLicensePayload(
            licenseId: "LIC-ENT-0001",
            licenseeName: "Acme Corp IT",
            organization: "Acme Corp",
            tier: .enterpriseSeat,
            seatCount: 250,
            features: ["*"],
            issuedAtEpochSeconds: now - 3600,
            expiresAtEpochSeconds: now + 86_400 * 365
        )
        let signedEnterprise = try OfflineEd25519LicenseVerifier.sign(
            payload: enterprisePayload,
            privateKey: issuerKey,
            keyId: "dl-prod-2026"
        )
        let enterpriseToken = signedEnterprise.toToken()
        let result = verifier.verify(token: enterpriseToken, nowEpochSeconds: now)
        XCTAssertEqual(
            result,
            .valid(
                payload: enterprisePayload,
                keyId: "dl-prod-2026",
                attributionRequired: OfflineEd25519LicenseVerifier.commercialAttributionNotice
            )
        )
        XCTAssertTrue(result.isValid)
        XCTAssertTrue(enterprisePayload.allowsFeature(DroidLinkCapabilities.vfsV3))

        // 2. Valid Perpetual Indie & Personal licenses
        let personalPayload = DroidLinkLicensePayload(
            licenseId: "LIC-PERS-0002",
            licenseeName: "Student Researcher",
            tier: .personal,
            seatCount: 1,
            features: [DroidLinkCapabilities.vfsV3],
            issuedAtEpochSeconds: now - 60,
            expiresAtEpochSeconds: nil
        )
        let signedPersonal = try OfflineEd25519LicenseVerifier.sign(payload: personalPayload, privateKey: issuerKey, keyId: "dl-prod-2026")
        let personalResult = verifier.verify(envelope: signedPersonal, nowEpochSeconds: now)
        XCTAssertTrue(personalResult.isValid)

        // 3. Expired license rejected
        let expiredResult = verifier.verify(token: enterpriseToken, nowEpochSeconds: now + 86_400 * 400)
        if case .expired(let decoded, _) = expiredResult {
            XCTAssertEqual(decoded.licenseId, "LIC-ENT-0001")
        } else {
            XCTFail("Expected .expired, got \(expiredResult)")
        }

        // 4. Not-yet-valid license rejected
        let notYetValidResult = verifier.verify(token: enterpriseToken, nowEpochSeconds: now - 10_000)
        if case .notYetValid = notYetValidResult {
            // expected
        } else {
            XCTFail("Expected .notYetValid, got \(notYetValidResult)")
        }

        // 5. Wrong signing key rejected
        let forged = try OfflineEd25519LicenseVerifier.sign(payload: enterprisePayload, privateKey: wrongKey, keyId: "dl-prod-2026")
        XCTAssertEqual(verifier.verify(envelope: forged, nowEpochSeconds: now), .invalidSignature)

        // 6. Tampered payload rejected
        var tamperedPayloadStr = signedEnterprise.payloadBase64URL
        let lastChar = tamperedPayloadStr.removeLast()
        tamperedPayloadStr.append(lastChar == "A" ? "B" : "A")
        let tamperedEnv = SignedLicenseEnvelope(
            keyId: signedEnterprise.keyId,
            payloadBase64URL: tamperedPayloadStr,
            signatureBase64URL: signedEnterprise.signatureBase64URL
        )
        XCTAssertEqual(verifier.verify(envelope: tamperedEnv, nowEpochSeconds: now), .invalidSignature)

        // 7. Unknown keyId rejected
        let unknownKeyEnv = SignedLicenseEnvelope(
            keyId: "unknown-key-99",
            payloadBase64URL: signedEnterprise.payloadBase64URL,
            signatureBase64URL: signedEnterprise.signatureBase64URL
        )
        XCTAssertEqual(verifier.verify(envelope: unknownKeyEnv, nowEpochSeconds: now), .unknownKeyId("unknown-key-99"))

        // 8. Missing mandatory COMMERCIAL_LICENSE.md attribution rejected even with valid signature
        let missingAttribution = DroidLinkLicensePayload(
            licenseId: "LIC-OEM-0003",
            licenseeName: "OEM Partner",
            tier: .oemWhiteLabel,
            seatCount: 1000,
            issuedAtEpochSeconds: now - 100,
            attributionNotice: "Unattributed Product"
        )
        let signedMissingAttr = try OfflineEd25519LicenseVerifier.sign(payload: missingAttribution, privateKey: issuerKey, keyId: "dl-prod-2026")
        XCTAssertEqual(verifier.verify(envelope: signedMissingAttr, nowEpochSeconds: now), .missingMandatoryAttribution)

        // 9. Malformed token rejected
        if case .malformedFormat = verifier.verify(token: "NOT-A-VALID-TOKEN", nowEpochSeconds: now) {
            // expected
        } else {
            XCTFail("Expected malformedFormat")
        }
    }
}
