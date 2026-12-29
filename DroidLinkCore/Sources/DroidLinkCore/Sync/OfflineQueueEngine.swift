// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import Foundation

public enum OfflineQueueOperationKind: String, Codable, CaseIterable, Sendable {
    case fileTransfer = "file_transfer"
    case deltaPatch = "delta_patch"
    case clipboardPush = "clipboard_push"
    case noteUpsert = "note_upsert"
    case smsSend = "sms_send"
    case quickShare = "quick_share"
    case command = "command"
}

public enum OfflineQueueEntryStatus: String, Codable, CaseIterable, Sendable {
    case pending = "pending"
    case inFlight = "in_flight"
    case verified = "verified"
    case failed = "failed"
    case deadLetter = "dead_letter"
}

public enum OfflineQueueError: Error, Equatable, Sendable {
    case invalidSha256Format
    case checksumMismatch(expected: String, actual: String)
    case entryNotFound(String)
}

/// Persistent offline queue record with mandatory SHA-256 verification metadata (`FEAT-19`).
public struct OfflineQueueEntry: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let peerDeviceId: String
    public let kind: OfflineQueueOperationKind
    public let priority: Int
    public let sequenceNumber: Int64
    public let payloadDataBase64: String?
    public let localFilePath: String?
    public let payloadSizeBytes: Int64
    public let sha256Hex: String
    public let createdAtMs: Int64
    public var updatedAtMs: Int64
    public var nextRetryAtMs: Int64
    public var attemptCount: Int
    public let maxAttempts: Int
    public var status: OfflineQueueEntryStatus
    public var lastError: String?
    public let idempotencyKey: String

    public init(
        id: String = UUID().uuidString,
        peerDeviceId: String,
        kind: OfflineQueueOperationKind,
        priority: Int = 50,
        sequenceNumber: Int64,
        payloadDataBase64: String? = nil,
        localFilePath: String? = nil,
        payloadSizeBytes: Int64,
        sha256Hex: String,
        createdAtMs: Int64,
        updatedAtMs: Int64? = nil,
        nextRetryAtMs: Int64? = nil,
        attemptCount: Int = 0,
        maxAttempts: Int = 5,
        status: OfflineQueueEntryStatus = .pending,
        lastError: String? = nil,
        idempotencyKey: String? = nil
    ) {
        self.id = id
        self.peerDeviceId = peerDeviceId
        self.kind = kind
        self.priority = priority
        self.sequenceNumber = sequenceNumber
        self.payloadDataBase64 = payloadDataBase64
        self.localFilePath = localFilePath
        self.payloadSizeBytes = payloadSizeBytes
        self.sha256Hex = DroidLinkCrypto.normalizeFingerprint(sha256Hex)
        self.createdAtMs = createdAtMs
        self.updatedAtMs = updatedAtMs ?? createdAtMs
        self.nextRetryAtMs = nextRetryAtMs ?? createdAtMs
        self.attemptCount = attemptCount
        self.maxAttempts = max(1, maxAttempts)
        self.status = status
        self.lastError = lastError
        self.idempotencyKey = idempotencyKey ?? id
    }

    /// Constant-time SHA-256 verification against raw bytes.
    public func verifyIntegrity(of data: Data) -> Bool {
        let computed = DroidLinkCrypto.sha256Hex(data, uppercase: false)
        return DroidLinkCrypto.constantTimeEqual(Data(computed.utf8), Data(sha256Hex.utf8))
    }

    /// Decodes inline `payloadDataBase64` and verifies its SHA-256 checksum.
    public func decodeVerifiedPayloadData() -> Data? {
        guard let b64 = payloadDataBase64,
              let data = Data(base64Encoded: b64),
              verifyIntegrity(of: data) else {
            return nil
        }
        return data
    }
}

private struct PersistedOfflineQueueSnapshot: Codable {
    let schemaVersion: Int
    let nextSequenceNumber: Int64
    let entries: [OfflineQueueEntry]
}

/// Deterministic, persistent offline queue store with priority + FIFO ordering, idempotency deduplication,
/// exponential retry backoff, and mandatory SHA-256 integrity checks (`FEAT-19`).
public final class OfflineQueueStore: @unchecked Sendable {
    private let lock = NSLock()
    private let storageURL: URL?
    private var entriesById: [String: OfflineQueueEntry] = [:]
    private var nextSequenceNumber: Int64 = 1

    public static let baseBackoffMs: Int64 = 1_000
    public static let maxBackoffMs: Int64 = 300_000

    public init(storageURL: URL? = nil) {
        self.storageURL = storageURL
        loadFromDiskLocked()
    }

    /// Enqueues a payload with automatic SHA-256 computation or explicit SHA-256 verification.
    @discardableResult
    public func enqueue(
        id: String = UUID().uuidString,
        peerDeviceId: String,
        kind: OfflineQueueOperationKind,
        priority: Int = 50,
        payloadData: Data? = nil,
        localFilePath: String? = nil,
        payloadSizeBytes: Int64? = nil,
        expectedSha256Hex: String? = nil,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        maxAttempts: Int = 5,
        idempotencyKey: String? = nil
    ) throws -> OfflineQueueEntry {
        let resolvedSha256: String
        let resolvedSize: Int64
        let encodedB64: String?

        if let data = payloadData {
            let computed = DroidLinkCrypto.sha256Hex(data, uppercase: false)
            if let expected = expectedSha256Hex {
                let normalizedExpected = DroidLinkCrypto.normalizeFingerprint(expected)
                guard DroidLinkValidation.isValidSHA256Hex(normalizedExpected) else {
                    throw OfflineQueueError.invalidSha256Format
                }
                guard DroidLinkCrypto.constantTimeEqual(Data(computed.utf8), Data(normalizedExpected.utf8)) else {
                    throw OfflineQueueError.checksumMismatch(expected: normalizedExpected, actual: computed)
                }
            }
            resolvedSha256 = computed
            resolvedSize = Int64(data.count)
            encodedB64 = data.base64EncodedString()
        } else {
            guard let expected = expectedSha256Hex else {
                throw OfflineQueueError.invalidSha256Format
            }
            let normalizedExpected = DroidLinkCrypto.normalizeFingerprint(expected)
            guard DroidLinkValidation.isValidSHA256Hex(normalizedExpected) else {
                throw OfflineQueueError.invalidSha256Format
            }
            resolvedSha256 = normalizedExpected
            resolvedSize = max(0, payloadSizeBytes ?? 0)
            encodedB64 = nil
        }

        lock.lock()
        defer { lock.unlock() }

        let dedupeKey = idempotencyKey ?? id
        if let existing = entriesById.values.first(where: {
            $0.peerDeviceId == peerDeviceId &&
            $0.idempotencyKey == dedupeKey &&
            ($0.status == .pending || $0.status == .inFlight || $0.status == .failed)
        }) {
            return existing
        }

        let seq = nextSequenceNumber
        nextSequenceNumber += 1

        let entry = OfflineQueueEntry(
            id: id,
            peerDeviceId: peerDeviceId,
            kind: kind,
            priority: priority,
            sequenceNumber: seq,
            payloadDataBase64: encodedB64,
            localFilePath: localFilePath,
            payloadSizeBytes: resolvedSize,
            sha256Hex: resolvedSha256,
            createdAtMs: nowMs,
            updatedAtMs: nowMs,
            nextRetryAtMs: nowMs,
            attemptCount: 0,
            maxAttempts: maxAttempts,
            status: .pending,
            lastError: nil,
            idempotencyKey: dedupeKey
        )
        entriesById[entry.id] = entry
        saveToDiskLocked()
        return entry
    }

    /// Deterministic ordering: `priority DESC`, `createdAtMs ASC`, `sequenceNumber ASC`.
    public func orderedEntries(
        forPeer peerDeviceId: String? = nil,
        includeCompleted: Bool = false
    ) -> [OfflineQueueEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entriesById.values
            .filter { entry in
                if let peerDeviceId, entry.peerDeviceId != peerDeviceId { return false }
                if !includeCompleted && (entry.status == .verified || entry.status == .deadLetter) {
                    return false
                }
                return true
            }
            .sorted(by: Self.entryComparator)
    }

    /// Selects and transitions the highest-priority ready entry to `.inFlight`.
    public func dequeueNextReady(
        forPeer peerDeviceId: String? = nil,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> OfflineQueueEntry? {
        lock.lock()
        defer { lock.unlock() }
        let ready = entriesById.values
            .filter { entry in
                if let peerDeviceId, entry.peerDeviceId != peerDeviceId { return false }
                guard entry.status == .pending || entry.status == .failed else { return false }
                return entry.nextRetryAtMs <= nowMs
            }
            .sorted(by: Self.entryComparator)

        guard var selected = ready.first else { return nil }
        selected.status = .inFlight
        selected.updatedAtMs = nowMs
        entriesById[selected.id] = selected
        saveToDiskLocked()
        return selected
    }

    /// Completes an entry ONLY when the peer-acknowledged SHA-256 matches the entry's SHA-256 in constant time.
    @discardableResult
    public func markVerified(
        entryId: String,
        observedSha256Hex: String,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) throws -> OfflineQueueEntry {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entriesById[entryId] else {
            throw OfflineQueueError.entryNotFound(entryId)
        }
        let normalizedObserved = DroidLinkCrypto.normalizeFingerprint(observedSha256Hex)
        guard DroidLinkValidation.isValidSHA256Hex(normalizedObserved) else {
            throw OfflineQueueError.invalidSha256Format
        }
        guard DroidLinkCrypto.constantTimeEqual(Data(entry.sha256Hex.utf8), Data(normalizedObserved.utf8)) else {
            throw OfflineQueueError.checksumMismatch(expected: entry.sha256Hex, actual: normalizedObserved)
        }
        entry.status = .verified
        entry.updatedAtMs = nowMs
        entry.lastError = nil
        entriesById[entryId] = entry
        saveToDiskLocked()
        return entry
    }

    /// Records a delivery failure, increments `attemptCount`, computes deterministic exponential backoff,
    /// and promotes to `.deadLetter` once `maxAttempts` is exhausted.
    @discardableResult
    public func markFailed(
        entryId: String,
        errorMessage: String,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> OfflineQueueEntry? {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entriesById[entryId] else { return nil }
        entry.attemptCount += 1
        entry.updatedAtMs = nowMs
        entry.lastError = errorMessage
        if entry.attemptCount >= entry.maxAttempts {
            entry.status = .deadLetter
            entry.nextRetryAtMs = Int64.max
        } else {
            entry.status = .failed
            let shift = min(16, max(0, entry.attemptCount - 1))
            let backoff = min(Self.maxBackoffMs, Self.baseBackoffMs * (Int64(1) << shift))
            entry.nextRetryAtMs = nowMs + backoff
        }
        entriesById[entryId] = entry
        saveToDiskLocked()
        return entry
    }

    public func entry(byId id: String) -> OfflineQueueEntry? {
        lock.lock()
        defer { lock.unlock() }
        return entriesById[id]
    }

    public func pendingCount(forPeer peerDeviceId: String? = nil) -> Int {
        orderedEntries(forPeer: peerDeviceId, includeCompleted: false).count
    }

    public func pruneVerified(olderThanMs cutoffMs: Int64) {
        lock.lock()
        defer { lock.unlock() }
        entriesById = entriesById.filter { _, entry in
            !(entry.status == .verified && entry.updatedAtMs < cutoffMs)
        }
        saveToDiskLocked()
    }

    private static func entryComparator(_ lhs: OfflineQueueEntry, _ rhs: OfflineQueueEntry) -> Bool {
        if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
        if lhs.createdAtMs != rhs.createdAtMs { return lhs.createdAtMs < rhs.createdAtMs }
        return lhs.sequenceNumber < rhs.sequenceNumber
    }

    private func loadFromDiskLocked() {
        guard let storageURL,
              let data = try? Data(contentsOf: storageURL),
              let snapshot = try? JSONDecoder().decode(PersistedOfflineQueueSnapshot.self, from: data) else {
            return
        }
        self.nextSequenceNumber = max(1, snapshot.nextSequenceNumber)
        self.entriesById = Dictionary(uniqueKeysWithValues: snapshot.entries.map { ($0.id, $0) })
    }

    private func saveToDiskLocked() {
        guard let storageURL else { return }
        let parent = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let snapshot = PersistedOfflineQueueSnapshot(
            schemaVersion: 1,
            nextSequenceNumber: nextSequenceNumber,
            entries: entriesById.values.sorted(by: Self.entryComparator)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }
}
