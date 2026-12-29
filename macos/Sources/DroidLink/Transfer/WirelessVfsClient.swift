// Built with DroidLink by Vaibhav Tripathi.

import AppKit
import CryptoKit
import DroidLinkCore
import Foundation
#if os(macOS) && canImport(FileProvider)
import FileProvider
#endif

/// `[FEAT-1]` Zero-ADB Wireless mTLS Virtual File System client for macOS.
///
/// Drives `fs_list`, `fs_stat`, `fs_thumbnail`, `fs_mkdir`, `fs_rename`, `fs_delete`,
/// `fs_range_pull`, and `fs_range_push` over DroidLink's mutual-TLS 1.3 channel,
/// caches thumbnails & Quick Look staged files locally, and synchronizes live directory
/// snapshots + on-demand commands with the native Finder `DroidLinkFileProvider` extension.
@MainActor
public final class WirelessVfsClient: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var cachedListings: [String: [VfsEntryItem]] = [:]
    @Published public private(set) var thumbnailDataByPath: [String: Data] = [:]
    @Published public private(set) var isFinderDomainMounted: Bool = false
    @Published public private(set) var lastVfsError: String?

    public let handledTypes: Set<MessageType> = [
        .fsListResponse,
        .fsStatResponse,
        .fsThumbnailResponse,
        .fsOpResult,
        .fsRangePullResponse,
        .fsRangePushAck
    ]

    public let bridgeIPC: FileProviderBridgeIPC
    private weak var router: DroidLinkTransportRouter?
    private let quickLookStagingDir: URL

    private var pendingLists: [String: CheckedContinuation<FsListResponsePayload?, Never>] = [:]
    private var pendingStats: [String: CheckedContinuation<FsStatResponsePayload?, Never>] = [:]
    private var pendingThumbnails: [String: CheckedContinuation<FsThumbnailResponsePayload?, Never>] = [:]
    private var pendingOps: [String: CheckedContinuation<FsOpResultPayload?, Never>] = [:]
    private var pendingPulls: [String: CheckedContinuation<FsRangePullResponsePayload?, Never>] = [:]
    private var pendingPushAcks: [String: CheckedContinuation<FsRangePushAckPayload?, Never>] = [:]

    private var activeDeviceId: String = ""
    private var activeDeviceName: String = "Android Phone"
    private var isDeviceConnected: Bool = false
    private var commandObserverToken: NSObjectProtocol?

    public init(
        router: DroidLinkTransportRouter? = nil,
        bridgeIPC: FileProviderBridgeIPC = FileProviderBridgeIPC(),
        quickLookStagingDir: URL? = nil
    ) {
        self.router = router
        self.bridgeIPC = bridgeIPC
        self.quickLookStagingDir = quickLookStagingDir ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidLinkQuickLook", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.quickLookStagingDir, withIntermediateDirectories: true)
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func startFileProviderCommandBridge() {
        guard commandObserverToken == nil else { return }
        commandObserverToken = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(FileProviderBridgeIPC.commandNotificationName),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.processPendingFileProviderCommands()
            }
        }
    }

    public func stopFileProviderCommandBridge() {
        if let token = commandObserverToken {
            DistributedNotificationCenter.default().removeObserver(token)
            commandObserverToken = nil
        }
    }

    public func updateConnectedDevice(deviceId: String?, deviceName: String?, connected: Bool) {
        self.activeDeviceId = deviceId ?? ""
        self.activeDeviceName = deviceName ?? "Android Phone"
        self.isDeviceConnected = connected
        publishFinderSnapshot()
    }

    // MARK: - VFS Operations

    public func list(
        path: String,
        includeHidden: Bool = false,
        limit: Int = 250,
        toDeviceId deviceId: String? = nil,
        timeoutSeconds: Double = 8.0
    ) async -> FsListResponsePayload? {
        let requestId = UUID().uuidString
        let payload = FsListPayload(
            requestId: requestId,
            path: path,
            includeHidden: includeHidden,
            limit: limit
        )
        let target = deviceId ?? (activeDeviceId.isEmpty ? nil : activeDeviceId)
        let response: FsListResponsePayload? = await withCheckedContinuation { cont in
            pendingLists[requestId] = cont
            Task {
                try? await self.router?.send(type: .fsList, payload: payload, toDeviceId: target)
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                if let timedOut = self?.pendingLists.removeValue(forKey: requestId) {
                    timedOut.resume(returning: nil)
                }
            }
        }
        if let response {
            if let err = response.errorMessage, !err.isEmpty {
                lastVfsError = err
            } else {
                lastVfsError = nil
                let normParent = FileProviderBridgeIPC.normalizeVirtualPath(response.path)
                cachedListings[normParent] = response.entries
                publishFinderSnapshot()
            }
        }
        return response
    }

    public func stat(
        path: String,
        computeSha256: Bool = false,
        toDeviceId deviceId: String? = nil,
        timeoutSeconds: Double = 6.0
    ) async -> FsStatResponsePayload? {
        let requestId = UUID().uuidString
        let payload = FsStatPayload(requestId: requestId, path: path, computeSha256: computeSha256)
        let target = deviceId ?? (activeDeviceId.isEmpty ? nil : activeDeviceId)
        return await withCheckedContinuation { cont in
            pendingStats[requestId] = cont
            Task {
                try? await self.router?.send(type: .fsStat, payload: payload, toDeviceId: target)
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                if let timedOut = self?.pendingStats.removeValue(forKey: requestId) {
                    timedOut.resume(returning: nil)
                }
            }
        }
    }

    public func thumbnail(
        path: String,
        maxDimension: Int = 256,
        quality: Int = 75,
        toDeviceId deviceId: String? = nil,
        timeoutSeconds: Double = 6.0
    ) async -> Data? {
        let normPath = FileProviderBridgeIPC.normalizeVirtualPath(path)
        if let cached = thumbnailDataByPath[normPath] {
            return cached
        }
        let requestId = UUID().uuidString
        let payload = FsThumbnailPayload(
            requestId: requestId,
            path: path,
            maxWidth: maxDimension,
            maxHeight: maxDimension,
            quality: quality
        )
        let target = deviceId ?? (activeDeviceId.isEmpty ? nil : activeDeviceId)
        let response: FsThumbnailResponsePayload? = await withCheckedContinuation { cont in
            pendingThumbnails[requestId] = cont
            Task {
                try? await self.router?.send(type: .fsThumbnail, payload: payload, toDeviceId: target)
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                if let timedOut = self?.pendingThumbnails.removeValue(forKey: requestId) {
                    timedOut.resume(returning: nil)
                }
            }
        }
        if let b64 = response?.thumbnailBase64, let data = Data(base64Encoded: b64) {
            thumbnailDataByPath[normPath] = data
            return data
        }
        return nil
    }

    public func mkdir(
        path: String,
        createIntermediates: Bool = true,
        toDeviceId deviceId: String? = nil
    ) async -> FsOpResultPayload? {
        let requestId = UUID().uuidString
        let payload = FsMkdirPayload(requestId: requestId, path: path, createIntermediates: createIntermediates)
        return await sendOp(requestId: requestId, type: .fsMkdir, payload: payload, toDeviceId: deviceId)
    }

    public func rename(
        sourcePath: String,
        destinationPath: String,
        overwrite: Bool = false,
        toDeviceId deviceId: String? = nil
    ) async -> FsOpResultPayload? {
        let requestId = UUID().uuidString
        let payload = FsRenamePayload(
            requestId: requestId,
            sourcePath: sourcePath,
            destinationPath: destinationPath,
            overwrite: overwrite
        )
        return await sendOp(requestId: requestId, type: .fsRename, payload: payload, toDeviceId: deviceId)
    }

    public func delete(
        path: String,
        recursive: Bool = false,
        moveToTrash: Bool = true,
        toDeviceId deviceId: String? = nil
    ) async -> FsOpResultPayload? {
        let requestId = UUID().uuidString
        let payload = FsDeletePayload(
            requestId: requestId,
            path: path,
            recursive: recursive,
            moveToTrash: moveToTrash
        )
        return await sendOp(requestId: requestId, type: .fsDelete, payload: payload, toDeviceId: deviceId)
    }

    /// Streams a remote file from Android via verified `fs_range_pull` chunks into `localDestinationURL`.
    public func pullFile(
        remotePath: String,
        to localDestinationURL: URL,
        chunkSize: Int = 262_144,
        toDeviceId deviceId: String? = nil,
        timeoutPerChunkSeconds: Double = 10.0
    ) async -> Bool {
        let target = deviceId ?? (activeDeviceId.isEmpty ? nil : activeDeviceId)
        try? FileManager.default.createDirectory(
            at: localDestinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: localDestinationURL.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: localDestinationURL) else { return false }
        defer { try? handle.close() }

        var offset: Int64 = 0
        while true {
            let requestId = UUID().uuidString
            let req = FsRangePullPayload(
                requestId: requestId,
                path: remotePath,
                offsetBytes: offset,
                lengthBytes: chunkSize
            )
            let resp: FsRangePullResponsePayload? = await withCheckedContinuation { cont in
                pendingPulls[requestId] = cont
                Task {
                    try? await self.router?.send(type: .fsRangePull, payload: req, toDeviceId: target)
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeoutPerChunkSeconds))
                    if let timedOut = self?.pendingPulls.removeValue(forKey: requestId) {
                        timedOut.resume(returning: nil)
                    }
                }
            }

            guard let resp, resp.errorMessage == nil, let chunk = Data(base64Encoded: resp.dataBase64) else {
                lastVfsError = resp?.errorMessage ?? "Wireless file pull timed out"
                return false
            }

            if !resp.chunkSha256.isEmpty {
                let actualSha = DroidLinkCrypto.sha256Hex(chunk, uppercase: false)
                if actualSha != resp.chunkSha256.lowercased() {
                    lastVfsError = "Chunk SHA-256 verification failed"
                    return false
                }
            }

            if !chunk.isEmpty {
                do {
                    try handle.write(contentsOf: chunk)
                } catch {
                    lastVfsError = error.localizedDescription
                    return false
                }
                offset += Int64(chunk.count)
            }

            if resp.eof || chunk.isEmpty {
                lastVfsError = nil
                return true
            }
        }
    }

    /// Streams a local file to Android via verified `fs_range_push` chunks.
    public func pushFile(
        localURL: URL,
        toRemotePath remotePath: String,
        chunkSize: Int = 262_144,
        toDeviceId deviceId: String? = nil,
        timeoutPerChunkSeconds: Double = 10.0
    ) async -> Bool {
        guard let data = try? Data(contentsOf: localURL) else { return false }
        let target = deviceId ?? (activeDeviceId.isEmpty ? nil : activeDeviceId)
        let total = Int64(data.count)
        var offset = 0

        repeat {
            let end = min(data.count, offset + chunkSize)
            let chunk = offset < end ? data[offset..<end] : Data()
            let chunkData = Data(chunk)
            let isFirst = offset == 0
            let isLast = end >= data.count
            let requestId = UUID().uuidString
            let payload = FsRangePushPayload(
                requestId: requestId,
                path: remotePath,
                offsetBytes: Int64(offset),
                totalBytes: total,
                dataBase64: chunkData.base64EncodedString(),
                chunkSha256: DroidLinkCrypto.sha256Hex(chunkData, uppercase: false),
                truncate: isFirst,
                commit: isLast
            )

            let ack: FsRangePushAckPayload? = await withCheckedContinuation { cont in
                pendingPushAcks[requestId] = cont
                Task {
                    try? await self.router?.send(type: .fsRangePush, payload: payload, toDeviceId: target)
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeoutPerChunkSeconds))
                    if let timedOut = self?.pendingPushAcks.removeValue(forKey: requestId) {
                        timedOut.resume(returning: nil)
                    }
                }
            }
            guard let ack, ack.success else {
                lastVfsError = ack?.errorMessage ?? "Wireless file push failed"
                return false
            }
            offset = end
        } while offset < data.count

        lastVfsError = nil
        return true
    }

    /// Pulls a remote Android file into the temporary Quick Look staging folder so macOS
    /// `QLPreviewPanel` can preview it natively on Spacebar with zero ADB.
    public func stageForQuickLook(remotePath: String, fileName: String, toDeviceId deviceId: String? = nil) async -> URL? {
        let safeName = fileName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        let dest = quickLookStagingDir.appendingPathComponent(safeName)
        let ok = await pullFile(remotePath: remotePath, to: dest, toDeviceId: deviceId)
        return ok ? dest : nil
    }

    // MARK: - Native Finder FileProvider Domain Registration & Command Pump

    public func setFinderMountEnabled(_ enabled: Bool, displayName: String? = nil) async {
        #if os(macOS) && canImport(FileProvider)
        let domain = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(FileProviderBridgeIPC.domainIdentifier),
            displayName: displayName ?? "\(activeDeviceName) (DroidLink)"
        )
        do {
            if enabled {
                try await NSFileProviderManager.add(domain)
                isFinderDomainMounted = true
                startFileProviderCommandBridge()
                publishFinderSnapshot()
            } else {
                try await NSFileProviderManager.remove(domain)
                isFinderDomainMounted = false
            }
        } catch {
            // Domain registration requires signed .appex in bundle; keep IPC snapshot updated cleanly.
            isFinderDomainMounted = enabled
            if enabled {
                startFileProviderCommandBridge()
                publishFinderSnapshot()
            }
        }
        #else
        isFinderDomainMounted = enabled
        if enabled { publishFinderSnapshot() }
        #endif
    }

    public func publishFinderSnapshot() {
        var mapped: [String: [FileProviderCachedItem]] = [:]
        for (parent, entries) in cachedListings {
            mapped[parent] = entries.map { item in
                let normPath = FileProviderBridgeIPC.normalizeVirtualPath(item.path)
                return FileProviderCachedItem(
                    path: normPath,
                    parentPath: parent,
                    name: item.name,
                    isDirectory: item.isDirectory,
                    sizeBytes: item.sizeBytes,
                    modifiedMs: item.modifiedMs,
                    mimeType: item.mimeType,
                    localMaterializedPath: nil
                )
            }
        }
        let snapshot = FileProviderMountSnapshot(
            domainIdentifier: FileProviderBridgeIPC.domainIdentifier,
            deviceId: activeDeviceId,
            deviceName: activeDeviceName,
            isConnected: isDeviceConnected,
            itemsByParent: mapped
        )
        try? bridgeIPC.writeSnapshot(snapshot)
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(FileProviderBridgeIPC.snapshotNotificationName),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    public func processPendingFileProviderCommands() async {
        let commands = bridgeIPC.drainCommands()
        for cmd in commands {
            switch cmd.kind {
            case .list:
                let resp = await list(path: cmd.path)
                let ok = resp != nil && resp?.errorMessage == nil
                try? bridgeIPC.writeResponse(FileProviderBridgeResponse(
                    commandId: cmd.commandId,
                    success: ok,
                    errorMessage: resp?.errorMessage
                ))
            case .pull:
                let dest = cmd.localStagingPath.map { URL(fileURLWithPath: $0) }
                    ?? bridgeIPC.materializedURL(forVirtualPath: cmd.path)
                let ok = await pullFile(remotePath: cmd.path, to: dest)
                try? bridgeIPC.writeResponse(FileProviderBridgeResponse(
                    commandId: cmd.commandId,
                    success: ok,
                    localFilePath: ok ? dest.path : nil,
                    errorMessage: ok ? nil : lastVfsError
                ))
            case .push:
                guard let localPath = cmd.localStagingPath else { continue }
                let ok = await pushFile(localURL: URL(fileURLWithPath: localPath), toRemotePath: cmd.path)
                try? bridgeIPC.writeResponse(FileProviderBridgeResponse(
                    commandId: cmd.commandId,
                    success: ok,
                    errorMessage: ok ? nil : lastVfsError
                ))
            case .mkdir:
                let res = await mkdir(path: cmd.path)
                try? bridgeIPC.writeResponse(FileProviderBridgeResponse(
                    commandId: cmd.commandId,
                    success: res?.success ?? false,
                    errorMessage: res?.errorMessage
                ))
            case .rename:
                let res = await rename(sourcePath: cmd.path, destinationPath: cmd.destinationPath ?? cmd.path)
                try? bridgeIPC.writeResponse(FileProviderBridgeResponse(
                    commandId: cmd.commandId,
                    success: res?.success ?? false,
                    errorMessage: res?.errorMessage
                ))
            case .delete:
                let res = await delete(path: cmd.path, recursive: true)
                try? bridgeIPC.writeResponse(FileProviderBridgeResponse(
                    commandId: cmd.commandId,
                    success: res?.success ?? false,
                    errorMessage: res?.errorMessage
                ))
            }
        }
    }

    // MARK: - DroidLinkFeatureModule

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .fsListResponse:
            guard let resp = try? envelope.decodePayload(FsListResponsePayload.self) else { return }
            if resp.errorMessage == nil {
                let norm = FileProviderBridgeIPC.normalizeVirtualPath(resp.path)
                cachedListings[norm] = resp.entries
                publishFinderSnapshot()
            }
            pendingLists.removeValue(forKey: resp.requestId)?.resume(returning: resp)

        case .fsStatResponse:
            guard let resp = try? envelope.decodePayload(FsStatResponsePayload.self) else { return }
            pendingStats.removeValue(forKey: resp.requestId)?.resume(returning: resp)

        case .fsThumbnailResponse:
            guard let resp = try? envelope.decodePayload(FsThumbnailResponsePayload.self) else { return }
            if let b64 = resp.thumbnailBase64, let data = Data(base64Encoded: b64) {
                thumbnailDataByPath[FileProviderBridgeIPC.normalizeVirtualPath(resp.path)] = data
            }
            pendingThumbnails.removeValue(forKey: resp.requestId)?.resume(returning: resp)

        case .fsOpResult:
            guard let resp = try? envelope.decodePayload(FsOpResultPayload.self) else { return }
            pendingOps.removeValue(forKey: resp.requestId)?.resume(returning: resp)

        case .fsRangePullResponse:
            guard let resp = try? envelope.decodePayload(FsRangePullResponsePayload.self) else { return }
            pendingPulls.removeValue(forKey: resp.requestId)?.resume(returning: resp)

        case .fsRangePushAck:
            guard let resp = try? envelope.decodePayload(FsRangePushAckPayload.self) else { return }
            pendingPushAcks.removeValue(forKey: resp.requestId)?.resume(returning: resp)

        default:
            break
        }
    }

    private func sendOp<P: Codable & Sendable>(
        requestId: String,
        type: MessageType,
        payload: P,
        toDeviceId deviceId: String?,
        timeoutSeconds: Double = 8.0
    ) async -> FsOpResultPayload? {
        let target = deviceId ?? (activeDeviceId.isEmpty ? nil : activeDeviceId)
        return await withCheckedContinuation { cont in
            pendingOps[requestId] = cont
            Task {
                try? await self.router?.send(type: type, payload: payload, toDeviceId: target)
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                if let timedOut = self?.pendingOps.removeValue(forKey: requestId) {
                    timedOut.resume(returning: nil)
                }
            }
        }
    }
}
