// Built with DroidLink by Vaibhav Tripathi.

import Foundation

// MARK: - Virtual File System (VFS) Payloads

public struct VfsEntryItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let sizeBytes: Int64
    public let modifiedMs: Int64
    public let mimeType: String?
    public let isReadable: Bool
    public let isWritable: Bool
    public let sha256: String?

    public init(
        name: String,
        path: String,
        isDirectory: Bool,
        sizeBytes: Int64,
        modifiedMs: Int64,
        mimeType: String? = nil,
        isReadable: Bool = true,
        isWritable: Bool = true,
        sha256: String? = nil
    ) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.sizeBytes = sizeBytes
        self.modifiedMs = modifiedMs
        self.mimeType = mimeType
        self.isReadable = isReadable
        self.isWritable = isWritable
        self.sha256 = sha256
    }
}

public struct FsListPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let path: String
    public let includeHidden: Bool
    public let cursor: String?
    public let limit: Int

    public init(
        requestId: String = UUID().uuidString,
        path: String,
        includeHidden: Bool = false,
        cursor: String? = nil,
        limit: Int = 200
    ) {
        self.requestId = requestId
        self.path = path
        self.includeHidden = includeHidden
        self.cursor = cursor
        self.limit = limit
    }
}

public struct FsListResponsePayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let path: String
    public let entries: [VfsEntryItem]
    public let nextCursor: String?
    public let errorMessage: String?

    public init(
        requestId: String,
        path: String,
        entries: [VfsEntryItem],
        nextCursor: String? = nil,
        errorMessage: String? = nil
    ) {
        self.requestId = requestId
        self.path = path
        self.entries = entries
        self.nextCursor = nextCursor
        self.errorMessage = errorMessage
    }
}

public struct FsStatPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let path: String
    public let computeSha256: Bool

    public init(
        requestId: String = UUID().uuidString,
        path: String,
        computeSha256: Bool = false
    ) {
        self.requestId = requestId
        self.path = path
        self.computeSha256 = computeSha256
    }
}

public struct FsStatResponsePayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let exists: Bool
    public let entry: VfsEntryItem?
    public let errorMessage: String?

    public init(
        requestId: String,
        exists: Bool,
        entry: VfsEntryItem? = nil,
        errorMessage: String? = nil
    ) {
        self.requestId = requestId
        self.exists = exists
        self.entry = entry
        self.errorMessage = errorMessage
    }
}

public struct FsThumbnailPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let path: String
    public let maxWidth: Int
    public let maxHeight: Int
    public let quality: Int

    public init(
        requestId: String = UUID().uuidString,
        path: String,
        maxWidth: Int = 256,
        maxHeight: Int = 256,
        quality: Int = 75
    ) {
        self.requestId = requestId
        self.path = path
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.quality = quality
    }
}

public struct FsThumbnailResponsePayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let path: String
    public let mimeType: String
    public let width: Int
    public let height: Int
    public let thumbnailBase64: String?
    public let errorMessage: String?

    public init(
        requestId: String,
        path: String,
        mimeType: String = "image/jpeg",
        width: Int = 0,
        height: Int = 0,
        thumbnailBase64: String? = nil,
        errorMessage: String? = nil
    ) {
        self.requestId = requestId
        self.path = path
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.thumbnailBase64 = thumbnailBase64
        self.errorMessage = errorMessage
    }
}

public struct FsMkdirPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let path: String
    public let createIntermediates: Bool

    public init(
        requestId: String = UUID().uuidString,
        path: String,
        createIntermediates: Bool = true
    ) {
        self.requestId = requestId
        self.path = path
        self.createIntermediates = createIntermediates
    }
}

public struct FsRenamePayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let sourcePath: String
    public let destinationPath: String
    public let overwrite: Bool

    public init(
        requestId: String = UUID().uuidString,
        sourcePath: String,
        destinationPath: String,
        overwrite: Bool = false
    ) {
        self.requestId = requestId
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.overwrite = overwrite
    }
}

public struct FsDeletePayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let path: String
    public let recursive: Bool
    public let moveToTrash: Bool

    public init(
        requestId: String = UUID().uuidString,
        path: String,
        recursive: Bool = false,
        moveToTrash: Bool = true
    ) {
        self.requestId = requestId
        self.path = path
        self.recursive = recursive
        self.moveToTrash = moveToTrash
    }
}

public struct FsOpResultPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let operation: String
    public let success: Bool
    public let resultingPath: String?
    public let errorMessage: String?

    public init(
        requestId: String,
        operation: String,
        success: Bool,
        resultingPath: String? = nil,
        errorMessage: String? = nil
    ) {
        self.requestId = requestId
        self.operation = operation
        self.success = success
        self.resultingPath = resultingPath
        self.errorMessage = errorMessage
    }
}

public struct FsRangePullPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let path: String
    public let offsetBytes: Int64
    public let lengthBytes: Int

    public init(
        requestId: String = UUID().uuidString,
        path: String,
        offsetBytes: Int64,
        lengthBytes: Int
    ) {
        self.requestId = requestId
        self.path = path
        self.offsetBytes = offsetBytes
        self.lengthBytes = lengthBytes
    }
}

public struct FsRangePullResponsePayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let path: String
    public let offsetBytes: Int64
    public let totalBytes: Int64
    public let dataBase64: String
    public let chunkSha256: String
    public let eof: Bool
    public let errorMessage: String?

    public init(
        requestId: String,
        path: String,
        offsetBytes: Int64,
        totalBytes: Int64,
        dataBase64: String,
        chunkSha256: String,
        eof: Bool,
        errorMessage: String? = nil
    ) {
        self.requestId = requestId
        self.path = path
        self.offsetBytes = offsetBytes
        self.totalBytes = totalBytes
        self.dataBase64 = dataBase64
        self.chunkSha256 = chunkSha256
        self.eof = eof
        self.errorMessage = errorMessage
    }
}

public struct FsRangePushPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let path: String
    public let offsetBytes: Int64
    public let totalBytes: Int64
    public let dataBase64: String
    public let chunkSha256: String
    public let truncate: Bool
    public let commit: Bool

    public init(
        requestId: String = UUID().uuidString,
        path: String,
        offsetBytes: Int64,
        totalBytes: Int64,
        dataBase64: String,
        chunkSha256: String,
        truncate: Bool = false,
        commit: Bool = false
    ) {
        self.requestId = requestId
        self.path = path
        self.offsetBytes = offsetBytes
        self.totalBytes = totalBytes
        self.dataBase64 = dataBase64
        self.chunkSha256 = chunkSha256
        self.truncate = truncate
        self.commit = commit
    }
}

public struct FsRangePushAckPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let path: String
    public let acceptedOffsetBytes: Int64
    public let bytesWritten: Int
    public let verifiedSha256: String?
    public let success: Bool
    public let errorMessage: String?

    public init(
        requestId: String,
        path: String,
        acceptedOffsetBytes: Int64,
        bytesWritten: Int,
        verifiedSha256: String? = nil,
        success: Bool,
        errorMessage: String? = nil
    ) {
        self.requestId = requestId
        self.path = path
        self.acceptedOffsetBytes = acceptedOffsetBytes
        self.bytesWritten = bytesWritten
        self.verifiedSha256 = verifiedSha256
        self.success = success
        self.errorMessage = errorMessage
    }
}

// MARK: - Delta Sync Payloads

public struct DeltaBlockSigWireItem: Codable, Equatable, Sendable {
    public let blockIndex: Int
    public let offsetBytes: Int64
    public let lengthBytes: Int
    public let weakRollingHash: UInt32
    public let strongSha256: String

    public init(
        blockIndex: Int,
        offsetBytes: Int64,
        lengthBytes: Int,
        weakRollingHash: UInt32,
        strongSha256: String
    ) {
        self.blockIndex = blockIndex
        self.offsetBytes = offsetBytes
        self.lengthBytes = lengthBytes
        self.weakRollingHash = weakRollingHash
        self.strongSha256 = strongSha256
    }
}

public struct DeltaSigPayload: Codable, Equatable, Sendable {
    public let syncRootId: String
    public let relativePath: String
    public let blockSizeBytes: Int
    public let totalBytes: Int64
    public let fileSha256: String
    public let modifiedMs: Int64
    public let revisionId: String
    public let blocks: [DeltaBlockSigWireItem]

    public init(
        syncRootId: String,
        relativePath: String,
        blockSizeBytes: Int,
        totalBytes: Int64,
        fileSha256: String,
        modifiedMs: Int64,
        revisionId: String,
        blocks: [DeltaBlockSigWireItem]
    ) {
        self.syncRootId = syncRootId
        self.relativePath = relativePath
        self.blockSizeBytes = blockSizeBytes
        self.totalBytes = totalBytes
        self.fileSha256 = fileSha256
        self.modifiedMs = modifiedMs
        self.revisionId = revisionId
        self.blocks = blocks
    }
}

public struct DeltaPatchWireOp: Codable, Equatable, Sendable {
    public let kind: String // "copy" | "literal"
    public let blockIndex: Int?
    public let offsetBytes: Int64?
    public let lengthBytes: Int
    public let dataBase64: String?

    public init(
        kind: String,
        blockIndex: Int? = nil,
        offsetBytes: Int64? = nil,
        lengthBytes: Int,
        dataBase64: String? = nil
    ) {
        self.kind = kind
        self.blockIndex = blockIndex
        self.offsetBytes = offsetBytes
        self.lengthBytes = lengthBytes
        self.dataBase64 = dataBase64
    }
}

public struct DeltaPatchPayload: Codable, Equatable, Sendable {
    public let syncRootId: String
    public let relativePath: String
    public let baseFileSha256: String
    public let targetFileSha256: String
    public let baseRevisionId: String
    public let targetRevisionId: String
    public let blockSizeBytes: Int
    public let targetTotalBytes: Int64
    public let operations: [DeltaPatchWireOp]
    public let savedBytes: Int64
    public let literalBytes: Int64

    public init(
        syncRootId: String,
        relativePath: String,
        baseFileSha256: String,
        targetFileSha256: String,
        baseRevisionId: String,
        targetRevisionId: String,
        blockSizeBytes: Int,
        targetTotalBytes: Int64,
        operations: [DeltaPatchWireOp],
        savedBytes: Int64,
        literalBytes: Int64
    ) {
        self.syncRootId = syncRootId
        self.relativePath = relativePath
        self.baseFileSha256 = baseFileSha256
        self.targetFileSha256 = targetFileSha256
        self.baseRevisionId = baseRevisionId
        self.targetRevisionId = targetRevisionId
        self.blockSizeBytes = blockSizeBytes
        self.targetTotalBytes = targetTotalBytes
        self.operations = operations
        self.savedBytes = savedBytes
        self.literalBytes = literalBytes
    }
}

public struct DeltaPatchAckPayload: Codable, Equatable, Sendable {
    public let syncRootId: String
    public let relativePath: String
    public let appliedRevisionId: String
    public let verifiedSha256: String
    public let success: Bool
    public let errorMessage: String?

    public init(
        syncRootId: String,
        relativePath: String,
        appliedRevisionId: String,
        verifiedSha256: String,
        success: Bool,
        errorMessage: String? = nil
    ) {
        self.syncRootId = syncRootId
        self.relativePath = relativePath
        self.appliedRevisionId = appliedRevisionId
        self.verifiedSha256 = verifiedSha256
        self.success = success
        self.errorMessage = errorMessage
    }
}

public struct DeltaConflictPayload: Codable, Equatable, Sendable {
    public let syncRootId: String
    public let relativePath: String
    public let commonAncestorSha256: String?
    public let localSha256: String
    public let remoteSha256: String
    public let localModifiedMs: Int64
    public let remoteModifiedMs: Int64
    public let localDeviceId: String
    public let remoteDeviceId: String
    public let resolution: String
    public let conflictCopyPath: String?

    public init(
        syncRootId: String,
        relativePath: String,
        commonAncestorSha256: String? = nil,
        localSha256: String,
        remoteSha256: String,
        localModifiedMs: Int64,
        remoteModifiedMs: Int64,
        localDeviceId: String,
        remoteDeviceId: String,
        resolution: String,
        conflictCopyPath: String? = nil
    ) {
        self.syncRootId = syncRootId
        self.relativePath = relativePath
        self.commonAncestorSha256 = commonAncestorSha256
        self.localSha256 = localSha256
        self.remoteSha256 = remoteSha256
        self.localModifiedMs = localModifiedMs
        self.remoteModifiedMs = remoteModifiedMs
        self.localDeviceId = localDeviceId
        self.remoteDeviceId = remoteDeviceId
        self.resolution = resolution
        self.conflictCopyPath = conflictCopyPath
    }
}

// MARK: - Camera Roll Lazy Preview Payloads

public struct CameraRollMediaItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { mediaId }
    public let mediaId: String
    public let fileName: String
    public let mimeType: String
    public let sizeBytes: Int64
    public let width: Int
    public let height: Int
    public let durationMs: Int64?
    public let takenAtMs: Int64
    public let bucketName: String

    public init(
        mediaId: String,
        fileName: String,
        mimeType: String,
        sizeBytes: Int64,
        width: Int,
        height: Int,
        durationMs: Int64? = nil,
        takenAtMs: Int64,
        bucketName: String = "Camera"
    ) {
        self.mediaId = mediaId
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.width = width
        self.height = height
        self.durationMs = durationMs
        self.takenAtMs = takenAtMs
        self.bucketName = bucketName
    }
}

public struct CameraRollListPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let bucketId: String?
    public let cursor: String?
    public let limit: Int
    public let includeVideos: Bool

    public init(
        requestId: String = UUID().uuidString,
        bucketId: String? = nil,
        cursor: String? = nil,
        limit: Int = 60,
        includeVideos: Bool = true
    ) {
        self.requestId = requestId
        self.bucketId = bucketId
        self.cursor = cursor
        self.limit = limit
        self.includeVideos = includeVideos
    }
}

public struct CameraRollListResponsePayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let items: [CameraRollMediaItem]
    public let nextCursor: String?

    public init(requestId: String, items: [CameraRollMediaItem], nextCursor: String? = nil) {
        self.requestId = requestId
        self.items = items
        self.nextCursor = nextCursor
    }
}

public struct CameraRollThumbPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let mediaIds: [String]
    public let maxDimensionPx: Int
    public let quality: Int

    public init(
        requestId: String = UUID().uuidString,
        mediaIds: [String],
        maxDimensionPx: Int = 240,
        quality: Int = 72
    ) {
        self.requestId = requestId
        self.mediaIds = mediaIds
        self.maxDimensionPx = maxDimensionPx
        self.quality = quality
    }
}

public struct CameraRollThumbItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { mediaId }
    public let mediaId: String
    public let mimeType: String
    public let width: Int
    public let height: Int
    public let thumbnailBase64: String

    public init(
        mediaId: String,
        mimeType: String = "image/jpeg",
        width: Int,
        height: Int,
        thumbnailBase64: String
    ) {
        self.mediaId = mediaId
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.thumbnailBase64 = thumbnailBase64
    }
}

public struct CameraRollThumbResponsePayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let thumbnails: [CameraRollThumbItem]

    public init(requestId: String, thumbnails: [CameraRollThumbItem]) {
        self.requestId = requestId
        self.thumbnails = thumbnails
    }
}

public struct CameraRollFetchPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let mediaId: String
    public let originalQuality: Bool
    public let preferredTransferPort: Int?

    public init(
        requestId: String = UUID().uuidString,
        mediaId: String,
        originalQuality: Bool = true,
        preferredTransferPort: Int? = nil
    ) {
        self.requestId = requestId
        self.mediaId = mediaId
        self.originalQuality = originalQuality
        self.preferredTransferPort = preferredTransferPort
    }
}

public struct CameraRollFetchResponsePayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let mediaId: String
    public let transferId: String?
    public let fileName: String
    public let mimeType: String
    public let sizeBytes: Int64
    public let sha256: String?
    public let accepted: Bool
    public let errorMessage: String?

    public init(
        requestId: String,
        mediaId: String,
        transferId: String? = nil,
        fileName: String,
        mimeType: String,
        sizeBytes: Int64,
        sha256: String? = nil,
        accepted: Bool,
        errorMessage: String? = nil
    ) {
        self.requestId = requestId
        self.mediaId = mediaId
        self.transferId = transferId
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.accepted = accepted
        self.errorMessage = errorMessage
    }
}

// MARK: - Outbound Quick Share & APK Install Payloads

public struct QuickShareSendPayload: Codable, Equatable, Sendable {
    public let shareId: String
    public let targetNearbyName: String?
    public let fileNames: [String]
    public let mimeTypes: [String]
    public let totalBytes: Int64
    public let transferIds: [String]

    public init(
        shareId: String = UUID().uuidString,
        targetNearbyName: String? = nil,
        fileNames: [String],
        mimeTypes: [String],
        totalBytes: Int64,
        transferIds: [String]
    ) {
        self.shareId = shareId
        self.targetNearbyName = targetNearbyName
        self.fileNames = fileNames
        self.mimeTypes = mimeTypes
        self.totalBytes = totalBytes
        self.transferIds = transferIds
    }
}

public struct QuickShareStatusPayload: Codable, Equatable, Sendable {
    public let shareId: String
    public let state: String
    public let targetNearbyName: String?
    public let progressFraction: Double
    public let message: String?

    public init(
        shareId: String,
        state: String,
        targetNearbyName: String? = nil,
        progressFraction: Double = 0,
        message: String? = nil
    ) {
        self.shareId = shareId
        self.state = state
        self.targetNearbyName = targetNearbyName
        self.progressFraction = progressFraction
        self.message = message
    }
}

public struct ApkInstallRequestPayload: Codable, Equatable, Sendable {
    public let installId: String
    public let transferId: String
    public let fileName: String
    public let packageName: String?
    public let sha256: String
    public let sizeBytes: Int64
    public let allowDowngrade: Bool

    public init(
        installId: String = UUID().uuidString,
        transferId: String,
        fileName: String,
        packageName: String? = nil,
        sha256: String,
        sizeBytes: Int64,
        allowDowngrade: Bool = false
    ) {
        self.installId = installId
        self.transferId = transferId
        self.fileName = fileName
        self.packageName = packageName
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.allowDowngrade = allowDowngrade
    }
}

public struct ApkInstallStatusPayload: Codable, Equatable, Sendable {
    public let installId: String
    public let packageName: String?
    public let state: String
    public let errorMessage: String?

    public init(
        installId: String,
        packageName: String? = nil,
        state: String,
        errorMessage: String? = nil
    ) {
        self.installId = installId
        self.packageName = packageName
        self.state = state
        self.errorMessage = errorMessage
    }
}

// MARK: - Universal Control & Extended Display Payloads

public enum DisplayArrangementEdge: String, Codable, CaseIterable, Sendable {
    case left
    case right
    case top
    case bottom
}

public struct UcEdgeEnterPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let edge: DisplayArrangementEdge
    public let normPosition: Double
    public let sourcePlatform: String
    public let targetDeviceId: String
    public let cursorSpeedScale: Double

    public init(
        sessionId: String,
        edge: DisplayArrangementEdge,
        normPosition: Double,
        sourcePlatform: String,
        targetDeviceId: String,
        cursorSpeedScale: Double = 1.0
    ) {
        self.sessionId = sessionId
        self.edge = edge
        self.normPosition = normPosition
        self.sourcePlatform = sourcePlatform
        self.targetDeviceId = targetDeviceId
        self.cursorSpeedScale = cursorSpeedScale
    }
}

public struct UcInputPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let seq: UInt32
    public let eventKind: String
    public let dx: Double
    public let dy: Double
    public let button: Int?
    public let keyCode: Int?
    public let modifiersMask: UInt32
    public let text: String?

    public init(
        sessionId: String,
        seq: UInt32,
        eventKind: String,
        dx: Double = 0,
        dy: Double = 0,
        button: Int? = nil,
        keyCode: Int? = nil,
        modifiersMask: UInt32 = 0,
        text: String? = nil
    ) {
        self.sessionId = sessionId
        self.seq = seq
        self.eventKind = eventKind
        self.dx = dx
        self.dy = dy
        self.button = button
        self.keyCode = keyCode
        self.modifiersMask = modifiersMask
        self.text = text
    }
}

public struct UcEdgeExitPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let edge: DisplayArrangementEdge
    public let normPosition: Double
    public let reason: String?

    public init(
        sessionId: String,
        edge: DisplayArrangementEdge,
        normPosition: Double,
        reason: String? = nil
    ) {
        self.sessionId = sessionId
        self.edge = edge
        self.normPosition = normPosition
        self.reason = reason
    }
}

public struct UcStatePayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let active: Bool
    public let focusedDeviceId: String
    public let arrangedEdge: DisplayArrangementEdge

    public init(
        sessionId: String,
        active: Bool,
        focusedDeviceId: String,
        arrangedEdge: DisplayArrangementEdge
    ) {
        self.sessionId = sessionId
        self.active = active
        self.focusedDeviceId = focusedDeviceId
        self.arrangedEdge = arrangedEdge
    }
}

public struct ExtDisplayConfigPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let enabled: Bool
    public let width: Int
    public let height: Int
    public let scaleFactor: Double
    public let fps: Int
    public let bitrateBps: Int
    public let streamPort: Int
    public let arrangementEdge: DisplayArrangementEdge
    public let codec: String

    public init(
        sessionId: String,
        enabled: Bool,
        width: Int = 1920,
        height: Int = 1080,
        scaleFactor: Double = 2.0,
        fps: Int = 60,
        bitrateBps: Int = 12_000_000,
        streamPort: Int = Int(DroidLinkPorts.extendedDisplayStreamPort),
        arrangementEdge: DisplayArrangementEdge = .right,
        codec: String = "h264"
    ) {
        self.sessionId = sessionId
        self.enabled = enabled
        self.width = width
        self.height = height
        self.scaleFactor = scaleFactor
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.streamPort = streamPort
        self.arrangementEdge = arrangementEdge
        self.codec = codec
    }
}

public struct ExtDisplayStatusPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let active: Bool
    public let actualWidth: Int
    public let actualHeight: Int
    public let actualFps: Double
    public let bitrateBps: Int
    public let latencyMs: Double
    public let message: String?

    public init(
        sessionId: String,
        active: Bool,
        actualWidth: Int = 0,
        actualHeight: Int = 0,
        actualFps: Double = 0,
        bitrateBps: Int = 0,
        latencyMs: Double = 0,
        message: String? = nil
    ) {
        self.sessionId = sessionId
        self.active = active
        self.actualWidth = actualWidth
        self.actualHeight = actualHeight
        self.actualFps = actualFps
        self.bitrateBps = bitrateBps
        self.latencyMs = latencyMs
        self.message = message
    }
}

public struct ExtDisplayTouchPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let action: String
    public let pointerId: Int
    public let normX: Double
    public let normY: Double
    public let pressure: Double
    public let deltaX: Double
    public let deltaY: Double
    public let scale: Double
    public let tiltX: Double
    public let tiltY: Double
    public let toolType: String

    public init(
        sessionId: String,
        action: String,
        pointerId: Int = 0,
        normX: Double,
        normY: Double,
        pressure: Double = 1.0,
        deltaX: Double = 0,
        deltaY: Double = 0,
        scale: Double = 1.0,
        tiltX: Double = 0,
        tiltY: Double = 0,
        toolType: String = "finger"
    ) {
        self.sessionId = sessionId
        self.action = action
        self.pointerId = pointerId
        self.normX = normX
        self.normY = normY
        self.pressure = pressure
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.scale = scale
        self.tiltX = tiltX
        self.tiltY = tiltY
        self.toolType = toolType
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId, action, pointerId, normX, normY, pressure, deltaX, deltaY, scale, tiltX, tiltY, toolType
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionId = try c.decode(String.self, forKey: .sessionId)
        self.action = try c.decode(String.self, forKey: .action)
        self.pointerId = try c.decodeIfPresent(Int.self, forKey: .pointerId) ?? 0
        self.normX = try c.decode(Double.self, forKey: .normX)
        self.normY = try c.decode(Double.self, forKey: .normY)
        self.pressure = try c.decodeIfPresent(Double.self, forKey: .pressure) ?? 1.0
        self.deltaX = try c.decodeIfPresent(Double.self, forKey: .deltaX) ?? 0
        self.deltaY = try c.decodeIfPresent(Double.self, forKey: .deltaY) ?? 0
        self.scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1.0
        self.tiltX = try c.decodeIfPresent(Double.self, forKey: .tiltX) ?? 0
        self.tiltY = try c.decodeIfPresent(Double.self, forKey: .tiltY) ?? 0
        self.toolType = try c.decodeIfPresent(String.self, forKey: .toolType) ?? "finger"
    }
}

// MARK: - BLE Instant Hotspot, Document Scanner & PDF Markup Payloads

public struct HotspotRequestPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let action: String
    public let prefer5Ghz: Bool
    public let bleEphemeralTokenHex: String?

    public init(
        requestId: String = UUID().uuidString,
        action: String,
        prefer5Ghz: Bool = true,
        bleEphemeralTokenHex: String? = nil
    ) {
        self.requestId = requestId
        self.action = action
        self.prefer5Ghz = prefer5Ghz
        self.bleEphemeralTokenHex = bleEphemeralTokenHex
    }
}

public struct HotspotStatusPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let enabled: Bool
    public let ssid: String?
    public let passphrase: String?
    public let band: String?
    public let batteryPercent: Int?
    public let cellularSignalBars: Int?
    public let requiresUserPrompt: Bool
    public let errorMessage: String?

    public init(
        requestId: String,
        enabled: Bool,
        ssid: String? = nil,
        passphrase: String? = nil,
        band: String? = nil,
        batteryPercent: Int? = nil,
        cellularSignalBars: Int? = nil,
        requiresUserPrompt: Bool = false,
        errorMessage: String? = nil
    ) {
        self.requestId = requestId
        self.enabled = enabled
        self.ssid = ssid
        self.passphrase = passphrase
        self.band = band
        self.batteryPercent = batteryPercent
        self.cellularSignalBars = cellularSignalBars
        self.requiresUserPrompt = requiresUserPrompt
        self.errorMessage = errorMessage
    }
}

public struct DocScanRequestPayload: Codable, Equatable, Sendable {
    public let scanId: String
    public let outputFormat: String
    public let autoCrop: Bool
    public let enhanceContrast: Bool
    public let runOcr: Bool
    public let maxPages: Int

    public init(
        scanId: String = UUID().uuidString,
        outputFormat: String = "pdf",
        autoCrop: Bool = true,
        enhanceContrast: Bool = true,
        runOcr: Bool = true,
        maxPages: Int = 20
    ) {
        self.scanId = scanId
        self.outputFormat = outputFormat
        self.autoCrop = autoCrop
        self.enhanceContrast = enhanceContrast
        self.runOcr = runOcr
        self.maxPages = maxPages
    }
}

public struct DocScanResultPayload: Codable, Equatable, Sendable {
    public let scanId: String
    public let pageCount: Int
    public let fileName: String
    public let mimeType: String
    public let sizeBytes: Int64
    public let sha256: String
    public let transferId: String?
    public let extractedText: String?
    public let success: Bool
    public let errorMessage: String?

    public init(
        scanId: String,
        pageCount: Int,
        fileName: String,
        mimeType: String = "application/pdf",
        sizeBytes: Int64,
        sha256: String,
        transferId: String? = nil,
        extractedText: String? = nil,
        success: Bool = true,
        errorMessage: String? = nil
    ) {
        self.scanId = scanId
        self.pageCount = pageCount
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.transferId = transferId
        self.extractedText = extractedText
        self.success = success
        self.errorMessage = errorMessage
    }
}

public struct PdfMarkupAnnotationItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { annotationId }
    public let annotationId: String
    public let kind: String
    public let colorHex: String
    public let strokeWidth: Double
    public let normPoints: [Double]
    public let text: String?
    public let updatedAtMs: Int64
    public let isDeleted: Bool

    public init(
        annotationId: String = UUID().uuidString,
        kind: String,
        colorHex: String = "#FFCC00",
        strokeWidth: Double = 2.0,
        normPoints: [Double] = [],
        text: String? = nil,
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        isDeleted: Bool = false
    ) {
        self.annotationId = annotationId
        self.kind = kind
        self.colorHex = colorHex
        self.strokeWidth = strokeWidth
        self.normPoints = normPoints
        self.text = text
        self.updatedAtMs = updatedAtMs
        self.isDeleted = isDeleted
    }
}

public struct PdfMarkupSyncPayload: Codable, Equatable, Sendable {
    public let documentId: String
    public let fileSha256: String
    public let pageIndex: Int
    public let annotations: [PdfMarkupAnnotationItem]

    public init(
        documentId: String,
        fileSha256: String,
        pageIndex: Int,
        annotations: [PdfMarkupAnnotationItem]
    ) {
        self.documentId = documentId
        self.fileSha256 = fileSha256
        self.pageIndex = pageIndex
        self.annotations = annotations
    }
}

// MARK: - Biometric sudo/SSH Challenge-Response & Single-App Mirror Payloads

public struct BioAuthChallengePayload: Codable, Equatable, Sendable {
    public let challengeId: String
    public let kind: String
    public let promptTitle: String
    public let commandSummary: String
    public let hostName: String
    public let userName: String
    public let nonceBase64URL: String
    public let expiresAtMs: Int64

    public init(
        challengeId: String = UUID().uuidString,
        kind: String,
        promptTitle: String,
        commandSummary: String,
        hostName: String,
        userName: String,
        nonceBase64URL: String,
        expiresAtMs: Int64
    ) {
        self.challengeId = challengeId
        self.kind = kind
        self.promptTitle = promptTitle
        self.commandSummary = commandSummary
        self.hostName = hostName
        self.userName = userName
        self.nonceBase64URL = nonceBase64URL
        self.expiresAtMs = expiresAtMs
    }
}

public struct BioAuthResponsePayload: Codable, Equatable, Sendable {
    public let challengeId: String
    public let approved: Bool
    public let signatureBase64URL: String?
    public let publicKeyFingerprint: String?
    public let biometricMethod: String
    public let reason: String?

    public init(
        challengeId: String,
        approved: Bool,
        signatureBase64URL: String? = nil,
        publicKeyFingerprint: String? = nil,
        biometricMethod: String = "none",
        reason: String? = nil
    ) {
        self.challengeId = challengeId
        self.approved = approved
        self.signatureBase64URL = signatureBase64URL
        self.publicKeyFingerprint = publicKeyFingerprint
        self.biometricMethod = biometricMethod
        self.reason = reason
    }
}

public struct SingleAppMirrorLaunchPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let packageName: String
    public let activityName: String?
    public let virtualDisplayWidth: Int
    public let virtualDisplayHeight: Int
    public let densityDpi: Int
    public let fps: Int
    public let bitrateBps: Int
    public let streamPort: Int

    public init(
        sessionId: String = UUID().uuidString,
        packageName: String,
        activityName: String? = nil,
        virtualDisplayWidth: Int = 1080,
        virtualDisplayHeight: Int = 2160,
        densityDpi: Int = 420,
        fps: Int = 60,
        bitrateBps: Int = 8_000_000,
        streamPort: Int = Int(DroidLinkPorts.mirrorStreamPort)
    ) {
        self.sessionId = sessionId
        self.packageName = packageName
        self.activityName = activityName
        self.virtualDisplayWidth = virtualDisplayWidth
        self.virtualDisplayHeight = virtualDisplayHeight
        self.densityDpi = densityDpi
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.streamPort = streamPort
    }
}

public struct SingleAppMirrorStatusPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let packageName: String
    public let active: Bool
    public let virtualDisplayId: Int?
    public let width: Int
    public let height: Int
    public let fallbackFullScreen: Bool
    public let errorMessage: String?

    public init(
        sessionId: String,
        packageName: String,
        active: Bool,
        virtualDisplayId: Int? = nil,
        width: Int = 0,
        height: Int = 0,
        fallbackFullScreen: Bool = false,
        errorMessage: String? = nil
    ) {
        self.sessionId = sessionId
        self.packageName = packageName
        self.active = active
        self.virtualDisplayId = virtualDisplayId
        self.width = width
        self.height = height
        self.fallbackFullScreen = fallbackFullScreen
        self.errorMessage = errorMessage
    }
}

// MARK: - On-Device OCR, Live Webcam Controls & Voice Dictation Payloads

public struct OcrRequestPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let sourceKind: String
    public let imageBase64: String?
    public let transferId: String?
    public let languageHints: [String]

    public init(
        requestId: String = UUID().uuidString,
        sourceKind: String,
        imageBase64: String? = nil,
        transferId: String? = nil,
        languageHints: [String] = ["en"]
    ) {
        self.requestId = requestId
        self.sourceKind = sourceKind
        self.imageBase64 = imageBase64
        self.transferId = transferId
        self.languageHints = languageHints
    }
}

public struct OcrTextBlockItem: Codable, Equatable, Sendable {
    public let text: String
    public let confidence: Double
    public let normX: Double
    public let normY: Double
    public let normWidth: Double
    public let normHeight: Double

    public init(
        text: String,
        confidence: Double,
        normX: Double,
        normY: Double,
        normWidth: Double,
        normHeight: Double
    ) {
        self.text = text
        self.confidence = confidence
        self.normX = normX
        self.normY = normY
        self.normWidth = normWidth
        self.normHeight = normHeight
    }
}

public struct OcrResultPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let fullText: String
    public let blocks: [OcrTextBlockItem]
    public let detectedLanguage: String?
    public let engine: String
    public let latencyMs: Int64
    public let errorMessage: String?

    public init(
        requestId: String,
        fullText: String,
        blocks: [OcrTextBlockItem] = [],
        detectedLanguage: String? = nil,
        engine: String = "vision",
        latencyMs: Int64 = 0,
        errorMessage: String? = nil
    ) {
        self.requestId = requestId
        self.fullText = fullText
        self.blocks = blocks
        self.detectedLanguage = detectedLanguage
        self.engine = engine
        self.latencyMs = latencyMs
        self.errorMessage = errorMessage
    }
}

public struct WebcamControlUpdatePayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let cameraFacing: String?
    public let zoomRatio: Double?
    public let exposureBias: Double?
    public let torchEnabled: Bool?
    public let autoFraming: Bool?
    public let portraitBlur: Bool?
    public let studioLight: Bool?
    public let micGainDb: Double?
    public let noiseSuppression: Bool?

    public init(
        sessionId: String,
        cameraFacing: String? = nil,
        zoomRatio: Double? = nil,
        exposureBias: Double? = nil,
        torchEnabled: Bool? = nil,
        autoFraming: Bool? = nil,
        portraitBlur: Bool? = nil,
        studioLight: Bool? = nil,
        micGainDb: Double? = nil,
        noiseSuppression: Bool? = nil
    ) {
        self.sessionId = sessionId
        self.cameraFacing = cameraFacing
        self.zoomRatio = zoomRatio
        self.exposureBias = exposureBias
        self.torchEnabled = torchEnabled
        self.autoFraming = autoFraming
        self.portraitBlur = portraitBlur
        self.studioLight = studioLight
        self.micGainDb = micGainDb
        self.noiseSuppression = noiseSuppression
    }
}

public struct WebcamControlStatePayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let cameraFacing: String
    public let zoomRatio: Double
    public let minZoomRatio: Double
    public let maxZoomRatio: Double
    public let exposureBias: Double
    public let torchEnabled: Bool
    public let autoFraming: Bool
    public let portraitBlur: Bool
    public let studioLight: Bool
    public let micGainDb: Double
    public let noiseSuppression: Bool

    public init(
        sessionId: String,
        cameraFacing: String = "back",
        zoomRatio: Double = 1.0,
        minZoomRatio: Double = 1.0,
        maxZoomRatio: Double = 5.0,
        exposureBias: Double = 0.0,
        torchEnabled: Bool = false,
        autoFraming: Bool = false,
        portraitBlur: Bool = false,
        studioLight: Bool = false,
        micGainDb: Double = 0.0,
        noiseSuppression: Bool = true
    ) {
        self.sessionId = sessionId
        self.cameraFacing = cameraFacing
        self.zoomRatio = zoomRatio
        self.minZoomRatio = minZoomRatio
        self.maxZoomRatio = maxZoomRatio
        self.exposureBias = exposureBias
        self.torchEnabled = torchEnabled
        self.autoFraming = autoFraming
        self.portraitBlur = portraitBlur
        self.studioLight = studioLight
        self.micGainDb = micGainDb
        self.noiseSuppression = noiseSuppression
    }
}

public struct VoiceDictationStartPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let locale: String
    public let autoPunctuate: Bool
    public let insertMode: String

    public init(
        sessionId: String = UUID().uuidString,
        locale: String = "en-US",
        autoPunctuate: Bool = true,
        insertMode: String = "type_active_field"
    ) {
        self.sessionId = sessionId
        self.locale = locale
        self.autoPunctuate = autoPunctuate
        self.insertMode = insertMode
    }
}

public struct VoiceDictationChunkPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let seq: Int
    public let text: String
    public let isFinal: Bool
    public let confidence: Double?
    public let locale: String

    public init(
        sessionId: String,
        seq: Int,
        text: String,
        isFinal: Bool,
        confidence: Double? = nil,
        locale: String = "en-US"
    ) {
        self.sessionId = sessionId
        self.seq = seq
        self.text = text
        self.isFinal = isFinal
        self.confidence = confidence
        self.locale = locale
    }
}

public struct VoiceDictationStopPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let finalText: String?
    public let reason: String?

    public init(sessionId: String, finalText: String? = nil, reason: String? = nil) {
        self.sessionId = sessionId
        self.finalText = finalText
        self.reason = reason
    }
}

// MARK: - Smart OTP Auto-Fill, Browser Tab Handoff, Macro Deck & Privacy Blackout

public struct OtpAutofillRequestPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let domain: String?
    public let appName: String?
    public let maxAgeSeconds: Int

    public init(
        requestId: String = UUID().uuidString,
        domain: String? = nil,
        appName: String? = nil,
        maxAgeSeconds: Int = 120
    ) {
        self.requestId = requestId
        self.domain = domain
        self.appName = appName
        self.maxAgeSeconds = maxAgeSeconds
    }
}

public struct OtpAutofillResultPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let otpId: String
    public let code: String
    public let sender: String
    public let domainHint: String?
    public let autoTyped: Bool
    public let expiresAtMs: Int64
    public let errorMessage: String?

    public init(
        requestId: String,
        otpId: String,
        code: String,
        sender: String,
        domainHint: String? = nil,
        autoTyped: Bool = false,
        expiresAtMs: Int64,
        errorMessage: String? = nil
    ) {
        self.requestId = requestId
        self.otpId = otpId
        self.code = code
        self.sender = sender
        self.domainHint = domainHint
        self.autoTyped = autoTyped
        self.expiresAtMs = expiresAtMs
        self.errorMessage = errorMessage
    }
}

public struct BrowserTabHandoffPayload: Codable, Equatable, Sendable {
    public let handoffId: String
    public let url: String
    public let title: String
    public let browserName: String
    public let scrollFraction: Double?
    public let faviconBase64: String?
    public let sourcePlatform: String
    public let openImmediately: Bool

    public init(
        handoffId: String = UUID().uuidString,
        url: String,
        title: String,
        browserName: String,
        scrollFraction: Double? = nil,
        faviconBase64: String? = nil,
        sourcePlatform: String,
        openImmediately: Bool = true
    ) {
        self.handoffId = handoffId
        self.url = url
        self.title = title
        self.browserName = browserName
        self.scrollFraction = scrollFraction
        self.faviconBase64 = faviconBase64
        self.sourcePlatform = sourcePlatform
        self.openImmediately = openImmediately
    }
}

public struct BrowserTabAckPayload: Codable, Equatable, Sendable {
    public let handoffId: String
    public let opened: Bool
    public let targetBrowser: String?
    public let errorMessage: String?

    public init(
        handoffId: String,
        opened: Bool,
        targetBrowser: String? = nil,
        errorMessage: String? = nil
    ) {
        self.handoffId = handoffId
        self.opened = opened
        self.targetBrowser = targetBrowser
        self.errorMessage = errorMessage
    }
}

public struct MacroDeckButtonItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { buttonId }
    public let buttonId: String
    public let label: String
    public let iconName: String
    public let accentHex: String?
    public let actionKind: String
    public let isToggle: Bool
    public let isActive: Bool
    public let badgeText: String?

    public init(
        buttonId: String,
        label: String,
        iconName: String,
        accentHex: String? = nil,
        actionKind: String,
        isToggle: Bool = false,
        isActive: Bool = false,
        badgeText: String? = nil
    ) {
        self.buttonId = buttonId
        self.label = label
        self.iconName = iconName
        self.accentHex = accentHex
        self.actionKind = actionKind
        self.isToggle = isToggle
        self.isActive = isActive
        self.badgeText = badgeText
    }
}

public struct MacroDeckStatePayload: Codable, Equatable, Sendable {
    public let deckId: String
    public let profileName: String
    public let columns: Int
    public let rows: Int
    public let buttons: [MacroDeckButtonItem]

    public init(
        deckId: String,
        profileName: String,
        columns: Int = 4,
        rows: Int = 3,
        buttons: [MacroDeckButtonItem]
    ) {
        self.deckId = deckId
        self.profileName = profileName
        self.columns = columns
        self.rows = rows
        self.buttons = buttons
    }
}

public struct MacroDeckTriggerPayload: Codable, Equatable, Sendable {
    public let invocationId: String
    public let deckId: String
    public let buttonId: String
    public let pressKind: String
    public let argument: String?

    public init(
        invocationId: String = UUID().uuidString,
        deckId: String,
        buttonId: String,
        pressKind: String = "tap",
        argument: String? = nil
    ) {
        self.invocationId = invocationId
        self.deckId = deckId
        self.buttonId = buttonId
        self.pressKind = pressKind
        self.argument = argument
    }
}

public struct MacroDeckResultPayload: Codable, Equatable, Sendable {
    public let invocationId: String
    public let buttonId: String
    public let success: Bool
    public let isActive: Bool?
    public let feedbackMessage: String?

    public init(
        invocationId: String,
        buttonId: String,
        success: Bool,
        isActive: Bool? = nil,
        feedbackMessage: String? = nil
    ) {
        self.invocationId = invocationId
        self.buttonId = buttonId
        self.success = success
        self.isActive = isActive
        self.feedbackMessage = feedbackMessage
    }
}

public struct PrivacyBlackoutSetPayload: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let dimBrightnessPercent: Int
    public let lockScreenOnExit: Bool
    public let reason: String?

    public init(
        enabled: Bool,
        dimBrightnessPercent: Int = 0,
        lockScreenOnExit: Bool = false,
        reason: String? = nil
    ) {
        self.enabled = enabled
        self.dimBrightnessPercent = dimBrightnessPercent
        self.lockScreenOnExit = lockScreenOnExit
        self.reason = reason
    }
}

public struct PrivacyBlackoutStatusPayload: Codable, Equatable, Sendable {
    public let active: Bool
    public let previousBrightnessPercent: Int?
    public let supported: Bool
    public let message: String?

    public init(
        active: Bool,
        previousBrightnessPercent: Int? = nil,
        supported: Bool = true,
        message: String? = nil
    ) {
        self.active = active
        self.previousBrightnessPercent = previousBrightnessPercent
        self.supported = supported
        self.message = message
    }
}

// MARK: - Call Audio, Automation Triggers, Diagnostics & Eco Power Payloads

public struct CallAudioRoutePayload: Codable, Equatable, Sendable {
    public let callId: String
    public let route: String
    public let hostAudioPort: Int?
    public let sampleRateHz: Int
    public let isActive: Bool

    public init(
        callId: String,
        route: String,
        hostAudioPort: Int? = nil,
        sampleRateHz: Int = 48_000,
        isActive: Bool = true
    ) {
        self.callId = callId
        self.route = route
        self.hostAudioPort = hostAudioPort
        self.sampleRateHz = sampleRateHz
        self.isActive = isActive
    }
}

public struct AutomationTriggerPayload: Codable, Equatable, Sendable {
    public let triggerId: String
    public let ruleId: String
    public let eventKind: String
    public let parameters: [String: String]
    public let triggeredAtMs: Int64

    public init(
        triggerId: String = UUID().uuidString,
        ruleId: String,
        eventKind: String,
        parameters: [String: String] = [:],
        triggeredAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.triggerId = triggerId
        self.ruleId = ruleId
        self.eventKind = eventKind
        self.parameters = parameters
        self.triggeredAtMs = triggeredAtMs
    }
}

public struct AutomationResultPayload: Codable, Equatable, Sendable {
    public let triggerId: String
    public let ruleId: String
    public let executed: Bool
    public let message: String?

    public init(triggerId: String, ruleId: String, executed: Bool, message: String? = nil) {
        self.triggerId = triggerId
        self.ruleId = ruleId
        self.executed = executed
        self.message = message
    }
}

public struct DiagnosticsRequestPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let includeTransportMetrics: Bool
    public let includeRecentLogs: Bool

    public init(
        requestId: String = UUID().uuidString,
        includeTransportMetrics: Bool = true,
        includeRecentLogs: Bool = false
    ) {
        self.requestId = requestId
        self.includeTransportMetrics = includeTransportMetrics
        self.includeRecentLogs = includeRecentLogs
    }
}

public struct DiagnosticsReportPayload: Codable, Equatable, Sendable {
    public let requestId: String
    public let appVersion: String
    public let protocolVersion: Int
    public let platform: String
    public let transportMode: String
    public let rttMs: Double?
    public let packetLossPercent: Double?
    public let throughputMbps: Double?
    public let ecoPowerState: String
    public let ecoPowerProfile: String
    public let bleActive: Bool
    public let pendingOfflineQueueCount: Int
    public let uptimeSeconds: Int64
    public let warnings: [String]
    public let sampledAtMs: Int64

    public init(
        requestId: String,
        appVersion: String = DroidLinkAppMetadata.appVersion,
        protocolVersion: Int = DroidLinkPorts.protocolVersion,
        platform: String,
        transportMode: String,
        rttMs: Double? = nil,
        packetLossPercent: Double? = nil,
        throughputMbps: Double? = nil,
        ecoPowerState: String = "ACTIVE_SESSION",
        ecoPowerProfile: String = "Balanced Auto",
        bleActive: Bool = false,
        pendingOfflineQueueCount: Int = 0,
        uptimeSeconds: Int64 = 0,
        warnings: [String] = [],
        sampledAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.requestId = requestId
        self.appVersion = appVersion
        self.protocolVersion = protocolVersion
        self.platform = platform
        self.transportMode = transportMode
        self.rttMs = rttMs
        self.packetLossPercent = packetLossPercent
        self.throughputMbps = throughputMbps
        self.ecoPowerState = ecoPowerState
        self.ecoPowerProfile = ecoPowerProfile
        self.bleActive = bleActive
        self.pendingOfflineQueueCount = pendingOfflineQueueCount
        self.uptimeSeconds = uptimeSeconds
        self.warnings = warnings
        self.sampledAtMs = sampledAtMs
    }
}

public struct EcoPowerConfigPayload: Codable, Equatable, Sendable {
    public let profile: String
    public let autoSleepEnabled: Bool
    public let lowBatteryThresholdPercent: Int

    public init(
        profile: String = "Balanced Auto",
        autoSleepEnabled: Bool = true,
        lowBatteryThresholdPercent: Int = 15
    ) {
        self.profile = profile
        self.autoSleepEnabled = autoSleepEnabled
        self.lowBatteryThresholdPercent = lowBatteryThresholdPercent
    }
}

public struct EcoPowerStatusPayload: Codable, Equatable, Sendable {
    public let state: String
    public let profile: String
    public let heartbeatIntervalMs: Int
    public let bleScanIntervalMs: Int
    public let reason: String
    public let updatedAtMs: Int64

    public init(
        state: String,
        profile: String,
        heartbeatIntervalMs: Int,
        bleScanIntervalMs: Int,
        reason: String,
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.state = state
        self.profile = profile
        self.heartbeatIntervalMs = heartbeatIntervalMs
        self.bleScanIntervalMs = bleScanIntervalMs
        self.reason = reason
        self.updatedAtMs = updatedAtMs
    }
}

// MARK: - [FEAT-23] Mac Remote Desktop & Headless Mac mini Mode Payloads

public struct MacRemoteDesktopConfigPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let enabled: Bool
    /// Display target mode: `"auto"` | `"primary"` | `"virtual_headless"`.
    public let displayMode: String
    public let width: Int
    public let height: Int
    public let hiDpi: Bool
    public let fps: Int
    public let bitrateBps: Int
    public let streamPort: Int
    public let codec: String
    public let privacyCurtainEnabled: Bool
    public let reverseAudioRequested: Bool

    public init(
        sessionId: String,
        enabled: Bool,
        displayMode: String = "auto",
        width: Int = 1920,
        height: Int = 1080,
        hiDpi: Bool = true,
        fps: Int = 60,
        bitrateBps: Int = 14_000_000,
        streamPort: Int = Int(DroidLinkPorts.macRemoteDesktopStreamPort),
        codec: String = "hevc",
        privacyCurtainEnabled: Bool = false,
        reverseAudioRequested: Bool = false
    ) {
        self.sessionId = sessionId
        self.enabled = enabled
        self.displayMode = displayMode
        self.width = width
        self.height = height
        self.hiDpi = hiDpi
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.streamPort = streamPort
        self.codec = codec
        self.privacyCurtainEnabled = privacyCurtainEnabled
        self.reverseAudioRequested = reverseAudioRequested
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId, enabled, displayMode, width, height, hiDpi, fps, bitrateBps, streamPort, codec, privacyCurtainEnabled, reverseAudioRequested
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.displayMode = try c.decodeIfPresent(String.self, forKey: .displayMode) ?? "auto"
        self.width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 1920
        self.height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 1080
        self.hiDpi = try c.decodeIfPresent(Bool.self, forKey: .hiDpi) ?? true
        self.fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 60
        self.bitrateBps = try c.decodeIfPresent(Int.self, forKey: .bitrateBps) ?? 14_000_000
        self.streamPort = try c.decodeIfPresent(Int.self, forKey: .streamPort) ?? Int(DroidLinkPorts.macRemoteDesktopStreamPort)
        self.codec = try c.decodeIfPresent(String.self, forKey: .codec) ?? "hevc"
        self.privacyCurtainEnabled = try c.decodeIfPresent(Bool.self, forKey: .privacyCurtainEnabled) ?? false
        self.reverseAudioRequested = try c.decodeIfPresent(Bool.self, forKey: .reverseAudioRequested) ?? false
    }
}

public struct MacRemoteDesktopStatusPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let active: Bool
    public let usingVirtualDisplay: Bool
    public let headlessDetected: Bool
    public let physicalDisplayCount: Int
    public let actualWidth: Int
    public let actualHeight: Int
    public let hiDpi: Bool
    public let actualFps: Double
    public let bitrateBps: Int
    public let codec: String
    public let streamPort: Int
    public let privacyCurtainActive: Bool
    public let powerAssertionActive: Bool
    public let unattendedAllowed: Bool
    public let screenRecordingGranted: Bool
    public let accessibilityGranted: Bool
    public let message: String?
    public let fallbackGuidance: String?

    public init(
        sessionId: String,
        active: Bool,
        usingVirtualDisplay: Bool = false,
        headlessDetected: Bool = false,
        physicalDisplayCount: Int = 0,
        actualWidth: Int = 0,
        actualHeight: Int = 0,
        hiDpi: Bool = true,
        actualFps: Double = 0.0,
        bitrateBps: Int = 0,
        codec: String = "hevc",
        streamPort: Int = Int(DroidLinkPorts.macRemoteDesktopStreamPort),
        privacyCurtainActive: Bool = false,
        powerAssertionActive: Bool = false,
        unattendedAllowed: Bool = false,
        screenRecordingGranted: Bool = true,
        accessibilityGranted: Bool = true,
        message: String? = nil,
        fallbackGuidance: String? = nil
    ) {
        self.sessionId = sessionId
        self.active = active
        self.usingVirtualDisplay = usingVirtualDisplay
        self.headlessDetected = headlessDetected
        self.physicalDisplayCount = physicalDisplayCount
        self.actualWidth = actualWidth
        self.actualHeight = actualHeight
        self.hiDpi = hiDpi
        self.actualFps = actualFps
        self.bitrateBps = bitrateBps
        self.codec = codec
        self.streamPort = streamPort
        self.privacyCurtainActive = privacyCurtainActive
        self.powerAssertionActive = powerAssertionActive
        self.unattendedAllowed = unattendedAllowed
        self.screenRecordingGranted = screenRecordingGranted
        self.accessibilityGranted = accessibilityGranted
        self.message = message
        self.fallbackGuidance = fallbackGuidance
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId, active, usingVirtualDisplay, headlessDetected, physicalDisplayCount
        case actualWidth, actualHeight, hiDpi, actualFps, bitrateBps, codec, streamPort
        case privacyCurtainActive, powerAssertionActive, unattendedAllowed
        case screenRecordingGranted, accessibilityGranted, message, fallbackGuidance
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        self.usingVirtualDisplay = try c.decodeIfPresent(Bool.self, forKey: .usingVirtualDisplay) ?? false
        self.headlessDetected = try c.decodeIfPresent(Bool.self, forKey: .headlessDetected) ?? false
        self.physicalDisplayCount = try c.decodeIfPresent(Int.self, forKey: .physicalDisplayCount) ?? 0
        self.actualWidth = try c.decodeIfPresent(Int.self, forKey: .actualWidth) ?? 0
        self.actualHeight = try c.decodeIfPresent(Int.self, forKey: .actualHeight) ?? 0
        self.hiDpi = try c.decodeIfPresent(Bool.self, forKey: .hiDpi) ?? true
        self.actualFps = try c.decodeIfPresent(Double.self, forKey: .actualFps) ?? 0.0
        self.bitrateBps = try c.decodeIfPresent(Int.self, forKey: .bitrateBps) ?? 0
        self.codec = try c.decodeIfPresent(String.self, forKey: .codec) ?? "hevc"
        self.streamPort = try c.decodeIfPresent(Int.self, forKey: .streamPort) ?? Int(DroidLinkPorts.macRemoteDesktopStreamPort)
        self.privacyCurtainActive = try c.decodeIfPresent(Bool.self, forKey: .privacyCurtainActive) ?? false
        self.powerAssertionActive = try c.decodeIfPresent(Bool.self, forKey: .powerAssertionActive) ?? false
        self.unattendedAllowed = try c.decodeIfPresent(Bool.self, forKey: .unattendedAllowed) ?? false
        self.screenRecordingGranted = try c.decodeIfPresent(Bool.self, forKey: .screenRecordingGranted) ?? true
        self.accessibilityGranted = try c.decodeIfPresent(Bool.self, forKey: .accessibilityGranted) ?? true
        self.message = try c.decodeIfPresent(String.self, forKey: .message)
        self.fallbackGuidance = try c.decodeIfPresent(String.self, forKey: .fallbackGuidance)
    }
}

public struct MacRemoteDesktopInputPayload: Codable, Equatable, Sendable {
    public let sessionId: String
    public let seq: Int64
    /// Input event kind: `"move_rel"` | `"touch_abs"` | `"mouse_down"` | `"mouse_up"` | `"click"` | `"scroll"` | `"key"` | `"text"`.
    public let kind: String
    public let dx: Double
    public let dy: Double
    public let normX: Double
    public let normY: Double
    /// Mouse button index: `0` = left, `1` = right, `2` = middle.
    public let button: Int
    public let clickCount: Int
    public let isDown: Bool
    public let macKeyCode: Int?
    /// Modifier bitmask matching `MacKeyModifiers`.
    public let modifiersMask: Int
    public let text: String?

    public init(
        sessionId: String,
        seq: Int64 = 0,
        kind: String,
        dx: Double = 0.0,
        dy: Double = 0.0,
        normX: Double = 0.5,
        normY: Double = 0.5,
        button: Int = 0,
        clickCount: Int = 1,
        isDown: Bool = false,
        macKeyCode: Int? = nil,
        modifiersMask: Int = 0,
        text: String? = nil
    ) {
        self.sessionId = sessionId
        self.seq = seq
        self.kind = kind
        self.dx = dx
        self.dy = dy
        self.normX = normX
        self.normY = normY
        self.button = button
        self.clickCount = clickCount
        self.isDown = isDown
        self.macKeyCode = macKeyCode
        self.modifiersMask = modifiersMask
        self.text = text
    }

    private enum CodingKeys: String, CodingKey {
        case sessionId, seq, kind, dx, dy, normX, normY, button, clickCount, isDown, macKeyCode, modifiersMask, text
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        self.seq = try c.decodeIfPresent(Int64.self, forKey: .seq) ?? 0
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "move_rel"
        self.dx = try c.decodeIfPresent(Double.self, forKey: .dx) ?? 0.0
        self.dy = try c.decodeIfPresent(Double.self, forKey: .dy) ?? 0.0
        self.normX = try c.decodeIfPresent(Double.self, forKey: .normX) ?? 0.5
        self.normY = try c.decodeIfPresent(Double.self, forKey: .normY) ?? 0.5
        self.button = try c.decodeIfPresent(Int.self, forKey: .button) ?? 0
        self.clickCount = try c.decodeIfPresent(Int.self, forKey: .clickCount) ?? 1
        self.isDown = try c.decodeIfPresent(Bool.self, forKey: .isDown) ?? false
        self.macKeyCode = try c.decodeIfPresent(Int.self, forKey: .macKeyCode)
        self.modifiersMask = try c.decodeIfPresent(Int.self, forKey: .modifiersMask) ?? 0
        self.text = try c.decodeIfPresent(String.self, forKey: .text)
    }
}

