import AppKit
import Combine
import Foundation

/// Tracks Android's WorkManager Scheduled Auto-Backup configuration & hashed SHA-256 manifest
/// on macOS, exposing schedule controls and `YYYY/MM` backup destination folder access.
@MainActor
public final class ScheduledBackupModule: ObservableObject, DroidLinkFeatureModule {
    @Published public var config: ScheduledBackupConfigPayload = ScheduledBackupConfigPayload()
    @Published public private(set) var manifestEntries: [BackupManifestEntryPayload] = []
    @Published public private(set) var totalBackedUpCount: Int = 0
    @Published public private(set) var lastRunTimestampMs: Int64?

    public let handledTypes: Set<MessageType> = [
        .scheduledBackupConfig,
        .scheduledBackupManifestSync
    ]

    private weak var router: DroidLinkTransportRouter?
    public let backupRootDirectory: URL
    private let manifestStoreURL: URL

    public init(router: DroidLinkTransportRouter? = nil, directory: URL? = nil) {
        self.router = router
        let baseDir = directory ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("DroidLink/Backup", isDirectory: true)
        self.backupRootDirectory = baseDir
        let supportDir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("DroidLink", isDirectory: true)
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        self.manifestStoreURL = supportDir.appendingPathComponent("scheduled-backup-manifest-v2.json")
        loadPersistedManifest()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func pushConfig(_ updated: ScheduledBackupConfigPayload, toDeviceId deviceId: String? = nil) {
        self.config = updated
        Task {
            try? await router?.send(
                type: .scheduledBackupConfig,
                payload: updated,
                toDeviceId: deviceId
            )
        }
    }

    public func openBackupFolderInFinder() {
        try? FileManager.default.createDirectory(at: backupRootDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(backupRootDirectory)
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .scheduledBackupConfig:
            guard let cfg = try? envelope.decodePayload(ScheduledBackupConfigPayload.self) else { return }
            self.config = cfg

        case .scheduledBackupManifestSync:
            guard let sync = try? envelope.decodePayload(ScheduledBackupManifestSyncPayload.self) else { return }
            var byKey = Dictionary(uniqueKeysWithValues: manifestEntries.map { ($0.mediaKey, $0) })
            for entry in sync.entries {
                byKey[entry.mediaKey] = entry
            }
            manifestEntries = byKey.values.sorted { $0.backedUpAtMs > $1.backedUpAtMs }
            totalBackedUpCount = max(sync.totalBackedUpCount, manifestEntries.count)
            lastRunTimestampMs = sync.lastRunTimestampMs ?? lastRunTimestampMs
            persistManifest()

        default:
            break
        }
    }

    private func loadPersistedManifest() {
        guard let data = try? Data(contentsOf: manifestStoreURL),
              let saved = try? ProtocolCodec.decoder.decode(ScheduledBackupManifestSyncPayload.self, from: data) else {
            return
        }
        manifestEntries = saved.entries
        totalBackedUpCount = saved.totalBackedUpCount
        lastRunTimestampMs = saved.lastRunTimestampMs
    }

    private func persistManifest() {
        let payload = ScheduledBackupManifestSyncPayload(
            entries: manifestEntries,
            totalBackedUpCount: totalBackedUpCount,
            lastRunTimestampMs: lastRunTimestampMs
        )
        if let data = try? ProtocolCodec.encoder.encode(payload) {
            try? data.write(to: manifestStoreURL, options: [.atomic])
        }
    }
}
