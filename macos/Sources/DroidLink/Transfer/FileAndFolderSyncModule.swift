import Foundation
import AppKit
import SwiftUI
import Network
import CryptoKit
import DroidLinkCore

public enum DeltaConflictChoice: String, CaseIterable, Sendable {
    case keepLocal = "keep_local"
    case keepRemote = "keep_remote"
    case keepBoth = "keep_both"
}

public struct ActiveFileTransfer: Identifiable, Equatable, Sendable {
    public var id: String { transferId }
    public let transferId: String
    public let deviceId: String
    public let fileName: String
    public let direction: String // "incoming" | "outgoing"
    public let totalBytes: Int64
    public var bytesTransferred: Int64
    public var speedMBps: Double
    public var etaSeconds: Double?
    public var status: String // "pending" | "transferring" | "completed" | "failed" | "rejected"
    public var savedPath: String?
    public var isPhotoBackup: Bool
}

/// AirDrop-grade multi-file & folder transfer (live MB/s, ETA, SHA-256 integrity, Accept/Decline + Auto-Accept),
/// Auto Photo Backup receiver (`~/Pictures/DroidLink Backup`), Two-Way Folder Sync, and 1-Click Open Link/Text.
@MainActor
public final class FileAndFolderSyncModule: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var transfers: [ActiveFileTransfer] = []
    @Published public private(set) var pendingIncomingOffers: [(deviceId: String, offer: FileOfferPayload)] = []
    @Published public private(set) var photoBackupStatusByDevice: [String: PhotoBackupStatusPayload] = [:]
    @Published public private(set) var backedUpPhotoCount: Int = 0
    @Published public var autoAcceptTrustedDevices: Bool = true
    @Published public var syncFolderURL: URL
    @Published public private(set) var pendingDeltaConflicts: [DeltaConflictPayload] = []
    @Published public private(set) var lastDeltaSummary: String = "Rolling-hash Adler-32 + SHA-256 Delta Sync ready"
    @Published public private(set) var cameraRollItems: [CameraRollMediaItem] = []
    @Published public private(set) var cameraRollThumbnails: [String: Data] = [:]
    @Published public private(set) var fetchedCameraRollURLs: [String: URL] = [:]
    @Published public private(set) var apkInstallStatuses: [String: ApkInstallStatusPayload] = [:]

    public let handledTypes: Set<MessageType> = [
        .fileOffer,
        .fileAccept,
        .fileReject,
        .fileProgress,
        .fileComplete,
        .folderSyncManifest,
        .folderSyncDiff,
        .deltaSig,
        .deltaPatch,
        .deltaPatchAck,
        .deltaConflict,
        .cameraRollListResponse,
        .cameraRollThumbResponse,
        .cameraRollFetchResponse,
        .apkInstallStatus,
        .photoBackupStatus,
        .photoBackupOffer,
        .openLink
    ]

    private weak var router: DroidLinkTransportRouter?
    private let downloadsDir: URL
    private let photoBackupDir: URL
    private let photoIndexURL: URL
    private let ancestorIndexURL: URL
    private var backedUpSha256Set: Set<String> = []
    private var ancestorShaByPath: [String: String] = [:]
    private var pendingCameraRollFetchTransferIds: [String: String] = [:]
    private var outgoingFileURLs: [String: URL] = [:]
    private var expectedIncomingOffers: [String: (deviceId: String, offer: FileOfferPayload, destURL: URL, isPhotoBackup: Bool)] = [:]
    private var fileServerListener: NWListener?
    private let ioQueue = DispatchQueue(label: "com.droidlink.macos.fileio", qos: .userInitiated)

    public init(
        router: DroidLinkTransportRouter? = nil,
        downloadsDirectory: URL? = nil,
        photoBackupDirectory: URL? = nil,
        syncFolderURL: URL? = nil
    ) {
        self.router = router
        let home = FileManager.default.homeDirectoryForCurrentUser
        let resolvedDownloadsDir = downloadsDirectory ?? home.appendingPathComponent("Downloads/DroidLink", isDirectory: true)
        let resolvedPhotoBackupDir = photoBackupDirectory ?? home.appendingPathComponent("Pictures/DroidLink Backup", isDirectory: true)
        let resolvedSyncFolderURL = syncFolderURL ?? home.appendingPathComponent("Documents/DroidLink Sync", isDirectory: true)
        self.downloadsDir = resolvedDownloadsDir
        self.photoBackupDir = resolvedPhotoBackupDir
        self.syncFolderURL = resolvedSyncFolderURL
        self.photoIndexURL = resolvedPhotoBackupDir.appendingPathComponent(".backup-index.json")
        self.ancestorIndexURL = resolvedSyncFolderURL.appendingPathComponent(".delta-ancestors.json")

        try? FileManager.default.createDirectory(at: resolvedDownloadsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: resolvedPhotoBackupDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: resolvedSyncFolderURL, withIntermediateDirectories: true)
        loadPhotoBackupIndex()
        loadAncestorIndex()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func startFileServer() {
        guard fileServerListener == nil else { return }
        guard let port = NWEndpoint.Port(rawValue: DroidLinkPorts.filePort) else { return }
        do {
            let listener = try NWListener(using: .tcp, on: port)
            listener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor [weak self] in
                    self?.handleIncomingFileSocket(conn)
                }
            }
            listener.start(queue: ioQueue)
            fileServerListener = listener
        } catch {
            NSLog("[DroidLink][File] Failed to bind filePort \(DroidLinkPorts.filePort): \(error.localizedDescription)")
        }
    }

    public func stopFileServer() {
        fileServerListener?.cancel()
        fileServerListener = nil
    }

    // MARK: - Outgoing AirDrop-Style Multi-File & Folder Send

    public func sendFiles(_ urls: [URL], toDeviceId deviceId: String, batchId: String = UUID().uuidString) {
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                sendDirectoryRecursively(url, rootName: url.lastPathComponent, toDeviceId: deviceId, batchId: batchId)
            } else {
                queueSingleFileOffer(url: url, relativePath: nil, toDeviceId: deviceId, batchId: batchId)
            }
        }
    }

    private func sendDirectoryRecursively(_ dirURL: URL, rootName: String, toDeviceId: String, batchId: String) {
        guard let enumerator = FileManager.default.enumerator(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        for case let fileURL as URL in enumerator {
            let isFile = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isFile else { continue }
            let rel = rootName + "/" + fileURL.path.replacingOccurrences(of: dirURL.path + "/", with: "")
            queueSingleFileOffer(url: fileURL, relativePath: rel, toDeviceId: toDeviceId, batchId: batchId)
        }
    }

    private func queueSingleFileOffer(url: URL, relativePath: String?, toDeviceId: String, batchId: String?) {
        Task {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let sizeBytes = attrs[.size] as? Int64 else { return }
            let sha = await Self.computeFileSha256(url: url)
            let transferId = UUID().uuidString
            outgoingFileURLs[transferId] = url

            let record = ActiveFileTransfer(
                transferId: transferId,
                deviceId: toDeviceId,
                fileName: url.lastPathComponent,
                direction: "outgoing",
                totalBytes: sizeBytes,
                bytesTransferred: 0,
                speedMBps: 0,
                etaSeconds: nil,
                status: "pending",
                savedPath: url.path,
                isPhotoBackup: false
            )
            upsertTransfer(record)

            let offer = FileOfferPayload(
                transferId: transferId,
                fileName: url.lastPathComponent,
                relativePath: relativePath,
                mimeType: Self.mimeType(for: url),
                sizeBytes: sizeBytes,
                sha256: sha,
                filePort: Int(DroidLinkPorts.filePort),
                batchId: batchId
            )
            try? await router?.send(type: .fileOffer, payload: offer, toDeviceId: toDeviceId)
        }
    }

    // MARK: - Accept / Decline Incoming File Offers

    public func acceptIncomingOffer(transferId: String) {
        guard let idx = pendingIncomingOffers.firstIndex(where: { $0.offer.transferId == transferId }) else { return }
        let (deviceId, offer) = pendingIncomingOffers.remove(at: idx)
        let dest = destinationURL(for: offer, isPhotoBackup: false)
        expectedIncomingOffers[offer.transferId] = (deviceId, offer, dest, false)

        upsertTransfer(
            ActiveFileTransfer(
                transferId: offer.transferId,
                deviceId: deviceId,
                fileName: offer.fileName,
                direction: "incoming",
                totalBytes: offer.sizeBytes,
                bytesTransferred: 0,
                speedMBps: 0,
                etaSeconds: nil,
                status: "transferring",
                savedPath: dest.path,
                isPhotoBackup: false
            )
        )

        Task {
            try? await router?.send(
                type: .fileAccept,
                payload: FileAcceptPayload(transferId: offer.transferId, resumeOffset: 0),
                toDeviceId: deviceId
            )
        }
    }

    public func rejectIncomingOffer(transferId: String, reason: String = "Declined on Mac") {
        guard let idx = pendingIncomingOffers.firstIndex(where: { $0.offer.transferId == transferId }) else { return }
        let (deviceId, offer) = pendingIncomingOffers.remove(at: idx)
        Task {
            try? await router?.send(
                type: .fileReject,
                payload: FileRejectPayload(transferId: offer.transferId, reason: reason),
                toDeviceId: deviceId
            )
        }
    }

    // MARK: - 1-Click Open Link / Text & Two-Way Folder Sync & Photo Backup Trigger

    public func openLinkOnPhone(deviceId: String? = nil, url: String, title: String? = nil) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            try? await router?.send(
                type: .openLink,
                payload: OpenLinkPayload(url: trimmed, title: title, openInBackground: false),
                toDeviceId: deviceId
            )
        }
    }

    public func triggerPhotoBackupNow(deviceId: String? = nil) {
        Task {
            try? await router?.send(
                type: .photoBackupRequest,
                payload: PhotoBackupRequestPayload(sinceTimestamp: nil, maxItems: 100),
                toDeviceId: deviceId
            )
        }
    }

    public func startTwoWayFolderSync(deviceId: String) {
        Task {
            let entries = await scanLocalSyncFolder()
            let manifest = FolderSyncManifestPayload(
                syncRootId: "default_sync",
                rootName: syncFolderURL.lastPathComponent,
                files: entries
            )
            try? await router?.send(type: .folderSyncManifest, payload: manifest, toDeviceId: deviceId)
        }
    }

    // MARK: - Rolling-Hash Delta Sync & Deterministic 3-Way Conflict Resolution (`FEAT-21`)

    public func sendDeltaSignature(
        forRelativePath relativePath: String,
        syncRootId: String = "default_sync",
        deviceId: String
    ) async {
        let localURL = safeSyncURL(for: relativePath)
        guard let data = try? Data(contentsOf: localURL) else { return }
        let modMs = Int64(((try? localURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()).timeIntervalSince1970 * 1000)
        guard let sig = try? DeltaSyncEngine.computeSignature(
            data: data,
            relativePath: relativePath,
            modifiedMs: modMs,
            revisionId: "mac-\(modMs)"
        ) else { return }
        try? await router?.send(type: .deltaSig, payload: sig.toWirePayload(syncRootId: syncRootId), toDeviceId: deviceId)
    }

    public func recordSyncedAncestor(relativePath: String, sha256: String) {
        ancestorShaByPath[relativePath] = sha256.lowercased()
        persistAncestorIndex()
    }

    public func resolveDeltaConflict(
        relativePath: String,
        choice: DeltaConflictChoice,
        deviceId: String? = nil
    ) async {
        guard let idx = pendingDeltaConflicts.firstIndex(where: { $0.relativePath == relativePath }) else { return }
        let conflict = pendingDeltaConflicts.remove(at: idx)
        let targetDevice = deviceId ?? (conflict.remoteDeviceId.isEmpty ? nil : conflict.remoteDeviceId)
        let localURL = safeSyncURL(for: conflict.relativePath)

        switch choice {
        case .keepLocal:
            if FileManager.default.fileExists(atPath: localURL.path), let targetDevice {
                queueSingleFileOffer(url: localURL, relativePath: conflict.relativePath, toDeviceId: targetDevice, batchId: conflict.syncRootId)
                let sha = await Self.computeFileSha256(url: localURL)
                recordSyncedAncestor(relativePath: conflict.relativePath, sha256: sha)
            }
            lastDeltaSummary = "Conflict resolved (Keep Mac): \(conflict.relativePath)"

        case .keepRemote:
            if let targetDevice {
                try? await router?.send(
                    type: .folderSyncDiff,
                    payload: FolderSyncDiffPayload(
                        syncRootId: conflict.syncRootId,
                        requestedPaths: [conflict.relativePath],
                        deletePaths: []
                    ),
                    toDeviceId: targetDevice
                )
            }
            lastDeltaSummary = "Conflict resolved (Keep Phone): \(conflict.relativePath)"

        case .keepBoth:
            if FileManager.default.fileExists(atPath: localURL.path) {
                let copyRel = conflict.conflictCopyPath ?? DeltaSyncEngine.buildConflictCopyPath(
                    relativePath: conflict.relativePath,
                    remoteDeviceId: conflict.localDeviceId.isEmpty ? "mac" : conflict.localDeviceId,
                    remoteModifiedMs: conflict.localModifiedMs
                )
                let copyURL = safeSyncURL(for: copyRel)
                try? FileManager.default.createDirectory(at: copyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: copyURL.path) {
                    try? FileManager.default.removeItem(at: copyURL)
                }
                try? FileManager.default.copyItem(at: localURL, to: copyURL)
                if let targetDevice {
                    queueSingleFileOffer(url: copyURL, relativePath: copyRel, toDeviceId: targetDevice, batchId: conflict.syncRootId)
                    try? await router?.send(
                        type: .folderSyncDiff,
                        payload: FolderSyncDiffPayload(
                            syncRootId: conflict.syncRootId,
                            requestedPaths: [conflict.relativePath],
                            deletePaths: []
                        ),
                        toDeviceId: targetDevice
                    )
                }
            }
            lastDeltaSummary = "Conflict resolved (Keep Both): \(conflict.relativePath)"
        }
    }

    // MARK: - Instant Camera Roll Lazy Preview (`FEAT-21`)

    public func requestCameraRollList(deviceId: String? = nil, limit: Int = 40) {
        Task {
            try? await router?.send(
                type: .cameraRollList,
                payload: CameraRollListPayload(limit: limit, includeVideos: true),
                toDeviceId: deviceId
            )
        }
    }

    public func requestCameraRollThumbnails(mediaIds: [String], deviceId: String? = nil) {
        let missing = mediaIds.filter { cameraRollThumbnails[$0] == nil }
        guard !missing.isEmpty else { return }
        Task {
            try? await router?.send(
                type: .cameraRollThumb,
                payload: CameraRollThumbPayload(mediaIds: Array(missing.prefix(24)), maxDimensionPx: 240, quality: 72),
                toDeviceId: deviceId
            )
        }
    }

    public func fetchCameraRollOriginal(mediaId: String, deviceId: String? = nil) {
        Task {
            try? await router?.send(
                type: .cameraRollFetch,
                payload: CameraRollFetchPayload(
                    mediaId: mediaId,
                    originalQuality: true,
                    preferredTransferPort: Int(DroidLinkPorts.filePort)
                ),
                toDeviceId: deviceId
            )
        }
    }

    // MARK: - Zero-ADB Wireless .apk Drag-and-Drop Installer (`FEAT-14`)

    public func buildApkInstallRequest(fileURL: URL, transferId: String) async -> ApkInstallRequestPayload? {
        guard fileURL.isFileURL, fileURL.pathExtension.lowercased() == "apk" else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let sizeBytes = attrs[.size] as? Int64, sizeBytes > 0 else { return nil }
        let sha = await Self.computeFileSha256(url: fileURL)
        guard sha.count == 64 else { return nil }
        return ApkInstallRequestPayload(
            transferId: transferId,
            fileName: fileURL.lastPathComponent,
            packageName: nil,
            sha256: sha,
            sizeBytes: sizeBytes,
            allowDowngrade: false
        )
    }

    public func sendApkInstallRequest(_ request: ApkInstallRequestPayload, toDeviceId deviceId: String?) async {
        apkInstallStatuses[request.installId] = ApkInstallStatusPayload(
            installId: request.installId,
            packageName: request.packageName,
            state: "streaming",
            errorMessage: nil
        )
        try? await router?.send(type: .apkInstallRequest, payload: request, toDeviceId: deviceId)
    }

    // MARK: - DroidLinkFeatureModule

    public func handle(envelope: RawWireEnvelope) async {
        let devId = envelope.deviceId

        switch envelope.type {
        case .fileOffer:
            guard let offer = try? envelope.decodePayload(FileOfferPayload.self) else { return }
            pendingIncomingOffers.append((deviceId: devId, offer: offer))
            if autoAcceptTrustedDevices {
                acceptIncomingOffer(transferId: offer.transferId)
            }

        case .fileAccept:
            guard let accept = try? envelope.decodePayload(FileAcceptPayload.self) else { return }
            if let fileURL = outgoingFileURLs[accept.transferId] {
                markTransferStatus(accept.transferId, status: "transferring")
                // Note: peer connects to our filePort or we stream over accepted TCP endpoint
                NSLog("[DroidLink][File] Offer \(accept.transferId) accepted for \(fileURL.lastPathComponent) at offset \(accept.resumeOffset)")
            }

        case .fileReject:
            guard let rej = try? envelope.decodePayload(FileRejectPayload.self) else { return }
            markTransferStatus(rej.transferId, status: "rejected")
            outgoingFileURLs.removeValue(forKey: rej.transferId)

        case .fileProgress:
            guard let prog = try? envelope.decodePayload(FileProgressPayload.self) else { return }
            updateTransferProgress(transferId: prog.transferId, transferred: prog.bytesTransferred, total: prog.totalBytes, speedMBps: 0)

        case .fileComplete:
            guard let done = try? envelope.decodePayload(FileCompletePayload.self) else { return }
            markTransferStatus(done.transferId, status: done.success ? "completed" : "failed")
            outgoingFileURLs.removeValue(forKey: done.transferId)

        case .photoBackupStatus:
            guard let status = try? envelope.decodePayload(PhotoBackupStatusPayload.self) else { return }
            photoBackupStatusByDevice[devId] = status

        case .photoBackupOffer:
            guard let offer = try? envelope.decodePayload(PhotoBackupOfferPayload.self) else { return }
            let alreadyExists = backedUpSha256Set.contains(offer.sha256.lowercased())
            if !alreadyExists {
                let fileOffer = FileOfferPayload(
                    transferId: offer.transferId,
                    fileName: offer.fileName,
                    relativePath: photoMonthSubpath(takenAtMs: offer.takenAt, fileName: offer.fileName),
                    mimeType: offer.mimeType,
                    sizeBytes: offer.sizeBytes,
                    sha256: offer.sha256,
                    filePort: Int(DroidLinkPorts.filePort),
                    batchId: "photo_backup"
                )
                let dest = destinationURL(for: fileOffer, isPhotoBackup: true)
                expectedIncomingOffers[offer.transferId] = (devId, fileOffer, dest, true)
                upsertTransfer(
                    ActiveFileTransfer(
                        transferId: offer.transferId,
                        deviceId: devId,
                        fileName: offer.fileName,
                        direction: "incoming",
                        totalBytes: offer.sizeBytes,
                        bytesTransferred: 0,
                        speedMBps: 0,
                        etaSeconds: nil,
                        status: "transferring",
                        savedPath: dest.path,
                        isPhotoBackup: true
                    )
                )
            }
            try? await router?.send(
                type: .photoBackupAck,
                payload: PhotoBackupAckPayload(
                    mediaId: offer.mediaId,
                    transferId: offer.transferId,
                    alreadyExists: alreadyExists,
                    accepted: !alreadyExists
                ),
                toDeviceId: devId
            )

        case .folderSyncManifest:
            guard let remoteManifest = try? envelope.decodePayload(FolderSyncManifestPayload.self) else { return }
            await handleFolderSyncManifest(remoteManifest, fromDeviceId: devId)

        case .folderSyncDiff:
            guard let diff = try? envelope.decodePayload(FolderSyncDiffPayload.self) else { return }
            for relPath in diff.requestedPaths {
                let localFile = safeSyncURL(for: relPath)
                if FileManager.default.fileExists(atPath: localFile.path) {
                    queueSingleFileOffer(url: localFile, relativePath: relPath, toDeviceId: devId, batchId: diff.syncRootId)
                }
            }

        case .deltaSig:
            guard let remoteSig = try? envelope.decodePayload(DeltaSigPayload.self) else { return }
            await handleIncomingDeltaSignature(remoteSig, fromDeviceId: devId)

        case .deltaPatch:
            guard let wirePatch = try? envelope.decodePayload(DeltaPatchPayload.self) else { return }
            await handleIncomingDeltaPatch(wirePatch, fromDeviceId: devId)

        case .deltaPatchAck:
            guard let ack = try? envelope.decodePayload(DeltaPatchAckPayload.self) else { return }
            if ack.success {
                recordSyncedAncestor(relativePath: ack.relativePath, sha256: ack.verifiedSha256)
                lastDeltaSummary = "Delta synced \(ack.relativePath)"
            } else {
                lastDeltaSummary = "Delta patch failed for \(ack.relativePath): \(ack.errorMessage ?? "mismatch")"
            }

        case .deltaConflict:
            guard let conflict = try? envelope.decodePayload(DeltaConflictPayload.self) else { return }
            upsertDeltaConflict(conflict)

        case .cameraRollListResponse:
            guard let resp = try? envelope.decodePayload(CameraRollListResponsePayload.self) else { return }
            cameraRollItems = resp.items
            let missingIds = resp.items.prefix(20).map(\.mediaId).filter { cameraRollThumbnails[$0] == nil }
            if !missingIds.isEmpty {
                requestCameraRollThumbnails(mediaIds: missingIds, deviceId: devId)
            }

        case .cameraRollThumbResponse:
            guard let resp = try? envelope.decodePayload(CameraRollThumbResponsePayload.self) else { return }
            for thumb in resp.thumbnails {
                if let data = Data(base64Encoded: thumb.thumbnailBase64) {
                    cameraRollThumbnails[thumb.mediaId] = data
                }
            }

        case .cameraRollFetchResponse:
            guard let resp = try? envelope.decodePayload(CameraRollFetchResponsePayload.self) else { return }
            if resp.accepted, let transferId = resp.transferId {
                pendingCameraRollFetchTransferIds[transferId] = resp.mediaId
            }

        case .apkInstallStatus:
            guard let status = try? envelope.decodePayload(ApkInstallStatusPayload.self) else { return }
            apkInstallStatuses[status.installId] = status

        case .openLink:
            guard let req = try? envelope.decodePayload(OpenLinkPayload.self) else { return }
            if let url = URL(string: req.url), url.scheme == "http" || url.scheme == "https" {
                NSWorkspace.shared.open(url)
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(req.url, forType: .string)
            }

        default:
            break
        }
    }

    // MARK: - Binary File Receiver Socket (Header: "<transferId>\n" followed by raw bytes)

    private func handleIncomingFileSocket(_ connection: NWConnection) {
        connection.start(queue: ioQueue)
        Self.readHeaderLine(on: connection, accumulated: Data()) { [weak self] transferId, initialBody in
            guard let self, let transferId else {
                connection.cancel()
                return
            }
            Task { @MainActor in
                guard let meta = self.expectedIncomingOffers.removeValue(forKey: transferId) else {
                    connection.cancel()
                    return
                }
                self.receiveStreamToFile(
                    connection: connection,
                    meta: meta,
                    initialBytes: initialBody
                )
            }
        }
    }

    nonisolated private static func readHeaderLine(
        on connection: NWConnection,
        accumulated: Data,
        completion: @escaping (String?, Data) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256) { data, _, isComplete, error in
            guard let data, error == nil else {
                completion(nil, Data())
                return
            }
            var buf = accumulated
            buf.append(data)
            if let newlineIdx = buf.firstIndex(of: 0x0A) {
                let headerData = buf[..<newlineIdx]
                let rest = buf[buf.index(after: newlineIdx)...]
                let id = String(data: headerData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                completion(id, Data(rest))
            } else if isComplete || buf.count > 256 {
                completion(nil, Data())
            } else {
                Self.readHeaderLine(on: connection, accumulated: buf, completion: completion)
            }
        }
    }

    private func receiveStreamToFile(
        connection: NWConnection,
        meta: (deviceId: String, offer: FileOfferPayload, destURL: URL, isPhotoBackup: Bool),
        initialBytes: Data
    ) {
        ioQueue.async {
            do {
                try FileManager.default.createDirectory(
                    at: meta.destURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                FileManager.default.createFile(atPath: meta.destURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: meta.destURL)
                var hasher = SHA256()
                var totalReceived: Int64 = 0
                let startedAt = Date()

                if !initialBytes.isEmpty {
                    handle.write(initialBytes)
                    hasher.update(data: initialBytes)
                    totalReceived += Int64(initialBytes.count)
                }

                func pump() {
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 131_072) { chunk, _, isComplete, error in
                        if let chunk, !chunk.isEmpty {
                            handle.write(chunk)
                            hasher.update(data: chunk)
                            totalReceived += Int64(chunk.count)
                            let elapsed = max(0.05, Date().timeIntervalSince(startedAt))
                            let speedMBps = (Double(totalReceived) / (1024.0 * 1024.0)) / elapsed
                            let progressSnapshot = totalReceived
                            Task { @MainActor in
                                self.updateTransferProgress(
                                    transferId: meta.offer.transferId,
                                    transferred: progressSnapshot,
                                    total: meta.offer.sizeBytes,
                                    speedMBps: speedMBps
                                )
                            }
                        }

                        if isComplete || error != nil || totalReceived >= meta.offer.sizeBytes {
                            try? handle.close()
                            connection.cancel()
                            let actualSha = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                            let valid = meta.offer.sha256.isEmpty || actualSha == meta.offer.sha256.lowercased()

                            Task { @MainActor in
                                self.markTransferStatus(meta.offer.transferId, status: valid ? "completed" : "failed")
                                if valid, let mediaId = self.pendingCameraRollFetchTransferIds.removeValue(forKey: meta.offer.transferId) {
                                    self.fetchedCameraRollURLs[mediaId] = meta.destURL
                                }
                                if valid && meta.isPhotoBackup {
                                    self.backedUpSha256Set.insert(actualSha)
                                    self.backedUpPhotoCount = self.backedUpSha256Set.count
                                    self.persistPhotoBackupIndex()
                                }
                                try? await self.router?.send(
                                    type: .fileComplete,
                                    payload: FileCompletePayload(
                                        transferId: meta.offer.transferId,
                                        success: valid,
                                        savedPath: valid ? meta.destURL.path : nil,
                                        sha256: actualSha,
                                        errorMessage: valid ? nil : "SHA-256 verification failed"
                                    ),
                                    toDeviceId: meta.deviceId
                                )
                            }
                            return
                        }
                        pump()
                    }
                }
                pump()
            } catch {
                connection.cancel()
                Task { @MainActor in
                    self.markTransferStatus(meta.offer.transferId, status: "failed")
                }
            }
        }
    }

    // MARK: - Folder Sync & Photo Backup Helpers

    private func handleFolderSyncManifest(_ remote: FolderSyncManifestPayload, fromDeviceId deviceId: String) async {
        let localEntries = await scanLocalSyncFolder()
        let localByPath = Dictionary(uniqueKeysWithValues: localEntries.map { ($0.relativePath, $0) })
        let remoteByPath = Dictionary(uniqueKeysWithValues: remote.files.map { ($0.relativePath, $0) })

        var requestedFromPhone: [String] = []
        for rFile in remote.files where !rFile.deleted {
            if let lFile = localByPath[rFile.relativePath] {
                if lFile.sha256.lowercased() == rFile.sha256.lowercased() {
                    recordSyncedAncestor(relativePath: rFile.relativePath, sha256: lFile.sha256)
                    continue
                }
                let report = DeltaSyncEngine.detectConflict(
                    relativePath: rFile.relativePath,
                    commonAncestorSha256: ancestorShaByPath[rFile.relativePath],
                    localSha256: lFile.sha256,
                    remoteSha256: rFile.sha256,
                    localModifiedMs: lFile.modifiedMs,
                    remoteModifiedMs: rFile.modifiedMs,
                    localDeviceId: "mac",
                    remoteDeviceId: deviceId
                )
                switch report.resolution {
                case .identical:
                    recordSyncedAncestor(relativePath: rFile.relativePath, sha256: lFile.sha256)
                case .fastForwardLocal:
                    await sendDeltaSignature(forRelativePath: rFile.relativePath, syncRootId: remote.syncRootId, deviceId: deviceId)
                case .fastForwardRemote:
                    let url = safeSyncURL(for: lFile.relativePath)
                    queueSingleFileOffer(url: url, relativePath: lFile.relativePath, toDeviceId: deviceId, batchId: remote.syncRootId)
                case .conflict:
                    let payload = report.toWirePayload(syncRootId: remote.syncRootId)
                    upsertDeltaConflict(payload)
                    try? await router?.send(type: .deltaConflict, payload: payload, toDeviceId: deviceId)
                }
            } else {
                requestedFromPhone.append(rFile.relativePath)
            }
        }

        if !requestedFromPhone.isEmpty {
            try? await router?.send(
                type: .folderSyncDiff,
                payload: FolderSyncDiffPayload(
                    syncRootId: remote.syncRootId,
                    requestedPaths: requestedFromPhone,
                    deletePaths: []
                ),
                toDeviceId: deviceId
            )
        }

        // Push local-only files to phone
        for lFile in localEntries where !lFile.deleted {
            if remoteByPath[lFile.relativePath] == nil {
                let url = safeSyncURL(for: lFile.relativePath)
                queueSingleFileOffer(url: url, relativePath: lFile.relativePath, toDeviceId: deviceId, batchId: remote.syncRootId)
            }
        }
    }

    private func handleIncomingDeltaSignature(_ remoteSig: DeltaSigPayload, fromDeviceId deviceId: String) async {
        let localURL = safeSyncURL(for: remoteSig.relativePath)
        guard let localData = try? Data(contentsOf: localURL) else { return }
        let localSha = DroidLinkCrypto.sha256Hex(localData, uppercase: false)
        let localModMs = Int64(((try? localURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()).timeIntervalSince1970 * 1000)

        let report = DeltaSyncEngine.detectConflict(
            relativePath: remoteSig.relativePath,
            commonAncestorSha256: ancestorShaByPath[remoteSig.relativePath],
            localSha256: localSha,
            remoteSha256: remoteSig.fileSha256,
            localModifiedMs: localModMs,
            remoteModifiedMs: remoteSig.modifiedMs,
            localDeviceId: "mac",
            remoteDeviceId: deviceId
        )

        if report.resolution == .conflict {
            let payload = report.toWirePayload(syncRootId: remoteSig.syncRootId)
            upsertDeltaConflict(payload)
            try? await router?.send(type: .deltaConflict, payload: payload, toDeviceId: deviceId)
            return
        }
        if report.resolution == .identical {
            recordSyncedAncestor(relativePath: remoteSig.relativePath, sha256: localSha)
            return
        }

        let baseSig = DeltaFileSignature.fromWirePayload(remoteSig)
        let patch = DeltaSyncEngine.computePatch(
            baseSignature: baseSig,
            targetData: localData,
            targetRevisionId: "mac-\(localModMs)"
        )
        lastDeltaSummary = "Sent delta for \(remoteSig.relativePath) (saved \(patch.savedBytes) B, sent \(patch.literalBytes) B)"
        try? await router?.send(type: .deltaPatch, payload: patch.toWirePayload(syncRootId: remoteSig.syncRootId), toDeviceId: deviceId)
    }

    private func handleIncomingDeltaPatch(_ wirePatch: DeltaPatchPayload, fromDeviceId deviceId: String) async {
        let localURL = safeSyncURL(for: wirePatch.relativePath)
        let baseData = (try? Data(contentsOf: localURL)) ?? Data()
        let localSha = DroidLinkCrypto.sha256Hex(baseData, uppercase: false)

        if localSha != wirePatch.baseFileSha256.lowercased() {
            let localModMs = Int64(((try? localURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()).timeIntervalSince1970 * 1000)
            let conflict = DeltaSyncEngine.detectConflict(
                relativePath: wirePatch.relativePath,
                commonAncestorSha256: ancestorShaByPath[wirePatch.relativePath],
                localSha256: localSha,
                remoteSha256: wirePatch.targetFileSha256,
                localModifiedMs: localModMs,
                remoteModifiedMs: Int64(Date().timeIntervalSince1970 * 1000),
                localDeviceId: "mac",
                remoteDeviceId: deviceId
            ).toWirePayload(syncRootId: wirePatch.syncRootId)
            upsertDeltaConflict(conflict)
            try? await router?.send(type: .deltaConflict, payload: conflict, toDeviceId: deviceId)
            return
        }

        do {
            let patch = try DeltaPatch.fromWirePayload(wirePatch)
            let reconstructed = try DeltaSyncEngine.applyPatch(patch, to: baseData)
            try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try reconstructed.write(to: localURL, options: [.atomic])
            let verifiedSha = DroidLinkCrypto.sha256Hex(reconstructed, uppercase: false)
            recordSyncedAncestor(relativePath: wirePatch.relativePath, sha256: verifiedSha)
            lastDeltaSummary = "Applied delta patch to \(wirePatch.relativePath) (saved \(wirePatch.savedBytes) B)"
            try? await router?.send(
                type: .deltaPatchAck,
                payload: DeltaPatchAckPayload(
                    syncRootId: wirePatch.syncRootId,
                    relativePath: wirePatch.relativePath,
                    appliedRevisionId: wirePatch.targetRevisionId,
                    verifiedSha256: verifiedSha,
                    success: true,
                    errorMessage: nil
                ),
                toDeviceId: deviceId
            )
        } catch {
            try? await router?.send(
                type: .deltaPatchAck,
                payload: DeltaPatchAckPayload(
                    syncRootId: wirePatch.syncRootId,
                    relativePath: wirePatch.relativePath,
                    appliedRevisionId: wirePatch.targetRevisionId,
                    verifiedSha256: localSha,
                    success: false,
                    errorMessage: String(describing: error)
                ),
                toDeviceId: deviceId
            )
        }
    }

    private func upsertDeltaConflict(_ conflict: DeltaConflictPayload) {
        if let idx = pendingDeltaConflicts.firstIndex(where: { $0.relativePath == conflict.relativePath }) {
            pendingDeltaConflicts[idx] = conflict
        } else {
            pendingDeltaConflicts.insert(conflict, at: 0)
        }
        lastDeltaSummary = "Conflict detected on \(conflict.relativePath) — choose resolution"
    }

    private func safeSyncURL(for relativePath: String) -> URL {
        let sanitized = relativePath
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .replacingOccurrences(of: "..", with: "_")
        return syncFolderURL.appendingPathComponent(sanitized)
    }

    private func loadAncestorIndex() {
        if let data = try? Data(contentsOf: ancestorIndexURL),
           let map = try? JSONDecoder().decode([String: String].self, from: data) {
            ancestorShaByPath = map
        }
    }

    private func persistAncestorIndex() {
        if let data = try? JSONEncoder().encode(ancestorShaByPath) {
            try? data.write(to: ancestorIndexURL, options: [.atomic])
        }
    }

    private func scanLocalSyncFolder() async -> [FolderSyncFileEntry] {
        let root = syncFolderURL
        return await Task.detached(priority: .utility) {
            var entries: [FolderSyncFileEntry] = []
            let discoveredFiles: [(url: URL, sizeBytes: Int64, modifiedMs: Int64)] = {
                guard let enumerator = FileManager.default.enumerator(
                    at: root,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ) else { return [] }
                var list: [(url: URL, sizeBytes: Int64, modifiedMs: Int64)] = []
                while let next = enumerator.nextObject() {
                    guard let fileURL = next as? URL,
                          let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                          vals.isRegularFile == true else { continue }
                    list.append((
                        url: fileURL,
                        sizeBytes: Int64(vals.fileSize ?? 0),
                        modifiedMs: Int64((vals.contentModificationDate ?? Date()).timeIntervalSince1970 * 1000)
                    ))
                }
                return list
            }()

            for item in discoveredFiles {
                let rel = item.url.path.replacingOccurrences(of: root.path + "/", with: "")
                let sha = await Self.computeFileSha256(url: item.url)
                entries.append(
                    FolderSyncFileEntry(
                        relativePath: rel,
                        sizeBytes: item.sizeBytes,
                        modifiedMs: item.modifiedMs,
                        sha256: sha,
                        deleted: false
                    )
                )
            }
            return entries
        }.value
    }

    private func destinationURL(for offer: FileOfferPayload, isPhotoBackup: Bool) -> URL {
        let root = isPhotoBackup ? photoBackupDir : (offer.batchId == "default_sync" ? syncFolderURL : downloadsDir)
        let rawRel = offer.relativePath?.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let sanitizedRel = (rawRel?.isEmpty == false ? rawRel! : offer.fileName)
            .replacingOccurrences(of: "..", with: "_")
        return root.appendingPathComponent(sanitizedRel)
    }

    private func photoMonthSubpath(takenAtMs: Int64, fileName: String) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(takenAtMs) / 1000.0)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        return "\(formatter.string(from: date))/\(fileName)"
    }

    private func loadPhotoBackupIndex() {
        if let data = try? Data(contentsOf: photoIndexURL),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            backedUpSha256Set = Set(list)
            backedUpPhotoCount = backedUpSha256Set.count
        }
    }

    private func persistPhotoBackupIndex() {
        if let data = try? JSONEncoder().encode(Array(backedUpSha256Set)) {
            try? data.write(to: photoIndexURL, options: [.atomic])
        }
    }

    private func upsertTransfer(_ item: ActiveFileTransfer) {
        if let idx = transfers.firstIndex(where: { $0.transferId == item.transferId }) {
            transfers[idx] = item
        } else {
            transfers.insert(item, at: 0)
        }
    }

    private func updateTransferProgress(transferId: String, transferred: Int64, total: Int64, speedMBps: Double) {
        guard let idx = transfers.firstIndex(where: { $0.transferId == transferId }) else { return }
        transfers[idx].bytesTransferred = transferred
        transfers[idx].speedMBps = speedMBps
        if speedMBps > 0.01 {
            let remainingMB = Double(max(0, total - transferred)) / (1024.0 * 1024.0)
            transfers[idx].etaSeconds = remainingMB / speedMBps
        }
    }

    private func markTransferStatus(_ transferId: String, status: String) {
        guard let idx = transfers.firstIndex(where: { $0.transferId == transferId }) else { return }
        transfers[idx].status = status
        if status == "completed" {
            transfers[idx].bytesTransferred = transfers[idx].totalBytes
            transfers[idx].etaSeconds = 0
        }
    }

    private nonisolated static func computeFileSha256(url: URL) async -> String {
        await Task.detached(priority: .utility) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                let chunk = handle.readData(ofLength: 262_144)
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    private static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "mp4": return "video/mp4"
        case "pdf": return "application/pdf"
        case "zip": return "application/zip"
        default: return "application/octet-stream"
        }
    }
}

public struct FileTransferAndBackupView: View {
    @ObservedObject private var module: FileAndFolderSyncModule
    private let deviceId: String
    @State private var quickLink: String = ""

    public init(module: FileAndFolderSyncModule, deviceId: String) {
        self.module = module
        self.deviceId = deviceId
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("AirDrop, Sync & Photo Backup", systemImage: "arrow.up.arrow.down.circle.fill")
                    .font(.headline)
                Spacer()
                Toggle("Auto-Accept Trusted", isOn: $module.autoAcceptTrustedDevices)
                    .controlSize(.small)
            }

            HStack(spacing: 8) {
                TextField("Paste link or text to open on phone…", text: $quickLink)
                    .textFieldStyle(.roundedBorder)
                Button("Open on Phone") {
                    module.openLinkOnPhone(deviceId: deviceId, url: quickLink)
                    quickLink = ""
                }
                .buttonStyle(.borderedProminent)
                .disabled(quickLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack(spacing: 10) {
                Button("Sync Folder Now") {
                    module.startTwoWayFolderSync(deviceId: deviceId)
                }
                .buttonStyle(.bordered)

                Button("Backup Photos Now (\(module.backedUpPhotoCount) saved)") {
                    module.triggerPhotoBackupNow(deviceId: deviceId)
                }
                .buttonStyle(.bordered)
            }

            if !module.pendingIncomingOffers.isEmpty {
                ForEach(module.pendingIncomingOffers, id: \.offer.transferId) { item in
                    HStack {
                        Text("Incoming: \(item.offer.fileName) (\(ByteCountFormatter.string(fromByteCount: item.offer.sizeBytes, countStyle: .file)))")
                            .font(.subheadline)
                        Spacer()
                        Button("Decline") { module.rejectIncomingOffer(transferId: item.offer.transferId) }
                        Button("Accept") { module.acceptIncomingOffer(transferId: item.offer.transferId) }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.1)))
                }
            }

            List(module.transfers) { tx in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(tx.fileName).font(.subheadline.bold())
                        if tx.isPhotoBackup {
                            Text("Photo Backup").font(.caption2).padding(.horizontal, 6).background(Capsule().fill(Color.green.opacity(0.2)))
                        }
                        Spacer()
                        Text(tx.status.capitalized).font(.caption).foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(tx.bytesTransferred), total: Double(max(1, tx.totalBytes)))
                    HStack {
                        Text(String(format: "%.1f MB/s", tx.speedMBps)).font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        if let eta = tx.etaSeconds, eta > 0 {
                            Text(String(format: "ETA %.0fs", eta)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(12)
    }
}
