import Foundation
import Testing
@testable @preconcurrency import DroidLink

@Test func protocolNegotiatorIntersectsV2CapabilitiesAndFallsBackToV1() {
    let v2 = ProtocolNegotiator.negotiate(
        localVersion: 2,
        peerVersion: 2,
        localCapabilities: DroidLinkProtocol.Capability.defaultV2,
        peerCapabilities: [
            DroidLinkProtocol.Capability.files,
            DroidLinkProtocol.Capability.virtualWebcamV2,
            DroidLinkProtocol.Capability.bleProximityChipkaoV2,
            DroidLinkProtocol.Capability.chunkedTransferParallel,
            DroidLinkProtocol.Capability.multiHostPairingV2,
            "unknown_future_v3"
        ]
    )

    #expect(v2.protocolVersion == 2)
    #expect(v2.supports(DroidLinkProtocol.Capability.virtualWebcamV2))
    #expect(v2.supports(DroidLinkProtocol.Capability.bleProximityChipkaoV2))
    #expect(v2.supports(DroidLinkProtocol.Capability.chunkedTransferParallel))
    #expect(v2.supports(DroidLinkProtocol.Capability.multiHostPairingV2))
    #expect(!v2.supports("unknown_future_v3"))

    let v1 = ProtocolNegotiator.negotiate(
        localVersion: 2,
        peerVersion: nil,
        localCapabilities: DroidLinkProtocol.Capability.defaultV2,
        peerCapabilities: [DroidLinkProtocol.Capability.files, DroidLinkProtocol.Capability.virtualWebcamV2]
    )
    #expect(v1.protocolVersion == 1)
    #expect(v1.supports(DroidLinkProtocol.Capability.files))
    #expect(!v1.supports(DroidLinkProtocol.Capability.virtualWebcamV2))
}

@Test func bleEphemeralPayloadRotatesVerifiesAndRejectsTampering() {
    let fpMac = String(repeating: "BB", count: 32)
    let fpAndroid = String(repeating: "AA", count: 32)
    let epoch: Int64 = 1_750_000_020

    let beacon = DroidLinkBleSpec.generateEphemeralPayload(
        localFingerprint: fpAndroid,
        peerFingerprint: fpMac,
        epochSeconds: epoch
    )
    #expect(beacon.count == DroidLinkBleSpec.payloadLengthBytes)
    #expect(beacon[0] == DroidLinkBleSpec.payloadVersion)

    #expect(DroidLinkBleSpec.verifyEphemeralPayload(beacon, localFingerprint: fpMac, candidatePeerFingerprint: fpAndroid, nowEpochSeconds: epoch))
    #expect(DroidLinkBleSpec.verifyEphemeralPayload(beacon, localFingerprint: fpMac, candidatePeerFingerprint: fpAndroid, nowEpochSeconds: epoch + 900))
    #expect(!DroidLinkBleSpec.verifyEphemeralPayload(beacon, localFingerprint: fpMac, candidatePeerFingerprint: fpAndroid, nowEpochSeconds: epoch + 2_700))

    var tampered = beacon
    tampered[14] ^= 0xFF
    #expect(!DroidLinkBleSpec.verifyEphemeralPayload(tampered, localFingerprint: fpMac, candidatePeerFingerprint: fpAndroid, nowEpochSeconds: epoch))
}

@Test func proximityRssiFilterTriggersOnSustainedNearFieldAndAppliesHysteresis() {
    let filter = ProximityRssiFilter()
    let peerId = "pixel-9"

    var snap = filter.onSample(peerId: peerId, rssiDbm: -74, now: 0.0)
    #expect(!snap.isTriggered)

    // Bring phone next to Mac -> EMA crosses -52 dBm on the 4th near-field sample, then must sustain >= 1.5s
    snap = filter.onSample(peerId: peerId, rssiDbm: -45, now: 0.2)
    snap = filter.onSample(peerId: peerId, rssiDbm: -44, now: 0.5)
    snap = filter.onSample(peerId: peerId, rssiDbm: -44, now: 0.8)
    snap = filter.onSample(peerId: peerId, rssiDbm: -44, now: 1.0)
    #expect(snap.smoothedRssi > -52.0)
    #expect(!snap.isTriggered)

    snap = filter.onSample(peerId: peerId, rssiDbm: -44, now: 2.0)
    #expect(!snap.isTriggered)

    snap = filter.onSample(peerId: peerId, rssiDbm: -44, now: 2.6)
    #expect(snap.isTriggered)

    // Hold inside hysteresis dead-band (-57 dBm)
    snap = filter.onSample(peerId: peerId, rssiDbm: -57, now: 3.5)
    snap = filter.onSample(peerId: peerId, rssiDbm: -57, now: 5.5)
    #expect(snap.isTriggered)

    // Drop below -62 dBm for >= 2.0s -> releases
    snap = filter.onSample(peerId: peerId, rssiDbm: -76, now: 6.0)
    snap = filter.onSample(peerId: peerId, rssiDbm: -76, now: 6.5)
    #expect(snap.isTriggered)
    snap = filter.onSample(peerId: peerId, rssiDbm: -76, now: 8.6)
    #expect(!snap.isTriggered)
}

@Test func chunkTransferPlannerAndSqliteHistoryStoreSupportVerifiedResumeAndSearch() {
    let small = ChunkTransferPlanner.plan(forSize: 3 * 1024 * 1024)
    #expect(!small.useParallelChunking)
    #expect(small.parallelStreams == 1)

    let medium = ChunkTransferPlanner.plan(forSize: 12 * 1024 * 1024)
    #expect(medium.useParallelChunking)
    #expect(medium.chunkSizeBytes == ChunkTransferPlanner.chunkSize2MB)
    #expect(medium.parallelStreams == 4)
    #expect(medium.chunks.count == 6)

    let large = ChunkTransferPlanner.plan(forSize: 320 * 1024 * 1024)
    #expect(large.chunkSizeBytes == ChunkTransferPlanner.chunkSize4MB)
    #expect(large.parallelStreams == 6)

    let store = TransferHistoryStore(databasePath: ":memory:")
    let rec = TransferHistoryRecord(
        transferId: "mac-xfer-1",
        fileName: "DemoClip_4K.mov",
        mimeType: "video/quicktime",
        direction: .outbound,
        peerDeviceId: "pixel-9",
        peerName: "Pixel 9 Pro",
        localPath: "/tmp/DemoClip_4K.mov",
        totalBytes: 8 * 1024 * 1024,
        bytesTransferred: 0,
        chunkSizeBytes: ChunkTransferPlanner.chunkSize2MB,
        totalChunks: 4,
        verifiedChunks: 0,
        parallelStreams: 4,
        fileSha256: String(repeating: "ab", count: 32),
        status: .running
    )
    store.upsertRecord(rec)
    store.upsertChunk(TransferChunkRecord(transferId: "mac-xfer-1", chunkIndex: 0, offsetBytes: 0, lengthBytes: 2 * 1024 * 1024, sha256Hex: String(repeating: "11", count: 32), verified: true))
    store.upsertChunk(TransferChunkRecord(transferId: "mac-xfer-1", chunkIndex: 2, offsetBytes: 4 * 1024 * 1024, lengthBytes: 2 * 1024 * 1024, sha256Hex: String(repeating: "22", count: 32), verified: true))

    #expect(store.verifiedChunkIndices(for: "mac-xfer-1") == Set([0, 2]))
    #expect(store.verifiedBytesTotal(for: "mac-xfer-1") == 4 * 1024 * 1024)
    #expect(store.search(query: "DemoClip").count == 1)
    #expect(store.search(query: "Pixel 9").count == 1)
    #expect(store.search(query: "Missing").isEmpty)
}

@Test func webcamPresetsAndCameraExtensionStatusesAreWellDefined() {
    #expect(WebcamResolutionPreset.hd720p.width == 1280)
    #expect(WebcamResolutionPreset.hd720p.height == 720)
    #expect(WebcamResolutionPreset.fhd1080p.width == 1920)
    #expect(WebcamResolutionPreset.fhd1080p.height == 1080)
    #expect(CameraExtensionStatus.notInstalled.displayLabel == "Not Installed")
    #expect(CameraExtensionStatus.pendingApproval.displayLabel == "Pending Approval")
    #expect(CameraExtensionStatus.active.displayLabel == "Active")
}
