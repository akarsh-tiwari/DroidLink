// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import DroidLinkCore
import Foundation
import Testing
@testable @preconcurrency import DroidLink

// MARK: - Deterministic Test Helpers

private final class Batch5MockRouter: DroidLinkTransportRouter, @unchecked Sendable {
    struct RecordedMessage: Sendable {
        let type: MessageType
        let payloadData: Data
        let targetDeviceId: String?
    }

    let localDeviceId: String
    private let lock = NSLock()
    private var messages: [RecordedMessage] = []
    var onSend: (@Sendable (MessageType, Data, String?) -> Void)?

    init(localDeviceId: String = "mac-batch5-test") {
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
        let hook = onSend
        lock.unlock()
        hook?(type, data, targetDeviceId)
    }

    func snapshot() -> [RecordedMessage] {
        lock.lock()
        defer { lock.unlock() }
        return messages
    }

    func waitForMessageCount(_ expected: Int, timeoutMs: Int = 1200) async {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            if snapshot().count >= expected { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private func makeBatch5Envelope<P: Codable>(
    deviceId: String = "android-batch5-peer",
    type: MessageType,
    payload: P
) throws -> RawWireEnvelope {
    let encoded = try ProtocolCodec.encoder.encode(payload)
    let dict = try ProtocolCodec.decoder.decode([String: JSONValue].self, from: encoded)
    return RawWireEnvelope(deviceId: deviceId, type: type, payload: dict)
}

private func makeBatch5TempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@MainActor
private func waitUntilBatch5(_ condition: () -> Bool, timeoutSeconds: Double = 10.0) async throws {
    let start = Date()
    while !condition(), Date().timeIntervalSince(start) < timeoutSeconds {
        try await Task.sleep(for: .milliseconds(20))
    }
}

// MARK: - [FEAT-1] FileProviderBridgeIPC & WirelessVfsClient Tests

@Test func feat1FileProviderBridgeIpcSnapshotCommandResponseAndNormalization() throws {
    let dir = try makeBatch5TempDir("droidlink_fp_ipc")
    defer { try? FileManager.default.removeItem(at: dir) }

    #expect(FileProviderBridgeIPC.normalizeVirtualPath("/storage/emulated/0/DCIM/Camera") == "/DCIM/Camera")
    #expect(FileProviderBridgeIPC.normalizeVirtualPath("/sdcard/Download/../secret.txt") == "/Download/secret.txt")
    #expect(FileProviderBridgeIPC.normalizeVirtualPath("/") == "/")
    #expect(FileProviderBridgeIPC.parentVirtualPath(of: "/DCIM/Camera/IMG_01.jpg") == "/DCIM/Camera")
    #expect(FileProviderBridgeIPC.parentVirtualPath(of: "/DCIM") == "/")

    let ipc = FileProviderBridgeIPC(customRootDirectory: dir)
    let item = FileProviderCachedItem(
        path: "/Download/report.pdf",
        parentPath: "/Download",
        name: "report.pdf",
        isDirectory: false,
        sizeBytes: 4096,
        modifiedMs: 1_750_000_000_000,
        mimeType: "application/pdf"
    )
    let snap = FileProviderMountSnapshot(
        domainIdentifier: FileProviderBridgeIPC.domainIdentifier,
        deviceId: "pixel-9",
        deviceName: "Pixel 9 Pro",
        isConnected: true,
        itemsByParent: ["/Download": [item]]
    )
    try ipc.writeSnapshot(snap)
    let restored = try #require(ipc.readSnapshot())
    #expect(restored.deviceName == "Pixel 9 Pro")
    #expect(restored.itemsByParent["/Download"]?.first?.name == "report.pdf")

    let cmd = FileProviderBridgeCommand(commandId: "cmd-42", kind: .pull, path: "/Download/report.pdf")
    try ipc.enqueueCommand(cmd)
    let drained = ipc.drainCommands()
    #expect(drained.count == 1)
    #expect(drained.first?.commandId == "cmd-42")
    #expect(ipc.drainCommands().isEmpty)

    let resp = FileProviderBridgeResponse(commandId: "cmd-42", success: true, localFilePath: "/tmp/report.pdf")
    try ipc.writeResponse(resp)
    let consumed = try #require(ipc.consumeResponse(commandId: "cmd-42"))
    #expect(consumed.success)
    #expect(consumed.localFilePath == "/tmp/report.pdf")
    #expect(ipc.consumeResponse(commandId: "cmd-42") == nil)
}

@MainActor
@Test func feat1WirelessVfsClientListPullShaVerificationAndThumbnailCache() async throws {
    let dir = try makeBatch5TempDir("droidlink_vfs_client")
    defer { try? FileManager.default.removeItem(at: dir) }

    let ipc = FileProviderBridgeIPC(customRootDirectory: dir.appendingPathComponent("ipc", isDirectory: true))
    let router = Batch5MockRouter()
    let client = WirelessVfsClient(
        router: router,
        bridgeIPC: ipc,
        quickLookStagingDir: dir.appendingPathComponent("ql", isDirectory: true)
    )

    let payloadBytes = Data("Zero-ADB Wireless mTLS VFS file payload".utf8)
    let validSha = DroidLinkCrypto.sha256Hex(payloadBytes, uppercase: false)
    var tamperNextPull = false

    router.onSend = { [weak client] type, data, _ in
        Task { @MainActor [weak client] in
            guard let client else { return }
            switch type {
            case .fsList:
                if let req = try? ProtocolCodec.decoder.decode(FsListPayload.self, from: data) {
                    let resp = FsListResponsePayload(
                        requestId: req.requestId,
                        path: "/Download",
                        entries: [
                            VfsEntryItem(
                                name: "notes.txt",
                                path: "/Download/notes.txt",
                                isDirectory: false,
                                sizeBytes: Int64(payloadBytes.count),
                                modifiedMs: 1_750_000_000_000,
                                mimeType: "text/plain"
                            )
                        ]
                    )
                    if let env = try? makeBatch5Envelope(type: .fsListResponse, payload: resp) {
                        await client.handle(envelope: env)
                    }
                }
            case .fsThumbnail:
                if let req = try? ProtocolCodec.decoder.decode(FsThumbnailPayload.self, from: data) {
                    let resp = FsThumbnailResponsePayload(
                        requestId: req.requestId,
                        path: req.path,
                        mimeType: "image/jpeg",
                        width: 120,
                        height: 90,
                        thumbnailBase64: Data([0xFF, 0xD8, 0xFF, 0xD9]).base64EncodedString()
                    )
                    if let env = try? makeBatch5Envelope(type: .fsThumbnailResponse, payload: resp) {
                        await client.handle(envelope: env)
                    }
                }
            case .fsRangePull:
                if let req = try? ProtocolCodec.decoder.decode(FsRangePullPayload.self, from: data) {
                    let resp = FsRangePullResponsePayload(
                        requestId: req.requestId,
                        path: req.path,
                        offsetBytes: 0,
                        totalBytes: Int64(payloadBytes.count),
                        dataBase64: payloadBytes.base64EncodedString(),
                        chunkSha256: tamperNextPull ? String(repeating: "0", count: 64) : validSha,
                        eof: true
                    )
                    if let env = try? makeBatch5Envelope(type: .fsRangePullResponse, payload: resp) {
                        await client.handle(envelope: env)
                    }
                }
            default:
                break
            }
        }
    }

    let listResp = try #require(await client.list(path: "/Download"))
    #expect(listResp.entries.count == 1)
    #expect(client.cachedListings["/Download"]?.first?.name == "notes.txt")
    #expect(ipc.readSnapshot()?.itemsByParent["/Download"]?.count == 1)

    let thumb = try #require(await client.thumbnail(path: "/Download/photo.jpg"))
    #expect(thumb == Data([0xFF, 0xD8, 0xFF, 0xD9]))
    #expect(client.thumbnailDataByPath["/Download/photo.jpg"] == thumb)

    // Valid pull verifies chunk SHA-256 and writes exact file bytes
    let staged = try #require(await client.stageForQuickLook(remotePath: "/Download/notes.txt", fileName: "notes.txt"))
    #expect(try Data(contentsOf: staged) == payloadBytes)

    // Tampered chunk SHA-256 MUST fail verification
    tamperNextPull = true
    let badDest = dir.appendingPathComponent("tampered.txt")
    let badOk = await client.pullFile(remotePath: "/Download/notes.txt", to: badDest)
    #expect(!badOk)
    #expect(client.lastVfsError?.contains("SHA-256") == true)
}

// MARK: - [FEAT-21] Delta Sync Patching, Conflict Resolution & Camera Roll Lazy Preview

@MainActor
@Test func feat21DeltaSyncPatchConflictsAndCameraRollLazyFetch() async throws {
    let dir = try makeBatch5TempDir("droidlink_delta_mac")
    defer { try? FileManager.default.removeItem(at: dir) }

    let router = Batch5MockRouter()
    let module = FileAndFolderSyncModule(
        router: router,
        downloadsDirectory: dir.appendingPathComponent("dl", isDirectory: true),
        photoBackupDirectory: dir.appendingPathComponent("photos", isDirectory: true),
        syncFolderURL: dir.appendingPathComponent("sync", isDirectory: true)
    )

    // 1. Seed local file and apply incoming rolling-hash DeltaPatchPayload
    let baseData = Data((0..<8192).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 5) })
    var targetData = baseData
    targetData.replaceSubrange(2048..<2064, with: Data("DROIDLINK_V310__".utf8))

    let localFileURL = module.syncFolderURL.appendingPathComponent("design.bin")
    try baseData.write(to: localFileURL)

    let baseSig = try DeltaSyncEngine.computeSignature(
        data: baseData,
        relativePath: "design.bin",
        blockSize: 1024,
        modifiedMs: 1_750_000_000_000,
        revisionId: "r1"
    )
    let patch = DeltaSyncEngine.computePatch(baseSignature: baseSig, targetData: targetData, targetRevisionId: "r2")
    #expect(patch.savedBytes >= 6144)

    await module.handle(envelope: try makeBatch5Envelope(type: .deltaPatch, payload: patch.toWirePayload(syncRootId: "default_sync")))
    #expect(try Data(contentsOf: localFileURL) == targetData)
    await router.waitForMessageCount(1)
    #expect(router.snapshot().contains { $0.type == .deltaPatchAck })

    // 2. Simultaneous divergent edit produces deterministic DeltaConflictPayload and resolves via keepBoth
    let ancestorSha = DroidLinkCrypto.sha256Hex(targetData, uppercase: false)
    module.recordSyncedAncestor(relativePath: "design.bin", sha256: ancestorSha)

    let macEdited = Data("Mac local edit".utf8)
    try macEdited.write(to: localFileURL)
    let phoneSig = try DeltaSyncEngine.computeSignature(
        data: Data("Phone remote edit".utf8),
        relativePath: "design.bin",
        blockSize: 1024,
        modifiedMs: 1_750_000_099_000,
        revisionId: "phone-r3"
    )
    await module.handle(envelope: try makeBatch5Envelope(type: .deltaSig, payload: phoneSig.toWirePayload(syncRootId: "default_sync")))
    #expect(module.pendingDeltaConflicts.count == 1)
    #expect(module.pendingDeltaConflicts.first?.relativePath == "design.bin")

    await module.resolveDeltaConflict(relativePath: "design.bin", choice: .keepBoth, deviceId: "android-batch5-peer")
    #expect(module.pendingDeltaConflicts.isEmpty)
    let filesInSync = try FileManager.default.contentsOfDirectory(atPath: module.syncFolderURL.path)
    #expect(filesInSync.contains { $0.contains(".conflict-") })

    // 3. Camera Roll Lazy Preview: thumbnails load without eagerly fetching full-res originals
    let rollList = CameraRollListResponsePayload(
        requestId: "req-roll-1",
        items: [
            CameraRollMediaItem(
                mediaId: "media-101",
                fileName: "IMG_2026.jpg",
                mimeType: "image/jpeg",
                sizeBytes: 4_500_000,
                width: 4032,
                height: 3024,
                takenAtMs: 1_750_000_100_000
            )
        ]
    )
    await module.handle(envelope: try makeBatch5Envelope(type: .cameraRollListResponse, payload: rollList))
    #expect(module.cameraRollItems.count == 1)
    #expect(module.fetchedCameraRollURLs.isEmpty)

    let thumbPayload = CameraRollThumbResponsePayload(
        requestId: "req-thumb-1",
        thumbnails: [
            CameraRollThumbItem(
                mediaId: "media-101",
                width: 240,
                height: 180,
                thumbnailBase64: Data([0xFF, 0xD8, 0xFF, 0xD9]).base64EncodedString()
            )
        ]
    )
    await module.handle(envelope: try makeBatch5Envelope(type: .cameraRollThumbResponse, payload: thumbPayload))
    #expect(module.cameraRollThumbnails["media-101"] == Data([0xFF, 0xD8, 0xFF, 0xD9]))
    #expect(module.fetchedCameraRollURLs.isEmpty)

    // Explicit on-demand original fetch sends .cameraRollFetch
    let beforeFetchCount = router.snapshot().count
    module.fetchCameraRollOriginal(mediaId: "media-101", deviceId: "android-batch5-peer")
    await router.waitForMessageCount(beforeFetchCount + 1)
    #expect(router.snapshot().contains { $0.type == .cameraRollFetch })
}

// MARK: - [FEAT-2] Outbound Google Quick Share Sender (UKEY2 + 4-Digit PIN + File Delivery)

@MainActor
@Test(.timeLimit(.minutes(1))) func feat2QuickShareSenderEndpointParsingAndLoopbackUkey2Transfer() async throws {
    // 1. Parse Bonjour TXT `n` EndpointInfo base64 payload
    let endpointInfo = EndpointInfo(name: "Pixel 9 Pro", kind: .phone)
    let encodedN = endpointInfo.encoded.urlSafeBase64
    let parsed = try #require(QuickShareNearbyDevice.parseEndpointInfoBase64(encodedN))
    #expect(parsed.name == "Pixel 9 Pro")
    #expect(parsed.kindRaw == EndpointInfo.Kind.phone.rawValue)

    // 2. End-to-end loopback UKEY2 handshake, matching 4-digit PIN, and encrypted file transfer
    let tempDir = try makeBatch5TempDir("droidlink_qs_outbound")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let saveFolder = tempDir.appendingPathComponent("received", isDirectory: true)
    try FileManager.default.createDirectory(at: saveFolder, withIntermediateDirectories: true)

    let sourceFile = tempDir.appendingPathComponent("shared_photo.jpg")
    let sourceBytes = Data((0..<128_000).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 11) })
    try sourceBytes.write(to: sourceFile)

    let receiver = QuickShareReceiver()
    defer { receiver.stopAndWait() }

    var receiverStatus = QuickShareReceiver.Status.off
    var offeredShare: IncomingShare?
    var finishedResult: ShareResult?

    receiver.onStatus = { status in MainActor.assumeIsolated { receiverStatus = status } }
    receiver.onRequest = { share in
        MainActor.assumeIsolated {
            offeredShare = share
            receiver.answer(share.id, accept: true)
        }
    }
    receiver.onFinished = { _, result in MainActor.assumeIsolated { finishedResult = result } }
    receiver.start(.init(name: "Pixel 9 Receiver", saveFolder: saveFolder, onLocalNetwork: false))

    try await waitUntilBatch5 { receiverStatus == .on(name: "Pixel 9 Receiver") }
    let port = try #require(receiver.port)

    let sender = QuickShareSender()
    sender.sendFiles([sourceFile], toHost: "127.0.0.1", port: port, targetDeviceName: "Pixel 9 Receiver")

    try await waitUntilBatch5 {
        if case .completed = sender.state, finishedResult != nil { return true }
        if case .failed = sender.state { return true }
        return false
    }

    guard case .completed(let deviceName, let fileCount) = sender.state else {
        Issue.record("Expected QuickShareSender .completed, got \(sender.state)")
        return
    }
    #expect(deviceName == "Pixel 9 Receiver")
    #expect(fileCount == 1)
    let share = try #require(offeredShare)
    #expect(share.code.count == 4)
    #expect(share.code.allSatisfy { $0.isNumber })
    let receivedData = try Data(contentsOf: saveFolder.appendingPathComponent("shared_photo.jpg"))
    #expect(receivedData == sourceBytes)
}

// MARK: - [FEAT-14] Zero-ADB Wireless .apk SHA-256 Request & Status Flow

@MainActor
@Test func feat14ApkInstallRequestSha256VerificationAndStatusTracking() async throws {
    let dir = try makeBatch5TempDir("droidlink_apk_mac")
    defer { try? FileManager.default.removeItem(at: dir) }

    let router = Batch5MockRouter()
    let module = FileAndFolderSyncModule(
        router: router,
        downloadsDirectory: dir.appendingPathComponent("dl", isDirectory: true),
        photoBackupDirectory: dir.appendingPathComponent("photos", isDirectory: true),
        syncFolderURL: dir.appendingPathComponent("sync", isDirectory: true)
    )

    let apkURL = dir.appendingPathComponent("DroidLinkTest.apk")
    let apkData = Data("PK\u{03}\u{04}synthetic-apk-bytes".utf8)
    try apkData.write(to: apkURL)

    let txtURL = dir.appendingPathComponent("readme.txt")
    try Data("not an apk".utf8).write(to: txtURL)

    // Non-APK file MUST be rejected
    #expect(await module.buildApkInstallRequest(fileURL: txtURL, transferId: "tx-bad") == nil)

    // Valid APK builds request with exact 64-hex SHA-256 and size
    let req = try #require(await module.buildApkInstallRequest(fileURL: apkURL, transferId: "tx-apk-1"))
    #expect(req.fileName == "DroidLinkTest.apk")
    #expect(req.sizeBytes == Int64(apkData.count))
    #expect(req.sha256 == DroidLinkCrypto.sha256Hex(apkData, uppercase: false))

    await module.sendApkInstallRequest(req, toDeviceId: "android-batch5-peer")
    #expect(module.apkInstallStatuses[req.installId]?.state == "streaming")
    #expect(router.snapshot().contains { $0.type == .apkInstallRequest })

    let statusUpdate = ApkInstallStatusPayload(
        installId: req.installId,
        packageName: "com.droidlink.sample",
        state: "installed",
        errorMessage: nil
    )
    await module.handle(envelope: try makeBatch5Envelope(type: .apkInstallStatus, payload: statusUpdate))
    #expect(module.apkInstallStatuses[req.installId]?.state == "installed")
    #expect(module.apkInstallStatuses[req.installId]?.packageName == "com.droidlink.sample")
}

// MARK: - [FEAT-10] 100% On-Device OCR Entity Parsing (URLs, UPI IDs, Tracking, QR)

@Test func feat10OcrEntityExtractorParsesUrlsUpiTrackingAndQrPayloads() {
    let ocrText = """
    Visit https://droidlink.local/docs or www.example.org/help for setup.
    UPI: vaibhav@okhdfcbank — note that regular email user@gmail.com is not a UPI handle.
    Shipment UPS 1Z999AA10123456784 and India Post EM123456789IN.
    Tracking #: AB1234567890
    upi://pay?pa=coffee.shop@ybl&pn=Cafe&am=99
    """

    let entities = OcrEntityExtractor.extract(
        from: ocrText,
        detectedQrPayloads: ["WIFI:T:WPA;S:MacDesk;P:pass123;;"]
    )

    #expect(entities.urls.contains("https://droidlink.local/docs"))
    #expect(entities.urls.contains("https://www.example.org/help"))

    #expect(entities.upiIds.contains("vaibhav@okhdfcbank"))
    #expect(entities.upiIds.contains("coffee.shop@ybl"))
    #expect(!entities.upiIds.contains("user@gmail.com"))
    #expect(!entities.upiIds.contains("user@gmail"))

    #expect(entities.trackingNumbers.contains("1Z999AA10123456784"))
    #expect(entities.trackingNumbers.contains("EM123456789IN"))
    #expect(entities.trackingNumbers.contains("AB1234567890"))

    #expect(entities.qrPayloads.contains("WIFI:T:WPA;S:MacDesk;P:pass123;;"))
    #expect(entities.qrPayloads.contains { $0.hasPrefix("upi://pay?") })
}
