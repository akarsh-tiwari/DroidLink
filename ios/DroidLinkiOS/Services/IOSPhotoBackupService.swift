// Built with DroidLink by Vaibhav Tripathi.

import BackgroundTasks
import Combine
import DroidLinkCore
import Foundation
import Network
import Photos
import UIKit

/// Pure deterministic Scheduled Photo Backup policy & incremental manifest engine (unit-testable).
public enum PhotoBackupPolicy {
    public static func isWithinBackupWindow(
        config: ScheduledBackupConfigPayload,
        hour: Int,
        minute: Int
    ) -> Bool {
        let nowMinutes = hour * 60 + minute
        let startMinutes = config.windowStartHour * 60 + config.windowStartMinute
        let endMinutes = config.windowEndHour * 60 + config.windowEndMinute
        if startMinutes == endMinutes { return true }
        if startMinutes < endMinutes {
            return nowMinutes >= startMinutes && nowMinutes < endMinutes
        } else {
            return nowMinutes >= startMinutes || nowMinutes < endMinutes
        }
    }

    public static func isEligibleToRun(
        config: ScheduledBackupConfigPayload,
        isOnWifi: Bool,
        isCharging: Bool,
        hour: Int,
        minute: Int,
        ignoreWindowForManualRun: Bool = false
    ) -> Bool {
        if !ignoreWindowForManualRun && !config.enabled { return false }
        if config.wifiOnly && !isOnWifi { return false }
        if config.requiresCharging && !isCharging { return false }
        if !ignoreWindowForManualRun && !isWithinBackupWindow(config: config, hour: hour, minute: minute) {
            return false
        }
        return true
    }

    public static func relativePhotoPath(fileName: String, creationDate: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let year = cal.component(.year, from: creationDate)
        let month = cal.component(.month, from: creationDate)
        let safe = DroidLinkValidation.sanitizeFileName(fileName)
        return String(format: "%04d/%02d/%@", year, month, safe)
    }

    public static func filterNewMediaKeys(
        candidateKeys: [String],
        existingManifest: [BackupManifestEntryPayload]
    ) -> [String] {
        let backedUp = Set(existingManifest.map(\.mediaKey))
        return candidateKeys.filter { !backedUp.contains($0) }
    }
}

/// Native iOS Scheduled Wi-Fi + Charging Photo Backup service using `BGProcessingTask`
/// (`com.droidlink.ios.photo-backup`) and `PHPhotoLibrary` incremental SHA-256 manifest.
@MainActor
public final class IOSPhotoBackupService: ObservableObject, DroidLinkFeatureModule {
    public static var sharedHandler: (@Sendable () async -> Bool)?

    @Published public var config: ScheduledBackupConfigPayload = ScheduledBackupConfigPayload(
        enabled: false,
        windowStartHour: 23,
        windowStartMinute: 0,
        windowEndHour: 6,
        windowEndMinute: 0,
        wifiOnly: true,
        requiresCharging: true,
        includePhotos: true,
        includeFolders: false
    )
    @Published public private(set) var manifestEntries: [BackupManifestEntryPayload] = []
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var lastRunDate: Date?
    @Published public private(set) var statusSummary: String = "Idle"
    @Published public private(set) var isOnWifi: Bool = true
    @Published public private(set) var photoAuthorizationStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)

    public let handledTypes: Set<MessageType> = [
        .scheduledBackupConfig,
        .scheduledBackupManifestSync,
        .photoBackupRequest
    ]

    private weak var router: DroidLinkTransportRouter?
    private nonisolated(unsafe) let pathMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private let monitorQueue = DispatchQueue(label: "com.droidlink.ios.backup.wifi", qos: .utility)
    private let storageDirectory: URL

    public init(storageDirectory: URL? = nil) {
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageDirectory = base.appendingPathComponent("DroidLinkPhotoBackup", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.storageDirectory, withIntermediateDirectories: true)
        loadPersistedState()
        startWifiMonitor()
    }

    deinit {
        pathMonitor.cancel()
    }

    public static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: DroidLinkAppMetadata.iosPhotoBackupTaskIdentifier,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task {
                let success = await (sharedHandler?() ?? false)
                processingTask.setTaskCompleted(success: success)
            }
            processingTask.expirationHandler = {
                work.cancel()
            }
        }
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func requestPhotoLibraryPermission() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        photoAuthorizationStatus = status
    }

    public func saveConfig(_ newConfig: ScheduledBackupConfigPayload, syncToMac: Bool = true) {
        config = newConfig
        persistConfig()
        scheduleNextBackgroundBackupIfEnabled()
        if syncToMac {
            Task {
                try? await router?.send(type: .scheduledBackupConfig, payload: newConfig, toDeviceId: nil)
            }
        }
    }

    public func scheduleNextBackgroundBackupIfEnabled() {
        let taskId = DroidLinkAppMetadata.iosPhotoBackupTaskIdentifier
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskId)
        guard config.enabled else { return }

        let request = BGProcessingTaskRequest(identifier: taskId)
        request.requiresExternalPower = config.requiresCharging
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    @discardableResult
    public func runScheduledBackupIfEligible(
        activeProfile: MacHostProfile?,
        transferClient: ParallelChunkedTransferClient,
        manualTrigger: Bool = false
    ) async -> Bool {
        guard !isRunning else { return false }
        guard let profile = activeProfile, let host = profile.primaryHost else {
            statusSummary = "No paired Mac available"
            return false
        }

        UIDevice.current.isBatteryMonitoringEnabled = true
        let isCharging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        let comps = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let eligible = PhotoBackupPolicy.isEligibleToRun(
            config: config,
            isOnWifi: isOnWifi,
            isCharging: isCharging,
            hour: comps.hour ?? 0,
            minute: comps.minute ?? 0,
            ignoreWindowForManualRun: manualTrigger
        )
        if !eligible {
            statusSummary = "Waiting for Wi-Fi, charger, or backup window"
            return false
        }

        let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        photoAuthorizationStatus = auth
        guard auth == .authorized || auth == .limited else {
            statusSummary = "Photo Library permission needed"
            return false
        }

        isRunning = true
        statusSummary = "Scanning Photo Library..."
        defer {
            isRunning = false
            scheduleNextBackgroundBackupIfEnabled()
        }

        let existingKeys = Set(manifestEntries.map(\.mediaKey))
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let assets = PHAsset.fetchAssets(with: options)

        var newEntries: [BackupManifestEntryPayload] = []
        let maxPerRun = 25
        let tempExportDir = FileManager.default.temporaryDirectory.appendingPathComponent("dl_photo_backup", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempExportDir, withIntermediateDirectories: true)

        for idx in 0..<assets.count {
            if Task.isCancelled || newEntries.count >= maxPerRun { break }
            let asset = assets.object(at: idx)
            guard !existingKeys.contains(asset.localIdentifier) else { continue }
            guard let resource = PHAssetResource.assetResources(for: asset).first else { continue }

            let creationDate = asset.creationDate ?? Date()
            let relPath = PhotoBackupPolicy.relativePhotoPath(fileName: resource.originalFilename, creationDate: creationDate)
            let exportURL = tempExportDir.appendingPathComponent("\(UUID().uuidString)_\(DroidLinkValidation.sanitizeFileName(resource.originalFilename))")

            let exported = await exportAssetResource(resource, to: exportURL)
            guard exported else { continue }

            let attrs = try? FileManager.default.attributesOfItem(atPath: exportURL.path)
            let sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let sha = ChunkTransferPlanner.sha256FileHex(url: exportURL)
            let mime = asset.mediaType == .video ? "video/mp4" : "image/jpeg"

            transferClient.sendFile(
                fileURL: exportURL,
                mimeType: mime,
                peerDeviceId: profile.deviceId,
                peerName: profile.friendlyLabel,
                peerHost: host,
                peerFingerprint: profile.pinnedCertFingerprint,
                dataPort: profile.chunkedPort,
                relativePath: relPath
            )

            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let entry = BackupManifestEntryPayload(
                mediaKey: asset.localIdentifier,
                fileName: resource.originalFilename,
                relativePath: relPath,
                sha256: sha,
                sizeBytes: sizeBytes,
                modifiedMs: Int64(creationDate.timeIntervalSince1970 * 1000),
                backedUpAtMs: nowMs
            )
            newEntries.append(entry)
            statusSummary = "Queued \(newEntries.count) new photo(s)..."
        }

        if !newEntries.isEmpty {
            manifestEntries.insert(contentsOf: newEntries, at: 0)
            persistManifest()
        }
        lastRunDate = Date()
        statusSummary = newEntries.isEmpty ? "Up to date (\(manifestEntries.count) backed up)" : "Backed up \(newEntries.count) new item(s)"

        let syncPayload = ScheduledBackupManifestSyncPayload(
            entries: Array(manifestEntries.prefix(200)),
            totalBackedUpCount: manifestEntries.count,
            lastRunTimestampMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        try? await router?.send(type: .scheduledBackupManifestSync, payload: syncPayload, toDeviceId: profile.deviceId)
        return true
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .scheduledBackupConfig:
            if let remoteCfg = try? envelope.decodePayload(ScheduledBackupConfigPayload.self) {
                saveConfig(remoteCfg, syncToMac: false)
            }
        case .scheduledBackupManifestSync:
            if let remoteSync = try? envelope.decodePayload(ScheduledBackupManifestSyncPayload.self) {
                let existingIds = Set(manifestEntries.map(\.mediaKey))
                let merged = remoteSync.entries.filter { !existingIds.contains($0.mediaKey) }
                if !merged.isEmpty {
                    manifestEntries.append(contentsOf: merged)
                    persistManifest()
                }
            }
        default:
            break
        }
    }

    private func exportAssetResource(_ resource: PHAssetResource, to url: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = false
            PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                continuation.resume(returning: error == nil)
            }
        }
    }

    private func startWifiMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let wifiUp = (path.status == .satisfied && path.usesInterfaceType(.wifi))
            Task { @MainActor [weak self] in
                self?.isOnWifi = wifiUp
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    private var configURL: URL { storageDirectory.appendingPathComponent("backup-config.json") }
    private var manifestURL: URL { storageDirectory.appendingPathComponent("backup-manifest.json") }

    private func loadPersistedState() {
        if let data = try? Data(contentsOf: configURL),
           let cfg = try? JSONDecoder().decode(ScheduledBackupConfigPayload.self, from: data) {
            self.config = cfg
        }
        if let data = try? Data(contentsOf: manifestURL),
           let entries = try? JSONDecoder().decode([BackupManifestEntryPayload].self, from: data) {
            self.manifestEntries = entries
        }
    }

    private func persistConfig() {
        if let data = try? JSONEncoder().encode(config) {
            try? data.write(to: configURL, options: .atomic)
        }
    }

    private func persistManifest() {
        if let data = try? JSONEncoder().encode(manifestEntries) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }
}
