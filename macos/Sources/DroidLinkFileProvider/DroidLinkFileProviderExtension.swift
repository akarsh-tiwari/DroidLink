// Built with DroidLink by Vaibhav Tripathi.

import Foundation
#if os(macOS) && canImport(FileProvider)
import FileProvider
import UniformTypeIdentifiers

// MARK: - Self-Contained App Group IPC Models (matches DroidLinkCore/IPC/FileProviderBridgeIPC.swift)

private struct BridgeCachedItem: Codable, Equatable, Sendable {
    let path: String
    let parentPath: String
    let name: String
    let isDirectory: Bool
    let sizeBytes: Int64
    let modifiedMs: Int64
    let mimeType: String?
    let localMaterializedPath: String?
}

private struct BridgeMountSnapshot: Codable, Equatable, Sendable {
    let domainIdentifier: String
    let deviceId: String
    let deviceName: String
    let isConnected: Bool
    let updatedAtMs: Int64
    let itemsByParent: [String: [BridgeCachedItem]]
}

private struct BridgeCommand: Codable, Equatable, Sendable {
    let commandId: String
    let kind: String
    let path: String
    let destinationPath: String?
    let localStagingPath: String?
    let createdAtMs: Int64
}

private struct BridgeResponse: Codable, Equatable, Sendable {
    let commandId: String
    let success: Bool
    let localFilePath: String?
    let errorMessage: String?
    let completedAtMs: Int64
}

private final class ExtensionBridgeStore: @unchecked Sendable {
    static let appGroupId = "group.com.droidlink.macos"
    static let commandNotification = Notification.Name("com.droidlink.macos.FileProviderCommandReady")

    let rootDir: URL
    let commandsDir: URL
    let responsesDir: URL
    let materializedDir: URL
    let snapshotURL: URL

    init() {
        let base: URL
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupId) {
            base = groupURL.appendingPathComponent("FileProviderBridge", isDirectory: true)
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            base = appSupport.appendingPathComponent("DroidLink/FileProviderBridge", isDirectory: true)
        }
        self.rootDir = base
        self.commandsDir = base.appendingPathComponent("commands", isDirectory: true)
        self.responsesDir = base.appendingPathComponent("responses", isDirectory: true)
        self.materializedDir = base.appendingPathComponent("materialized", isDirectory: true)
        self.snapshotURL = base.appendingPathComponent("vfs-snapshot.json")
        for dir in [rootDir, commandsDir, responsesDir, materializedDir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func readSnapshot() -> BridgeMountSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL) else { return nil }
        return try? JSONDecoder().decode(BridgeMountSnapshot.self, from: data)
    }

    func lookupItem(virtualPath: String) -> BridgeCachedItem? {
        guard let snap = readSnapshot() else { return nil }
        for (_, items) in snap.itemsByParent {
            if let match = items.first(where: { $0.path == virtualPath }) {
                return match
            }
        }
        return nil
    }

    func executeCommand(
        kind: String,
        path: String,
        destinationPath: String? = nil,
        localStagingPath: String? = nil,
        timeoutSeconds: TimeInterval = 12.0
    ) -> BridgeResponse? {
        let cmdId = UUID().uuidString
        let cmd = BridgeCommand(
            commandId: cmdId,
            kind: kind,
            path: path,
            destinationPath: destinationPath,
            localStagingPath: localStagingPath,
            createdAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        let cmdURL = commandsDir.appendingPathComponent("cmd-\(cmdId).json")
        guard let data = try? JSONEncoder().encode(cmd) else { return nil }
        try? data.write(to: cmdURL, options: [.atomic])

        DistributedNotificationCenter.default().postNotificationName(
            Self.commandNotification,
            object: nil,
            userInfo: ["commandId": cmdId],
            deliverImmediately: true
        )

        let respURL = responsesDir.appendingPathComponent("resp-\(cmdId).json")
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if let respData = try? Data(contentsOf: respURL),
               let resp = try? JSONDecoder().decode(BridgeResponse.self, from: respData) {
                try? FileManager.default.removeItem(at: respURL)
                return resp
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return nil
    }
}

// MARK: - NSFileProviderItem

final class DroidLinkFileProviderItem: NSObject, NSFileProviderItem {
    private let cached: BridgeCachedItem

    fileprivate init(cached: BridgeCachedItem) {
        self.cached = cached
        super.init()
    }

    var itemIdentifier: NSFileProviderItemIdentifier {
        cached.path == "/" ? .rootContainer : NSFileProviderItemIdentifier(cached.path)
    }

    var parentItemIdentifier: NSFileProviderItemIdentifier {
        if cached.path == "/" { return .rootContainer }
        return cached.parentPath == "/" ? .rootContainer : NSFileProviderItemIdentifier(cached.parentPath)
    }

    var filename: String {
        cached.name.isEmpty ? "Android Storage" : cached.name
    }

    var contentType: UTType {
        if cached.isDirectory { return .folder }
        let ext = (cached.name as NSString).pathExtension
        return UTType(filenameExtension: ext) ?? .data
    }

    var documentSize: NSNumber? {
        cached.isDirectory ? nil : NSNumber(value: cached.sizeBytes)
    }

    var contentModificationDate: Date? {
        Date(timeIntervalSince1970: TimeInterval(cached.modifiedMs) / 1000.0)
    }

    var capabilities: NSFileProviderItemCapabilities {
        if cached.isDirectory {
            return [.allowsReading, .allowsAddingSubItems, .allowsRenaming, .allowsDeleting, .allowsContentEnumerating]
        }
        return [.allowsReading, .allowsWriting, .allowsRenaming, .allowsDeleting]
    }

    var itemVersion: NSFileProviderItemVersion {
        let tag = Data("\(cached.modifiedMs):\(cached.sizeBytes)".utf8)
        return NSFileProviderItemVersion(contentVersion: tag, metadataVersion: tag)
    }
}

// MARK: - NSFileProviderEnumerator

final class DroidLinkFileProviderEnumerator: NSObject, NSFileProviderEnumerator {
    private let enumeratedIdentifier: NSFileProviderItemIdentifier
    private let store: ExtensionBridgeStore

    fileprivate init(enumeratedItemIdentifier: NSFileProviderItemIdentifier, store: ExtensionBridgeStore) {
        self.enumeratedIdentifier = enumeratedItemIdentifier
        self.store = store
        super.init()
    }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let virtualParent = enumeratedIdentifier == .rootContainer ? "/" : enumeratedIdentifier.rawValue
        var snapshot = store.readSnapshot()
        if snapshot?.itemsByParent[virtualParent] == nil {
            _ = store.executeCommand(kind: "list", path: virtualParent, timeoutSeconds: 6.0)
            snapshot = store.readSnapshot()
        }
        let entries = snapshot?.itemsByParent[virtualParent] ?? []
        let items = entries.map { DroidLinkFileProviderItem(cached: $0) }
        observer.didEnumerate(items)
        observer.finishEnumerating(upTo: nil)
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        observer.finishEnumeratingChanges(upTo: anchor, moreComing: false)
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        let updatedMs = store.readSnapshot()?.updatedAtMs ?? 0
        completionHandler(NSFileProviderSyncAnchor(Data("\(updatedMs)".utf8)))
    }
}

// MARK: - NSFileProviderReplicatedExtension

/// `[FEAT-1]` Native macOS Finder FileProvider extension mounting paired Android storage
/// in Finder's sidebar over DroidLink's App Group IPC / mTLS VFS bridge (zero ADB required).
@objc(DroidLinkFileProviderExtension)
public final class DroidLinkFileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    private let domain: NSFileProviderDomain
    private let store = ExtensionBridgeStore()
    private let workQueue = DispatchQueue(label: "com.droidlink.macos.fileprovider.work", qos: .userInitiated)

    public required init(domain: NSFileProviderDomain) {
        self.domain = domain
        super.init()
    }

    public func invalidate() {}

    public func item(
        for identifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        workQueue.async { [store] in
            if identifier == .rootContainer {
                let root = BridgeCachedItem(
                    path: "/",
                    parentPath: "/",
                    name: store.readSnapshot()?.deviceName ?? "Android Storage",
                    isDirectory: true,
                    sizeBytes: 0,
                    modifiedMs: store.readSnapshot()?.updatedAtMs ?? 0,
                    mimeType: "inode/directory",
                    localMaterializedPath: nil
                )
                progress.completedUnitCount = 1
                completionHandler(DroidLinkFileProviderItem(cached: root), nil)
                return
            }
            if let found = store.lookupItem(virtualPath: identifier.rawValue) {
                progress.completedUnitCount = 1
                completionHandler(DroidLinkFileProviderItem(cached: found), nil)
            } else {
                progress.completedUnitCount = 1
                completionHandler(nil, NSFileProviderError(.noSuchItem))
            }
        }
        return progress
    }

    public func fetchContents(
        for itemIdentifier: NSFileProviderItemIdentifier,
        version requestedVersion: NSFileProviderItemVersion?,
        request: NSFileProviderRequest,
        completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 100)
        workQueue.async { [store] in
            let virtualPath = itemIdentifier.rawValue
            guard let item = store.lookupItem(virtualPath: virtualPath) else {
                completionHandler(nil, nil, NSFileProviderError(.noSuchItem))
                return
            }
            let stagingURL = store.materializedDir.appendingPathComponent("\(UUID().uuidString)_\(item.name)")
            guard let resp = store.executeCommand(
                kind: "pull",
                path: virtualPath,
                localStagingPath: stagingURL.path,
                timeoutSeconds: 30.0
            ), resp.success, let localPath = resp.localFilePath else {
                completionHandler(nil, nil, NSFileProviderError(.serverUnreachable))
                return
            }
            progress.completedUnitCount = 100
            completionHandler(URL(fileURLWithPath: localPath), DroidLinkFileProviderItem(cached: item), nil)
        }
        return progress
    }

    public func createItem(
        basedOn itemTemplate: NSFileProviderItem,
        fields: NSFileProviderItemFields,
        contents url: URL?,
        options: NSFileProviderCreateItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        workQueue.async { [store] in
            let parentPath = itemTemplate.parentItemIdentifier == .rootContainer ? "/" : itemTemplate.parentItemIdentifier.rawValue
            let remotePath = parentPath == "/" ? "/\(itemTemplate.filename)" : "\(parentPath)/\(itemTemplate.filename)"
            let isDir = itemTemplate.contentType == .folder

            let resp: BridgeResponse?
            if isDir {
                resp = store.executeCommand(kind: "mkdir", path: remotePath)
            } else if let url {
                resp = store.executeCommand(kind: "push", path: remotePath, localStagingPath: url.path, timeoutSeconds: 30.0)
            } else {
                resp = nil
            }

            guard let resp, resp.success else {
                completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
                return
            }

            let created = BridgeCachedItem(
                path: remotePath,
                parentPath: parentPath,
                name: itemTemplate.filename,
                isDirectory: isDir,
                sizeBytes: (itemTemplate.documentSize ?? nil)?.int64Value ?? 0,
                modifiedMs: Int64(Date().timeIntervalSince1970 * 1000),
                mimeType: nil,
                localMaterializedPath: nil
            )
            progress.completedUnitCount = 1
            completionHandler(DroidLinkFileProviderItem(cached: created), [], false, nil)
        }
        return progress
    }

    public func modifyItem(
        _ item: NSFileProviderItem,
        baseVersion version: NSFileProviderItemVersion,
        changedFields: NSFileProviderItemFields,
        contents newContents: URL?,
        options: NSFileProviderModifyItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        workQueue.async { [store] in
            var activePath = item.itemIdentifier.rawValue
            let parentPath = item.parentItemIdentifier == .rootContainer ? "/" : item.parentItemIdentifier.rawValue

            if changedFields.contains(.filename) || changedFields.contains(.parentItemIdentifier) {
                let targetPath = parentPath == "/" ? "/\(item.filename)" : "\(parentPath)/\(item.filename)"
                guard let resp = store.executeCommand(kind: "rename", path: activePath, destinationPath: targetPath),
                      resp.success else {
                    completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
                    return
                }
                activePath = targetPath
            }

            if changedFields.contains(.contents), let newContents {
                guard let resp = store.executeCommand(kind: "push", path: activePath, localStagingPath: newContents.path, timeoutSeconds: 30.0),
                      resp.success else {
                    completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable))
                    return
                }
            }

            let updated = BridgeCachedItem(
                path: activePath,
                parentPath: parentPath,
                name: item.filename,
                isDirectory: item.contentType == .folder,
                sizeBytes: (item.documentSize ?? nil)?.int64Value ?? 0,
                modifiedMs: Int64(Date().timeIntervalSince1970 * 1000),
                mimeType: nil,
                localMaterializedPath: nil
            )
            progress.completedUnitCount = 1
            completionHandler(DroidLinkFileProviderItem(cached: updated), [], false, nil)
        }
        return progress
    }

    public func deleteItem(
        identifier: NSFileProviderItemIdentifier,
        baseVersion version: NSFileProviderItemVersion,
        options: NSFileProviderDeleteItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping (Error?) -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        workQueue.async { [store] in
            guard let resp = store.executeCommand(kind: "delete", path: identifier.rawValue), resp.success else {
                completionHandler(NSFileProviderError(.serverUnreachable))
                return
            }
            progress.completedUnitCount = 1
            completionHandler(nil)
        }
        return progress
    }

    public func enumerator(
        for containerItemIdentifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest
    ) throws -> NSFileProviderEnumerator {
        DroidLinkFileProviderEnumerator(enumeratedItemIdentifier: containerItemIdentifier, store: store)
    }
}
#endif
