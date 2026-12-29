// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import Foundation

public enum DeltaSyncError: Error, Equatable, Sendable {
    case invalidBlockSize(Int)
    case baseChecksumMismatch(expected: String, actual: String)
    case targetChecksumMismatch(expected: String, actual: String)
    case invalidCopyRange(offset: Int64, length: Int, baseLength: Int)
    case invalidBase64Literal
}

/// Rolling weak checksum + strong SHA-256 block descriptor (`FEAT-21`).
public struct DeltaBlockSignature: Equatable, Codable, Sendable {
    public let blockIndex: Int
    public let offsetBytes: Int64
    public let lengthBytes: Int
    public let weakRollingHash: UInt32
    public let strongSha256Hex: String

    public init(
        blockIndex: Int,
        offsetBytes: Int64,
        lengthBytes: Int,
        weakRollingHash: UInt32,
        strongSha256Hex: String
    ) {
        self.blockIndex = blockIndex
        self.offsetBytes = offsetBytes
        self.lengthBytes = lengthBytes
        self.weakRollingHash = weakRollingHash
        self.strongSha256Hex = strongSha256Hex
    }
}

/// Complete file block signature manifest exchanged before computing a delta patch.
public struct DeltaFileSignature: Equatable, Codable, Sendable {
    public let relativePath: String
    public let blockSizeBytes: Int
    public let totalBytes: Int64
    public let fileSha256Hex: String
    public let modifiedMs: Int64
    public let revisionId: String
    public let blocks: [DeltaBlockSignature]

    public init(
        relativePath: String,
        blockSizeBytes: Int,
        totalBytes: Int64,
        fileSha256Hex: String,
        modifiedMs: Int64,
        revisionId: String,
        blocks: [DeltaBlockSignature]
    ) {
        self.relativePath = relativePath
        self.blockSizeBytes = blockSizeBytes
        self.totalBytes = totalBytes
        self.fileSha256Hex = fileSha256Hex
        self.modifiedMs = modifiedMs
        self.revisionId = revisionId
        self.blocks = blocks
    }

    public func toWirePayload(syncRootId: String) -> DeltaSigPayload {
        DeltaSigPayload(
            syncRootId: syncRootId,
            relativePath: relativePath,
            blockSizeBytes: blockSizeBytes,
            totalBytes: totalBytes,
            fileSha256: fileSha256Hex,
            modifiedMs: modifiedMs,
            revisionId: revisionId,
            blocks: blocks.map {
                DeltaBlockSigWireItem(
                    blockIndex: $0.blockIndex,
                    offsetBytes: $0.offsetBytes,
                    lengthBytes: $0.lengthBytes,
                    weakRollingHash: $0.weakRollingHash,
                    strongSha256: $0.strongSha256Hex
                )
            }
        )
    }

    public static func fromWirePayload(_ payload: DeltaSigPayload) -> DeltaFileSignature {
        DeltaFileSignature(
            relativePath: payload.relativePath,
            blockSizeBytes: payload.blockSizeBytes,
            totalBytes: payload.totalBytes,
            fileSha256Hex: payload.fileSha256,
            modifiedMs: payload.modifiedMs,
            revisionId: payload.revisionId,
            blocks: payload.blocks.map {
                DeltaBlockSignature(
                    blockIndex: $0.blockIndex,
                    offsetBytes: $0.offsetBytes,
                    lengthBytes: $0.lengthBytes,
                    weakRollingHash: $0.weakRollingHash,
                    strongSha256Hex: $0.strongSha256
                )
            }
        )
    }
}

public enum DeltaPatchOp: Equatable, Codable, Sendable {
    case copyBlock(blockIndex: Int, offsetBytes: Int64, lengthBytes: Int)
    case literalData(Data)
}

/// Delta patch describing how to reconstruct a target file from a verified base file.
public struct DeltaPatch: Equatable, Codable, Sendable {
    public let relativePath: String
    public let baseFileSha256Hex: String
    public let targetFileSha256Hex: String
    public let baseRevisionId: String
    public let targetRevisionId: String
    public let blockSizeBytes: Int
    public let targetTotalBytes: Int64
    public let operations: [DeltaPatchOp]
    public let savedBytes: Int64
    public let literalBytes: Int64

    public init(
        relativePath: String,
        baseFileSha256Hex: String,
        targetFileSha256Hex: String,
        baseRevisionId: String,
        targetRevisionId: String,
        blockSizeBytes: Int,
        targetTotalBytes: Int64,
        operations: [DeltaPatchOp],
        savedBytes: Int64,
        literalBytes: Int64
    ) {
        self.relativePath = relativePath
        self.baseFileSha256Hex = baseFileSha256Hex
        self.targetFileSha256Hex = targetFileSha256Hex
        self.baseRevisionId = baseRevisionId
        self.targetRevisionId = targetRevisionId
        self.blockSizeBytes = blockSizeBytes
        self.targetTotalBytes = targetTotalBytes
        self.operations = operations
        self.savedBytes = savedBytes
        self.literalBytes = literalBytes
    }

    public func toWirePayload(syncRootId: String) -> DeltaPatchPayload {
        DeltaPatchPayload(
            syncRootId: syncRootId,
            relativePath: relativePath,
            baseFileSha256: baseFileSha256Hex,
            targetFileSha256: targetFileSha256Hex,
            baseRevisionId: baseRevisionId,
            targetRevisionId: targetRevisionId,
            blockSizeBytes: blockSizeBytes,
            targetTotalBytes: targetTotalBytes,
            operations: operations.map { op in
                switch op {
                case .copyBlock(let idx, let offset, let length):
                    return DeltaPatchWireOp(
                        kind: "copy",
                        blockIndex: idx,
                        offsetBytes: offset,
                        lengthBytes: length,
                        dataBase64: nil
                    )
                case .literalData(let data):
                    return DeltaPatchWireOp(
                        kind: "literal",
                        blockIndex: nil,
                        offsetBytes: nil,
                        lengthBytes: data.count,
                        dataBase64: data.base64EncodedString()
                    )
                }
            },
            savedBytes: savedBytes,
            literalBytes: literalBytes
        )
    }

    public static func fromWirePayload(_ payload: DeltaPatchPayload) throws -> DeltaPatch {
        var ops: [DeltaPatchOp] = []
        ops.reserveCapacity(payload.operations.count)
        for item in payload.operations {
            if item.kind == "copy", let idx = item.blockIndex, let offset = item.offsetBytes {
                ops.append(.copyBlock(blockIndex: idx, offsetBytes: offset, lengthBytes: item.lengthBytes))
            } else if item.kind == "literal", let b64 = item.dataBase64, let data = Data(base64Encoded: b64) {
                ops.append(.literalData(data))
            } else {
                throw DeltaSyncError.invalidBase64Literal
            }
        }
        return DeltaPatch(
            relativePath: payload.relativePath,
            baseFileSha256Hex: payload.baseFileSha256,
            targetFileSha256Hex: payload.targetFileSha256,
            baseRevisionId: payload.baseRevisionId,
            targetRevisionId: payload.targetRevisionId,
            blockSizeBytes: payload.blockSizeBytes,
            targetTotalBytes: payload.targetTotalBytes,
            operations: ops,
            savedBytes: payload.savedBytes,
            literalBytes: payload.literalBytes
        )
    }
}

public enum DeltaSyncResolution: String, Codable, CaseIterable, Sendable {
    case identical
    case fastForwardLocal
    case fastForwardRemote
    case conflict
}

/// 3-way divergence and conflict report produced before applying or pushing a delta patch.
public struct DeltaConflictReport: Equatable, Codable, Sendable {
    public let relativePath: String
    public let commonAncestorSha256: String?
    public let localSha256: String
    public let remoteSha256: String
    public let localModifiedMs: Int64
    public let remoteModifiedMs: Int64
    public let localDeviceId: String
    public let remoteDeviceId: String
    public let resolution: DeltaSyncResolution
    public let conflictCopyPath: String?

    public init(
        relativePath: String,
        commonAncestorSha256: String?,
        localSha256: String,
        remoteSha256: String,
        localModifiedMs: Int64,
        remoteModifiedMs: Int64,
        localDeviceId: String,
        remoteDeviceId: String,
        resolution: DeltaSyncResolution,
        conflictCopyPath: String?
    ) {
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

    public func toWirePayload(syncRootId: String) -> DeltaConflictPayload {
        DeltaConflictPayload(
            syncRootId: syncRootId,
            relativePath: relativePath,
            commonAncestorSha256: commonAncestorSha256,
            localSha256: localSha256,
            remoteSha256: remoteSha256,
            localModifiedMs: localModifiedMs,
            remoteModifiedMs: remoteModifiedMs,
            localDeviceId: localDeviceId,
            remoteDeviceId: remoteDeviceId,
            resolution: resolution.rawValue,
            conflictCopyPath: conflictCopyPath
        )
    }
}

/// Rolling-hash (Adler-32) + SHA-256 block signature, delta diff/patch, and 3-way conflict detection engine (`FEAT-21`).
public enum DeltaSyncEngine {
    public static let minBlockSize: Int = 64
    public static let defaultBlockSize: Int = 4096
    public static let maxBlockSize: Int = 262_144
    private static let adlerMod: Int64 = 65_521

    /// Computes a 32-bit Adler-32 rolling weak checksum over `bytes`.
    public static func rollingHash(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        var a: Int64 = 1
        var b: Int64 = 0
        for byte in bytes {
            a = (a + Int64(byte)) % adlerMod
            b = (b + a) % adlerMod
        }
        return UInt32((b << 16) | a)
    }

    /// Slides an existing Adler-32 rolling checksum forward by one byte in O(1) time.
    public static func rollHash(
        _ previousHash: UInt32,
        removing outByte: UInt8,
        adding inByte: UInt8,
        windowSize: Int
    ) -> UInt32 {
        let aOld = Int64(previousHash & 0xFFFF)
        let bOld = Int64((previousHash >> 16) & 0xFFFF)
        let outVal = Int64(outByte)
        let inVal = Int64(inByte)
        let len = Int64(windowSize)

        var aNew = (aOld - outVal + inVal) % adlerMod
        if aNew < 0 { aNew += adlerMod }

        let removedContribution = (len * outVal) % adlerMod
        var bNew = (bOld - removedContribution + aNew - 1) % adlerMod
        if bNew < 0 { bNew += adlerMod }

        return UInt32((bNew << 16) | aNew)
    }

    /// Splits `data` into fixed-size blocks and computes weak rolling + strong SHA-256 signatures.
    public static func computeSignature(
        data: Data,
        relativePath: String,
        blockSize: Int = defaultBlockSize,
        modifiedMs: Int64 = 0,
        revisionId: String = ""
    ) throws -> DeltaFileSignature {
        guard blockSize >= minBlockSize && blockSize <= maxBlockSize else {
            throw DeltaSyncError.invalidBlockSize(blockSize)
        }
        let bytes = Array(data)
        let fileSha256 = DroidLinkCrypto.sha256Hex(data, uppercase: false)
        var blocks: [DeltaBlockSignature] = []
        var offset = 0
        var blockIndex = 0

        while offset < bytes.count {
            let end = min(bytes.count, offset + blockSize)
            let slice = bytes[offset..<end]
            let weak = rollingHash(slice)
            let strong = DroidLinkCrypto.sha256Hex(Data(slice), uppercase: false)
            blocks.append(
                DeltaBlockSignature(
                    blockIndex: blockIndex,
                    offsetBytes: Int64(offset),
                    lengthBytes: end - offset,
                    weakRollingHash: weak,
                    strongSha256Hex: strong
                )
            )
            offset = end
            blockIndex += 1
        }

        return DeltaFileSignature(
            relativePath: relativePath,
            blockSizeBytes: blockSize,
            totalBytes: Int64(bytes.count),
            fileSha256Hex: fileSha256,
            modifiedMs: modifiedMs,
            revisionId: revisionId,
            blocks: blocks
        )
    }

    /// Computes a compact delta patch from `baseSignature` to `targetData` using O(N) rolling-hash matching.
    public static func computePatch(
        baseSignature: DeltaFileSignature,
        targetData: Data,
        targetRevisionId: String = ""
    ) -> DeltaPatch {
        let blockSize = max(minBlockSize, baseSignature.blockSizeBytes)
        let targetBytes = Array(targetData)
        let targetSha256 = DroidLinkCrypto.sha256Hex(targetData, uppercase: false)

        // Separate full-size blocks from a potential shorter trailing block.
        var fullBuckets: [UInt32: [DeltaBlockSignature]] = [:]
        var tailBlock: DeltaBlockSignature?
        for block in baseSignature.blocks {
            if block.lengthBytes == blockSize {
                fullBuckets[block.weakRollingHash, default: []].append(block)
            } else {
                tailBlock = block
            }
        }

        var ops: [DeltaPatchOp] = []
        var literalBuffer: [UInt8] = []
        var savedBytes: Int64 = 0
        var literalBytes: Int64 = 0

        func flushLiterals() {
            if !literalBuffer.isEmpty {
                literalBytes += Int64(literalBuffer.count)
                ops.append(.literalData(Data(literalBuffer)))
                literalBuffer.removeAll(keepingCapacity: true)
            }
        }

        var pos = 0
        var currentWeakHash: UInt32? = nil

        while pos + blockSize <= targetBytes.count {
            let weak: UInt32
            if let existing = currentWeakHash {
                weak = existing
            } else {
                weak = rollingHash(targetBytes[pos..<(pos + blockSize)])
                currentWeakHash = weak
            }

            var matched: DeltaBlockSignature? = nil
            if let candidates = fullBuckets[weak] {
                let strong = DroidLinkCrypto.sha256Hex(Data(targetBytes[pos..<(pos + blockSize)]), uppercase: false)
                matched = candidates.first(where: { $0.strongSha256Hex == strong })
            }

            if let match = matched {
                flushLiterals()
                ops.append(.copyBlock(blockIndex: match.blockIndex, offsetBytes: match.offsetBytes, lengthBytes: match.lengthBytes))
                savedBytes += Int64(match.lengthBytes)
                pos += blockSize
                currentWeakHash = nil
            } else {
                let outgoing = targetBytes[pos]
                literalBuffer.append(outgoing)
                pos += 1
                if pos + blockSize <= targetBytes.count {
                    let incoming = targetBytes[pos + blockSize - 1]
                    currentWeakHash = rollHash(weak, removing: outgoing, adding: incoming, windowSize: blockSize)
                } else {
                    currentWeakHash = nil
                }
            }
        }

        // Check if remaining bytes match a trailing partial block in the base file.
        if pos < targetBytes.count {
            let remainingSlice = targetBytes[pos..<targetBytes.count]
            if let tail = tailBlock,
               tail.lengthBytes == remainingSlice.count,
               rollingHash(remainingSlice) == tail.weakRollingHash,
               DroidLinkCrypto.sha256Hex(Data(remainingSlice), uppercase: false) == tail.strongSha256Hex {
                flushLiterals()
                ops.append(.copyBlock(blockIndex: tail.blockIndex, offsetBytes: tail.offsetBytes, lengthBytes: tail.lengthBytes))
                savedBytes += Int64(tail.lengthBytes)
            } else {
                literalBuffer.append(contentsOf: remainingSlice)
            }
        }

        flushLiterals()

        return DeltaPatch(
            relativePath: baseSignature.relativePath,
            baseFileSha256Hex: baseSignature.fileSha256Hex,
            targetFileSha256Hex: targetSha256,
            baseRevisionId: baseSignature.revisionId,
            targetRevisionId: targetRevisionId,
            blockSizeBytes: blockSize,
            targetTotalBytes: Int64(targetBytes.count),
            operations: ops,
            savedBytes: savedBytes,
            literalBytes: literalBytes
        )
    }

    /// Reconstructs the target file bytes by applying `patch` to `baseData`, verifying both base and output SHA-256 digests.
    public static func applyPatch(_ patch: DeltaPatch, to baseData: Data) throws -> Data {
        let actualBaseSha = DroidLinkCrypto.sha256Hex(baseData, uppercase: false)
        let expectedBaseSha = DroidLinkCrypto.normalizeFingerprint(patch.baseFileSha256Hex)
        guard DroidLinkCrypto.constantTimeEqual(Data(actualBaseSha.utf8), Data(expectedBaseSha.utf8)) else {
            throw DeltaSyncError.baseChecksumMismatch(expected: expectedBaseSha, actual: actualBaseSha)
        }

        let baseBytes = Array(baseData)
        var output = Data(capacity: Int(max(0, patch.targetTotalBytes)))

        for op in patch.operations {
            switch op {
            case .copyBlock(_, let offsetBytes, let lengthBytes):
                guard offsetBytes >= 0, lengthBytes >= 0 else {
                    throw DeltaSyncError.invalidCopyRange(offset: offsetBytes, length: lengthBytes, baseLength: baseBytes.count)
                }
                let start = Int(offsetBytes)
                let end = start + lengthBytes
                guard end <= baseBytes.count else {
                    throw DeltaSyncError.invalidCopyRange(offset: offsetBytes, length: lengthBytes, baseLength: baseBytes.count)
                }
                output.append(contentsOf: baseBytes[start..<end])

            case .literalData(let data):
                output.append(data)
            }
        }

        let actualTargetSha = DroidLinkCrypto.sha256Hex(output, uppercase: false)
        let expectedTargetSha = DroidLinkCrypto.normalizeFingerprint(patch.targetFileSha256Hex)
        guard DroidLinkCrypto.constantTimeEqual(Data(actualTargetSha.utf8), Data(expectedTargetSha.utf8)) else {
            throw DeltaSyncError.targetChecksumMismatch(expected: expectedTargetSha, actual: actualTargetSha)
        }
        return output
    }

    /// Deterministic 3-way conflict detector comparing local, remote, and optional common-ancestor SHA-256 digests.
    public static func detectConflict(
        relativePath: String,
        commonAncestorSha256: String?,
        localSha256: String,
        remoteSha256: String,
        localModifiedMs: Int64,
        remoteModifiedMs: Int64,
        localDeviceId: String,
        remoteDeviceId: String
    ) -> DeltaConflictReport {
        let normLocal = DroidLinkCrypto.normalizeFingerprint(localSha256)
        let normRemote = DroidLinkCrypto.normalizeFingerprint(remoteSha256)
        let normAncestor = commonAncestorSha256.map { DroidLinkCrypto.normalizeFingerprint($0) }

        if normLocal == normRemote {
            return DeltaConflictReport(
                relativePath: relativePath,
                commonAncestorSha256: normAncestor,
                localSha256: normLocal,
                remoteSha256: normRemote,
                localModifiedMs: localModifiedMs,
                remoteModifiedMs: remoteModifiedMs,
                localDeviceId: localDeviceId,
                remoteDeviceId: remoteDeviceId,
                resolution: .identical,
                conflictCopyPath: nil
            )
        }

        if let normAncestor, normLocal == normAncestor {
            return DeltaConflictReport(
                relativePath: relativePath,
                commonAncestorSha256: normAncestor,
                localSha256: normLocal,
                remoteSha256: normRemote,
                localModifiedMs: localModifiedMs,
                remoteModifiedMs: remoteModifiedMs,
                localDeviceId: localDeviceId,
                remoteDeviceId: remoteDeviceId,
                resolution: .fastForwardLocal,
                conflictCopyPath: nil
            )
        }

        if let normAncestor, normRemote == normAncestor {
            return DeltaConflictReport(
                relativePath: relativePath,
                commonAncestorSha256: normAncestor,
                localSha256: normLocal,
                remoteSha256: normRemote,
                localModifiedMs: localModifiedMs,
                remoteModifiedMs: remoteModifiedMs,
                localDeviceId: localDeviceId,
                remoteDeviceId: remoteDeviceId,
                resolution: .fastForwardRemote,
                conflictCopyPath: nil
            )
        }

        let conflictCopy = buildConflictCopyPath(
            relativePath: relativePath,
            remoteDeviceId: remoteDeviceId,
            remoteModifiedMs: remoteModifiedMs
        )
        return DeltaConflictReport(
            relativePath: relativePath,
            commonAncestorSha256: normAncestor,
            localSha256: normLocal,
            remoteSha256: normRemote,
            localModifiedMs: localModifiedMs,
            remoteModifiedMs: remoteModifiedMs,
            localDeviceId: localDeviceId,
            remoteDeviceId: remoteDeviceId,
            resolution: .conflict,
            conflictCopyPath: conflictCopy
        )
    }

    public static func buildConflictCopyPath(
        relativePath: String,
        remoteDeviceId: String,
        remoteModifiedMs: Int64
    ) -> String {
        let safeDevice = String(
            remoteDeviceId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }.prefix(24)
        )
        let deviceTag = safeDevice.isEmpty ? "peer" : safeDevice
        let normalized = relativePath.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let fileName = components.last, !fileName.isEmpty else {
            return "\(normalized).conflict-\(deviceTag)-\(remoteModifiedMs)"
        }
        let dirPrefix = components.dropLast().joined(separator: "/")
        let suffix = ".conflict-\(deviceTag)-\(remoteModifiedMs)"
        let conflictFileName: String
        if let dotIdx = fileName.lastIndex(of: "."), dotIdx != fileName.startIndex {
            let stem = String(fileName[..<dotIdx])
            let ext = String(fileName[dotIdx...])
            conflictFileName = "\(stem)\(suffix)\(ext)"
        } else {
            conflictFileName = "\(fileName)\(suffix)"
        }
        return dirPrefix.isEmpty ? conflictFileName : "\(dirPrefix)/\(conflictFileName)"
    }
}
