// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import DroidLinkCore
import Foundation
import Security
import XCTest

final class DroidLinkCoreTests: XCTestCase {

    // MARK: - Protocol Version & iOS Capability Negotiation

    func testProtocolVersionAndAppMetadataInvariants() {
        XCTAssertEqual(DroidLinkAppMetadata.appVersion, "2.5.0")
        XCTAssertEqual(DroidLinkAppMetadata.protocolVersion, 2)
        XCTAssertEqual(DroidLinkPorts.protocolVersion, 2)
        XCTAssertEqual(DroidLinkPorts.wsPort, 47921)
        XCTAssertEqual(DroidLinkPorts.chunkedTransferPort, 47926)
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

        // Valid within current and adjacent 30s window
        XCTAssertTrue(DroidLinkBleSpec.verifyEphemeralPayload(beacon, localFingerprint: macFP, candidatePeerFingerprint: iosFP, nowEpochSeconds: nowEpoch))
        XCTAssertTrue(DroidLinkBleSpec.verifyEphemeralPayload(beacon, localFingerprint: macFP, candidatePeerFingerprint: iosFP, nowEpochSeconds: nowEpoch + 30))

        // Expired window rejected
        XCTAssertFalse(DroidLinkBleSpec.verifyEphemeralPayload(beacon, localFingerprint: macFP, candidatePeerFingerprint: iosFP, nowEpochSeconds: nowEpoch + 120))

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
}
