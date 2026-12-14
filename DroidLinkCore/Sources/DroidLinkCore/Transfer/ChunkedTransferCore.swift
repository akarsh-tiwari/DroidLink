// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import Foundation
import Network
import SQLite3

public enum ChunkedTransferStatus: String, Codable, Sendable {
    case queued = "QUEUED"
    case running = "RUNNING"
    case paused = "PAUSED"
    case completed = "COMPLETED"
    case failed = "FAILED"
    case cancelled = "CANCELLED"
}

public enum TransferDirection: String, Codable, Sendable {
    case outbound = "OUTBOUND"
    case inbound = "INBOUND"
}

public struct ChunkSpec: Equatable, Sendable {
    public let index: Int
    public let offsetBytes: Int64
    public let lengthBytes: Int

    public init(index: Int, offsetBytes: Int64, lengthBytes: Int) {
        self.index = index
        self.offsetBytes = offsetBytes
        self.lengthBytes = lengthBytes
    }
}

public struct ChunkTransferPlan: Equatable, Sendable {
    public let useParallelChunking: Bool
    public let chunkSizeBytes: Int
    public let parallelStreams: Int
    public let chunks: [ChunkSpec]

    public init(useParallelChunking: Bool, chunkSizeBytes: Int, parallelStreams: Int, chunks: [ChunkSpec]) {
        self.useParallelChunking = useParallelChunking
        self.chunkSizeBytes = chunkSizeBytes
        self.parallelStreams = parallelStreams
        self.chunks = chunks
    }
}

public enum ChunkTransferPlanner {
    public static let chunkedThresholdBytes: Int64 = 5 * 1024 * 1024
    public static let chunkSize2MB: Int = 2 * 1024 * 1024
    public static let chunkSize4MB: Int = 4 * 1024 * 1024
    public static let minParallelStreams: Int = 4
    public static let maxParallelStreams: Int = 6
    public static let defaultDataPort: UInt16 = DroidLinkPorts.chunkedTransferPort
    public static let frameMagic = Data("DLK2".utf8)
    public static let ackOk: UInt8 = 0x01
    public static let ackChecksumMismatch: UInt8 = 0x02

    public static func plan(forSize totalBytes: Int64, forcedChunkSize: Int? = nil, forcedStreams: Int? = nil) -> ChunkTransferPlan {
        guard totalBytes > 0 else {
            return ChunkTransferPlan(useParallelChunking: false, chunkSizeBytes: chunkSize2MB, parallelStreams: 1, chunks: [])
        }
        let useChunked = totalBytes > chunkedThresholdBytes || forcedChunkSize != nil
        let chunkSize = forcedChunkSize.map { max(256 * 1024, min($0, chunkSize4MB)) }
            ?? (totalBytes > 100 * 1024 * 1024 ? chunkSize4MB : chunkSize2MB)

        var chunks: [ChunkSpec] = []
        var offset: Int64 = 0
        var idx = 0
        while offset < totalBytes {
            let len = Int(min(Int64(chunkSize), totalBytes - offset))
            chunks.append(ChunkSpec(index: idx, offsetBytes: offset, lengthBytes: len))
            offset += Int64(len)
            idx += 1
        }

        let desiredStreams = forcedStreams ?? {
            if !useChunked { return 1 }
            if totalBytes > 250 * 1024 * 1024 { return 6 }
            if totalBytes > 50 * 1024 * 1024 { return 5 }
            return 4
        }()
        let streams = useChunked
            ? min(max(minParallelStreams, min(desiredStreams, maxParallelStreams)), max(1, chunks.count))
            : 1

        return ChunkTransferPlan(
            useParallelChunking: useChunked,
            chunkSizeBytes: chunkSize,
            parallelStreams: streams,
            chunks: chunks
        )
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256FileHex(url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 128 * 1024)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func computeEtaSeconds(remainingBytes: Int64, speedBytesPerSec: Int64) -> Int64 {
        guard remainingBytes > 0, speedBytesPerSec > 0 else { return 0 }
        return (remainingBytes + speedBytesPerSec - 1) / speedBytesPerSec
    }

    public static func encodeChunkFrame(transferId: String, spec: ChunkSpec, sha256Hex: String, payload: Data) -> Data {
        let idData = Data(transferId.utf8)
        let shaData = Data(sha256Hex.utf8)
        var frame = Data(capacity: 24 + idData.count + shaData.count + payload.count)
        frame.append(frameMagic)
        var idLen = UInt16(idData.count).bigEndian
        withUnsafeBytes(of: &idLen) { frame.append(contentsOf: $0) }
        frame.append(idData)
        var idxBE = Int32(spec.index).bigEndian
        withUnsafeBytes(of: &idxBE) { frame.append(contentsOf: $0) }
        var offBE = spec.offsetBytes.bigEndian
        withUnsafeBytes(of: &offBE) { frame.append(contentsOf: $0) }
        var lenBE = Int32(spec.lengthBytes).bigEndian
        withUnsafeBytes(of: &lenBE) { frame.append(contentsOf: $0) }
        var shaLen = UInt16(shaData.count).bigEndian
        withUnsafeBytes(of: &shaLen) { frame.append(contentsOf: $0) }
        frame.append(shaData)
        frame.append(payload)
        return frame
    }

    /// Safely resolves a destination path under `baseDirectory`, supporting `YYYY/MM` subfolders while blocking `..` traversal.
    public static func resolveDestinationURL(baseDirectory: URL, fileName: String, relativePath: String?) -> URL {
        let cleanFile = DroidLinkValidation.sanitizeFileName(fileName)
        guard let relativePath, !relativePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return baseDirectory.appendingPathComponent(cleanFile)
        }
        let parts = relativePath
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        guard !parts.isEmpty else {
            return baseDirectory.appendingPathComponent(cleanFile)
        }
        var current = baseDirectory
        for segment in parts.dropLast() {
            current.appendPathComponent(DroidLinkValidation.sanitizeFileName(segment), isDirectory: true)
        }
        let leaf = DroidLinkValidation.sanitizeFileName(parts.last ?? cleanFile)
        let resolved = current.appendingPathComponent(leaf).standardizedFileURL
        let baseStd = baseDirectory.standardizedFileURL.path
        if resolved.path.hasPrefix(baseStd + "/") {
            return resolved
        }
        return baseDirectory.appendingPathComponent(cleanFile)
    }
}

public struct TransferHistoryRecord: Identifiable, Equatable, Codable, Sendable {
    public var id: String { transferId }
    public let transferId: String
    public var fileName: String
    public var mimeType: String
    public var direction: String
    public var peerDeviceId: String
    public var peerName: String
    public var localPath: String
    public var totalBytes: Int64
    public var bytesTransferred: Int64
    public var chunkSizeBytes: Int
    public var totalChunks: Int
    public var verifiedChunks: Int
    public var parallelStreams: Int
    public var fileSha256: String
    public var status: ChunkedTransferStatus
    public var speedBytesPerSec: Int64
    public var etaSeconds: Int64
    public var errorMessage: String?
    public var createdAtMs: Int64
    public var updatedAtMs: Int64

    public var progressFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(bytesTransferred) / Double(totalBytes)))
    }

    public init(
        transferId: String,
        fileName: String,
        mimeType: String,
        direction: String,
        peerDeviceId: String,
        peerName: String,
        localPath: String,
        totalBytes: Int64,
        bytesTransferred: Int64,
        chunkSizeBytes: Int,
        totalChunks: Int,
        verifiedChunks: Int,
        parallelStreams: Int,
        fileSha256: String,
        status: ChunkedTransferStatus,
        speedBytesPerSec: Int64 = 0,
        etaSeconds: Int64 = 0,
        errorMessage: String? = nil,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.transferId = transferId
        self.fileName = fileName
        self.mimeType = mimeType
        self.direction = direction
        self.peerDeviceId = peerDeviceId
        self.peerName = peerName
        self.localPath = localPath
        self.totalBytes = totalBytes
        self.bytesTransferred = bytesTransferred
        self.chunkSizeBytes = chunkSizeBytes
        self.totalChunks = totalChunks
        self.verifiedChunks = verifiedChunks
        self.parallelStreams = parallelStreams
        self.fileSha256 = fileSha256
        self.status = status
        self.speedBytesPerSec = speedBytesPerSec
        self.etaSeconds = etaSeconds
        self.errorMessage = errorMessage
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs
    }

    public init(
        transferId: String,
        fileName: String,
        mimeType: String,
        direction: TransferDirection,
        peerDeviceId: String,
        peerName: String,
        localPath: String,
        totalBytes: Int64,
        bytesTransferred: Int64,
        chunkSizeBytes: Int,
        totalChunks: Int,
        verifiedChunks: Int,
        parallelStreams: Int,
        fileSha256: String,
        status: ChunkedTransferStatus,
        speedBytesPerSec: Int64 = 0,
        etaSeconds: Int64 = 0,
        errorMessage: String? = nil,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.init(
            transferId: transferId,
            fileName: fileName,
            mimeType: mimeType,
            direction: direction.rawValue,
            peerDeviceId: peerDeviceId,
            peerName: peerName,
            localPath: localPath,
            totalBytes: totalBytes,
            bytesTransferred: bytesTransferred,
            chunkSizeBytes: chunkSizeBytes,
            totalChunks: totalChunks,
            verifiedChunks: verifiedChunks,
            parallelStreams: parallelStreams,
            fileSha256: fileSha256,
            status: status,
            speedBytesPerSec: speedBytesPerSec,
            etaSeconds: etaSeconds,
            errorMessage: errorMessage,
            createdAtMs: createdAtMs,
            updatedAtMs: updatedAtMs
        )
    }
}

public struct VerifiedChunkRecord: Equatable, Sendable {
    public let transferId: String
    public let chunkIndex: Int
    public let offsetBytes: Int64
    public let lengthBytes: Int
    public let sha256Hex: String
    public let verified: Bool

    public init(
        transferId: String,
        chunkIndex: Int,
        offsetBytes: Int64,
        lengthBytes: Int,
        sha256Hex: String,
        verified: Bool
    ) {
        self.transferId = transferId
        self.chunkIndex = chunkIndex
        self.offsetBytes = offsetBytes
        self.lengthBytes = lengthBytes
        self.sha256Hex = sha256Hex
        self.verified = verified
    }
}

public typealias TransferChunkRecord = VerifiedChunkRecord

/// Cross-platform SQLite3 transfer history and per-chunk SHA-256 verification store.
public final class TransferHistoryStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()
    private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(databasePath: String? = nil) {
        let path = databasePath ?? Self.defaultDatabaseURL().path
        openDatabase(at: path)
        createSchema()
    }

    deinit {
        lock.lock()
        if let db { sqlite3_close(db) }
        db = nil
        lock.unlock()
    }

    public static func defaultDatabaseURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("DroidLink", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("transfer_history.sqlite")
    }

    private func openDatabase(at path: String) {
        if path != ":memory:" {
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        var ptr: OpaquePointer?
        if sqlite3_open_v2(path, &ptr, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK {
            self.db = ptr
            exec("PRAGMA foreign_keys = ON;")
            exec("PRAGMA journal_mode = WAL;")
        }
    }

    private func createSchema() {
        exec("""
        CREATE TABLE IF NOT EXISTS transfer_records (
            transfer_id TEXT PRIMARY KEY,
            file_name TEXT NOT NULL,
            mime_type TEXT NOT NULL,
            direction TEXT NOT NULL,
            peer_device_id TEXT NOT NULL,
            peer_name TEXT NOT NULL,
            local_path TEXT NOT NULL,
            total_bytes INTEGER NOT NULL,
            bytes_transferred INTEGER NOT NULL,
            chunk_size_bytes INTEGER NOT NULL,
            total_chunks INTEGER NOT NULL,
            verified_chunks INTEGER NOT NULL,
            parallel_streams INTEGER NOT NULL,
            file_sha256 TEXT NOT NULL,
            status TEXT NOT NULL,
            speed_bps INTEGER NOT NULL,
            eta_seconds INTEGER NOT NULL,
            error_message TEXT,
            created_at_ms INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL
        );
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS transfer_chunks (
            transfer_id TEXT NOT NULL,
            chunk_index INTEGER NOT NULL,
            offset_bytes INTEGER NOT NULL,
            length_bytes INTEGER NOT NULL,
            sha256_hex TEXT NOT NULL,
            verified INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL,
            PRIMARY KEY (transfer_id, chunk_index),
            FOREIGN KEY (transfer_id) REFERENCES transfer_records(transfer_id) ON DELETE CASCADE
        );
        """)
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    public func upsertRecord(_ record: TransferHistoryRecord) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let sql = """
        INSERT OR REPLACE INTO transfer_records (
            transfer_id, file_name, mime_type, direction, peer_device_id, peer_name,
            local_path, total_bytes, bytes_transferred, chunk_size_bytes, total_chunks,
            verified_chunks, parallel_streams, file_sha256, status, speed_bps,
            eta_seconds, error_message, created_at_ms, updated_at_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, record.transferId, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, record.fileName, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, record.mimeType, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, record.direction, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 5, record.peerDeviceId, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 6, record.peerName, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 7, record.localPath, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(stmt, 8, record.totalBytes)
        sqlite3_bind_int64(stmt, 9, record.bytesTransferred)
        sqlite3_bind_int(stmt, 10, Int32(record.chunkSizeBytes))
        sqlite3_bind_int(stmt, 11, Int32(record.totalChunks))
        sqlite3_bind_int(stmt, 12, Int32(record.verifiedChunks))
        sqlite3_bind_int(stmt, 13, Int32(record.parallelStreams))
        sqlite3_bind_text(stmt, 14, record.fileSha256, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 15, record.status.rawValue, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(stmt, 16, record.speedBytesPerSec)
        sqlite3_bind_int64(stmt, 17, record.etaSeconds)
        if let err = record.errorMessage {
            sqlite3_bind_text(stmt, 18, err, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 18)
        }
        sqlite3_bind_int64(stmt, 19, record.createdAtMs)
        sqlite3_bind_int64(stmt, 20, record.updatedAtMs)
        sqlite3_step(stmt)
    }

    public func upsertChunk(_ chunk: VerifiedChunkRecord) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let sql = """
        INSERT OR REPLACE INTO transfer_chunks (
            transfer_id, chunk_index, offset_bytes, length_bytes, sha256_hex, verified, updated_at_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            sqlite3_bind_text(stmt, 1, chunk.transferId, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int(stmt, 2, Int32(chunk.chunkIndex))
            sqlite3_bind_int64(stmt, 3, chunk.offsetBytes)
            sqlite3_bind_int(stmt, 4, Int32(chunk.lengthBytes))
            sqlite3_bind_text(stmt, 5, chunk.sha256Hex, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int(stmt, 6, chunk.verified ? 1 : 0)
            sqlite3_bind_int64(stmt, 7, nowMs)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
    }

    public func markChunkVerified(
        transferId: String,
        chunkIndex: Int,
        offsetBytes: Int64,
        lengthBytes: Int,
        sha256Hex: String
    ) -> Int64 {
        upsertChunk(
            VerifiedChunkRecord(
                transferId: transferId,
                chunkIndex: chunkIndex,
                offsetBytes: offsetBytes,
                lengthBytes: lengthBytes,
                sha256Hex: sha256Hex,
                verified: true
            )
        )
        return verifiedBytesTotal(for: transferId)
    }

    public func verifiedBytesTotal(for transferId: String) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return 0 }
        var sumStmt: OpaquePointer?
        var total: Int64 = 0
        let sql = "SELECT COALESCE(SUM(length_bytes), 0) FROM transfer_chunks WHERE transfer_id = ? AND verified = 1;"
        if sqlite3_prepare_v2(db, sql, -1, &sumStmt, nil) == SQLITE_OK, let sumStmt {
            sqlite3_bind_text(sumStmt, 1, transferId, -1, SQLITE_TRANSIENT)
            if sqlite3_step(sumStmt) == SQLITE_ROW {
                total = sqlite3_column_int64(sumStmt, 0)
            }
            sqlite3_finalize(sumStmt)
        }
        return total
    }

    public func verifiedChunkIndices(for transferId: String) -> Set<Int> {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        var result: Set<Int> = []
        var stmt: OpaquePointer?
        let sql = "SELECT chunk_index FROM transfer_chunks WHERE transfer_id = ? AND verified = 1 ORDER BY chunk_index ASC;"
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            sqlite3_bind_text(stmt, 1, transferId, -1, SQLITE_TRANSIENT)
            while sqlite3_step(stmt) == SQLITE_ROW {
                result.insert(Int(sqlite3_column_int(stmt, 0)))
            }
            sqlite3_finalize(stmt)
        }
        return result
    }

    public func record(byId transferId: String) -> TransferHistoryRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }
        var stmt: OpaquePointer?
        let sql = "SELECT * FROM transfer_records WHERE transfer_id = ? LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, transferId, -1, SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_ROW ? decodeRow(stmt) : nil
    }

    public func search(query: String = "") -> [TransferHistoryRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sql: String
        if trimmed.isEmpty {
            sql = "SELECT * FROM transfer_records ORDER BY updated_at_ms DESC;"
        } else {
            sql = """
            SELECT * FROM transfer_records
            WHERE file_name LIKE ? OR peer_name LIKE ? OR status LIKE ?
            ORDER BY updated_at_ms DESC;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        if !trimmed.isEmpty {
            let pattern = "%\(trimmed)%"
            sqlite3_bind_text(stmt, 1, pattern, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, pattern, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, pattern, -1, SQLITE_TRANSIENT)
        }

        var rows: [TransferHistoryRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(decodeRow(stmt))
        }
        return rows
    }

    public func deleteRecord(transferId: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM transfer_records WHERE transfer_id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            sqlite3_bind_text(stmt, 1, transferId, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
    }

    private func decodeRow(_ stmt: OpaquePointer) -> TransferHistoryRecord {
        func colStr(_ idx: Int32) -> String {
            guard let ptr = sqlite3_column_text(stmt, idx) else { return "" }
            return String(cString: ptr)
        }
        let err: String? = sqlite3_column_type(stmt, 17) == SQLITE_NULL ? nil : colStr(17)
        return TransferHistoryRecord(
            transferId: colStr(0),
            fileName: colStr(1),
            mimeType: colStr(2),
            direction: colStr(3),
            peerDeviceId: colStr(4),
            peerName: colStr(5),
            localPath: colStr(6),
            totalBytes: sqlite3_column_int64(stmt, 7),
            bytesTransferred: sqlite3_column_int64(stmt, 8),
            chunkSizeBytes: Int(sqlite3_column_int(stmt, 9)),
            totalChunks: Int(sqlite3_column_int(stmt, 10)),
            verifiedChunks: Int(sqlite3_column_int(stmt, 11)),
            parallelStreams: Int(sqlite3_column_int(stmt, 12)),
            fileSha256: colStr(13),
            status: ChunkedTransferStatus(rawValue: colStr(14)) ?? .paused,
            speedBytesPerSec: sqlite3_column_int64(stmt, 15),
            etaSeconds: sqlite3_column_int64(stmt, 16),
            errorMessage: err,
            createdAtMs: sqlite3_column_int64(stmt, 18),
            updatedAtMs: sqlite3_column_int64(stmt, 19)
        )
    }
}
