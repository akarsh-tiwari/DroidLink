// Built with DroidLink by Vaibhav Tripathi.

import Foundation

/// Cached VFS directory entry synchronized into the shared App Group container so
/// macOS Finder (`DroidLinkFileProvider.appex`) can enumerate and fetch Android files on demand.
public struct FileProviderCachedItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let parentPath: String
    public let name: String
    public let isDirectory: Bool
    public let sizeBytes: Int64
    public let modifiedMs: Int64
    public let mimeType: String?
    public let localMaterializedPath: String?

    public init(
        path: String,
        parentPath: String,
        name: String,
        isDirectory: Bool,
        sizeBytes: Int64,
        modifiedMs: Int64,
        mimeType: String? = nil,
        localMaterializedPath: String? = nil
    ) {
        self.path = path
        self.parentPath = parentPath
        self.name = name
        self.isDirectory = isDirectory
        self.sizeBytes = sizeBytes
        self.modifiedMs = modifiedMs
        self.mimeType = mimeType
        self.localMaterializedPath = localMaterializedPath
    }
}

/// Mount status published by the host `DroidLink.app` for `DroidLinkFileProvider`.
public struct FileProviderMountSnapshot: Codable, Equatable, Sendable {
    public let domainIdentifier: String
    public let deviceId: String
    public let deviceName: String
    public let isConnected: Bool
    public let updatedAtMs: Int64
    public let itemsByParent: [String: [FileProviderCachedItem]]

    public init(
        domainIdentifier: String,
        deviceId: String,
        deviceName: String,
        isConnected: Bool,
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        itemsByParent: [String: [FileProviderCachedItem]] = [:]
    ) {
        self.domainIdentifier = domainIdentifier
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.isConnected = isConnected
        self.updatedAtMs = updatedAtMs
        self.itemsByParent = itemsByParent
    }
}

/// Command enqueued by `DroidLinkFileProvider` for the running `DroidLink.app` mTLS host to execute.
public struct FileProviderBridgeCommand: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case list
        case pull
        case push
        case mkdir
        case rename
        case delete
    }

    public var id: String { commandId }
    public let commandId: String
    public let kind: Kind
    public let path: String
    public let destinationPath: String?
    public let localStagingPath: String?
    public let createdAtMs: Int64

    public init(
        commandId: String = UUID().uuidString,
        kind: Kind,
        path: String,
        destinationPath: String? = nil,
        localStagingPath: String? = nil,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.commandId = commandId
        self.kind = kind
        self.path = path
        self.destinationPath = destinationPath
        self.localStagingPath = localStagingPath
        self.createdAtMs = createdAtMs
    }
}

/// Result written by `DroidLink.app` after fulfilling a `FileProviderBridgeCommand`.
public struct FileProviderBridgeResponse: Codable, Equatable, Sendable {
    public let commandId: String
    public let success: Bool
    public let localFilePath: String?
    public let errorMessage: String?
    public let completedAtMs: Int64

    public init(
        commandId: String,
        success: Bool,
        localFilePath: String? = nil,
        errorMessage: String? = nil,
        completedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.commandId = commandId
        self.success = success
        self.localFilePath = localFilePath
        self.errorMessage = errorMessage
        self.completedAtMs = completedAtMs
    }
}

/// Shared App Group (`group.com.droidlink.macos`) IPC container bridging `DroidLink.app` mTLS VFS
/// and the native macOS Finder `DroidLinkFileProvider` extension (`FEAT-1`).
public final class FileProviderBridgeIPC: @unchecked Sendable {
    public static let appGroupIdentifier = "group.com.droidlink.macos"
    public static let domainIdentifier = "com.droidlink.macos.android-storage"
    public static let commandNotificationName = "com.droidlink.macos.FileProviderCommandReady"
    public static let snapshotNotificationName = "com.droidlink.macos.FileProviderSnapshotUpdated"

    public let rootDirectory: URL
    private let commandsDirectory: URL
    private let responsesDirectory: URL
    private let materializedDirectory: URL
    private let snapshotFileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(customRootDirectory: URL? = nil) {
        let base: URL
        if let customRootDirectory {
            base = customRootDirectory
        } else if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier) {
            base = groupURL.appendingPathComponent("FileProviderBridge", isDirectory: true)
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            base = appSupport.appendingPathComponent("DroidLink/FileProviderBridge", isDirectory: true)
        }
        self.rootDirectory = base
        self.commandsDirectory = base.appendingPathComponent("commands", isDirectory: true)
        self.responsesDirectory = base.appendingPathComponent("responses", isDirectory: true)
        self.materializedDirectory = base.appendingPathComponent("materialized", isDirectory: true)
        self.snapshotFileURL = base.appendingPathComponent("vfs-snapshot.json")

        for dir in [rootDirectory, commandsDirectory, responsesDirectory, materializedDirectory] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    public func writeSnapshot(_ snapshot: FileProviderMountSnapshot) throws {
        let data = try encoder.encode(snapshot)
        try data.write(to: snapshotFileURL, options: [.atomic])
    }

    public func readSnapshot() -> FileProviderMountSnapshot? {
        guard let data = try? Data(contentsOf: snapshotFileURL) else { return nil }
        return try? decoder.decode(FileProviderMountSnapshot.self, from: data)
    }

    public func enqueueCommand(_ command: FileProviderBridgeCommand) throws {
        let url = commandsDirectory.appendingPathComponent("cmd-\(command.commandId).json")
        let data = try encoder.encode(command)
        try data.write(to: url, options: [.atomic])
    }

    public func drainCommands() -> [FileProviderBridgeCommand] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: commandsDirectory, includingPropertiesForKeys: nil) else {
            return []
        }
        var commands: [FileProviderBridgeCommand] = []
        for url in files where url.lastPathComponent.hasPrefix("cmd-") && url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let cmd = try? decoder.decode(FileProviderBridgeCommand.self, from: data) {
                commands.append(cmd)
            }
            try? FileManager.default.removeItem(at: url)
        }
        return commands.sorted { $0.createdAtMs < $1.createdAtMs }
    }

    public func writeResponse(_ response: FileProviderBridgeResponse) throws {
        let url = responsesDirectory.appendingPathComponent("resp-\(response.commandId).json")
        let data = try encoder.encode(response)
        try data.write(to: url, options: [.atomic])
    }

    public func consumeResponse(commandId: String) -> FileProviderBridgeResponse? {
        let url = responsesDirectory.appendingPathComponent("resp-\(commandId).json")
        guard let data = try? Data(contentsOf: url),
              let resp = try? decoder.decode(FileProviderBridgeResponse.self, from: data) else {
            return nil
        }
        try? FileManager.default.removeItem(at: url)
        return resp
    }

    public func materializedURL(forVirtualPath virtualPath: String) -> URL {
        let normalized = Self.normalizeVirtualPath(virtualPath)
        let safeRel = normalized
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .split(separator: "/")
            .map { $0.replacingOccurrences(of: "..", with: "_") }
            .joined(separator: "/")
        let target = materializedDirectory.appendingPathComponent(safeRel.isEmpty ? "item" : safeRel)
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        return target
    }

    public static func normalizeVirtualPath(_ rawPath: String) -> String {
        let replaced = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        if replaced.isEmpty || replaced == "/" { return "/" }
        var cleaned = replaced
        for prefix in ["/storage/emulated/0", "/sdcard", "/mnt/sdcard"] {
            if cleaned.caseInsensitiveCompare(prefix) == .orderedSame {
                return "/"
            }
            if cleaned.lowercased().hasPrefix(prefix + "/") {
                cleaned = String(cleaned.dropFirst(prefix.count))
                break
            }
        }
        let segments = cleaned.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return segments.isEmpty ? "/" : "/" + segments.joined(separator: "/")
    }

    public static func parentVirtualPath(of virtualPath: String) -> String {
        let normalized = normalizeVirtualPath(virtualPath)
        if normalized == "/" { return "/" }
        var parts = normalized.split(separator: "/").map(String.init)
        parts.removeLast()
        return parts.isEmpty ? "/" : "/" + parts.joined(separator: "/")
    }
}
