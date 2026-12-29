// Built with DroidLink by Vaibhav Tripathi.

import Combine
import CryptoKit
import DroidLinkCore
import Foundation

/// Structured metadata envelope stored inside `OfflineQueueEntry.payloadDataBase64` for notes & browser links.
public struct OfflineQueuedLinkPayload: Codable, Equatable, Sendable {
    public let url: String
    public let title: String
    public let browserName: String

    public init(url: String, title: String, browserName: String = "Safari") {
        self.url = url
        self.title = title
        self.browserName = browserName
    }
}

public struct OfflineQueuedNotePayload: Codable, Equatable, Sendable {
    public let noteId: String
    public let title: String
    public let bodyMarkdown: String

    public init(noteId: String = UUID().uuidString, title: String, bodyMarkdown: String) {
        self.noteId = noteId
        self.title = title
        self.bodyMarkdown = bodyMarkdown
    }
}

/// macOS Offline Queue Coordinator (`[FEAT-19]`).
/// Wraps `DroidLinkCore.OfflineQueueStore` to persist queued files, Quick Notes, and browser links while
/// disconnected and deliver them with SHA-256 verification and exponential retry backoff upon reconnect.
@MainActor
public final class OfflineQueueCoordinator: ObservableObject {
    @Published public private(set) var pendingEntries: [OfflineQueueEntry] = []
    @Published public private(set) var isFlushing: Bool = false
    @Published public private(set) var lastDeliveredCount: Int = 0
    @Published public private(set) var lastStatusMessage: String?

    public let store: OfflineQueueStore

    /// Pluggable delivery handlers wired by `AppState` (and injectable in unit tests).
    public var onDeliverFile: (@MainActor (_ fileURL: URL, _ peerDeviceId: String, _ entry: OfflineQueueEntry) async throws -> String)?
    public var onDeliverLink: (@MainActor (_ link: OfflineQueuedLinkPayload, _ peerDeviceId: String, _ entry: OfflineQueueEntry) async throws -> String)?
    public var onDeliverNote: (@MainActor (_ note: OfflineQueuedNotePayload, _ peerDeviceId: String, _ entry: OfflineQueueEntry) async throws -> String)?
    public var onDeliverClipboard: (@MainActor (_ text: String, _ peerDeviceId: String, _ entry: OfflineQueueEntry) async throws -> String)?

    private let clockMs: @Sendable () -> Int64

    public init(
        storageURL: URL? = nil,
        clockMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        let resolvedURL = storageURL ?? Self.defaultQueueURL()
        self.store = OfflineQueueStore(storageURL: resolvedURL)
        self.clockMs = clockMs
        refreshPendingEntries()
    }

    /// Test-friendly in-memory initializer.
    public init(
        inMemory: Bool,
        clockMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.store = OfflineQueueStore(storageURL: inMemory ? nil : Self.defaultQueueURL())
        self.clockMs = clockMs
        refreshPendingEntries()
    }

    public var pendingCount: Int {
        pendingEntries.count
    }

    public func refreshPendingEntries(forPeer peerDeviceId: String? = nil) {
        pendingEntries = store.orderedEntries(forPeer: peerDeviceId, includeCompleted: false)
    }

    // MARK: - Enqueue Files, Notes & Browser Links While Offline

    @discardableResult
    public func enqueueFile(
        url: URL,
        peerDeviceId: String,
        priority: Int = 60
    ) throws -> OfflineQueueEntry {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let sha = DroidLinkCrypto.sha256Hex(data, uppercase: false)
        let entry = try store.enqueue(
            peerDeviceId: peerDeviceId,
            kind: .fileTransfer,
            priority: priority,
            payloadData: nil,
            localFilePath: url.path,
            payloadSizeBytes: Int64(data.count),
            expectedSha256Hex: sha,
            nowMs: clockMs(),
            idempotencyKey: "file:\(url.path):\(sha)"
        )
        refreshPendingEntries()
        lastStatusMessage = "Queued \(url.lastPathComponent) for delivery on reconnect"
        return entry
    }

    @discardableResult
    public func enqueueBrowserLink(
        url: String,
        title: String,
        browserName: String = "Safari",
        peerDeviceId: String,
        priority: Int = 80
    ) throws -> OfflineQueueEntry {
        let payload = OfflineQueuedLinkPayload(url: url, title: title, browserName: browserName)
        let data = try JSONEncoder().encode(payload)
        let entry = try store.enqueue(
            peerDeviceId: peerDeviceId,
            kind: .command,
            priority: priority,
            payloadData: data,
            nowMs: clockMs(),
            idempotencyKey: "link:\(url)"
        )
        refreshPendingEntries()
        lastStatusMessage = "Queued link “\(title)” for delivery on reconnect"
        return entry
    }

    @discardableResult
    public func enqueueQuickNote(
        noteId: String = UUID().uuidString,
        title: String,
        bodyMarkdown: String,
        peerDeviceId: String,
        priority: Int = 70
    ) throws -> OfflineQueueEntry {
        let payload = OfflineQueuedNotePayload(noteId: noteId, title: title, bodyMarkdown: bodyMarkdown)
        let data = try JSONEncoder().encode(payload)
        let entry = try store.enqueue(
            peerDeviceId: peerDeviceId,
            kind: .noteUpsert,
            priority: priority,
            payloadData: data,
            nowMs: clockMs(),
            idempotencyKey: "note:\(noteId):\(DroidLinkCrypto.sha256Hex(data, uppercase: false))"
        )
        refreshPendingEntries()
        lastStatusMessage = "Queued note “\(title)” for delivery on reconnect"
        return entry
    }

    @discardableResult
    public func enqueueClipboardText(
        _ text: String,
        peerDeviceId: String,
        priority: Int = 55
    ) throws -> OfflineQueueEntry {
        let data = Data(text.utf8)
        let entry = try store.enqueue(
            peerDeviceId: peerDeviceId,
            kind: .clipboardPush,
            priority: priority,
            payloadData: data,
            nowMs: clockMs(),
            idempotencyKey: "clip:\(DroidLinkCrypto.sha256Hex(data, uppercase: false))"
        )
        refreshPendingEntries()
        return entry
    }

    // MARK: - Reconnect Delivery Flush

    /// Drains all ready entries for `peerDeviceId` (or all peers if nil), verifying SHA-256 integrity
    /// before marking each entry `.verified` or applying exponential backoff via `markFailed`.
    @discardableResult
    public func flushQueue(forPeer peerDeviceId: String? = nil) async -> Int {
        guard !isFlushing else { return 0 }
        isFlushing = true
        defer {
            isFlushing = false
            refreshPendingEntries()
        }

        var delivered = 0
        while let entry = store.dequeueNextReady(forPeer: peerDeviceId, nowMs: clockMs()) {
            do {
                let observedSha = try await deliver(entry: entry)
                try store.markVerified(entryId: entry.id, observedSha256Hex: observedSha, nowMs: clockMs())
                delivered += 1
            } catch {
                store.markFailed(entryId: entry.id, errorMessage: error.localizedDescription, nowMs: clockMs())
            }
        }

        lastDeliveredCount = delivered
        if delivered > 0 {
            lastStatusMessage = "Delivered \(delivered) offline queued item\(delivered == 1 ? "" : "s")"
        }
        return delivered
    }

    private func deliver(entry: OfflineQueueEntry) async throws -> String {
        switch entry.kind {
        case .fileTransfer:
            guard let path = entry.localFilePath else {
                throw OfflineQueueError.entryNotFound(entry.id)
            }
            let fileURL = URL(fileURLWithPath: path)
            let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
            guard entry.verifyIntegrity(of: data) else {
                let actual = DroidLinkCrypto.sha256Hex(data, uppercase: false)
                throw OfflineQueueError.checksumMismatch(expected: entry.sha256Hex, actual: actual)
            }
            guard let handler = onDeliverFile else {
                throw NSError(domain: "DroidLink.OfflineQueue", code: 1, userInfo: [NSLocalizedDescriptionKey: "File delivery handler unavailable"])
            }
            return try await handler(fileURL, entry.peerDeviceId, entry)

        case .command:
            guard let data = entry.decodeVerifiedPayloadData(),
                  let link = try? JSONDecoder().decode(OfflineQueuedLinkPayload.self, from: data) else {
                throw OfflineQueueError.invalidSha256Format
            }
            guard let handler = onDeliverLink else {
                throw NSError(domain: "DroidLink.OfflineQueue", code: 2, userInfo: [NSLocalizedDescriptionKey: "Link delivery handler unavailable"])
            }
            return try await handler(link, entry.peerDeviceId, entry)

        case .noteUpsert:
            guard let data = entry.decodeVerifiedPayloadData(),
                  let note = try? JSONDecoder().decode(OfflineQueuedNotePayload.self, from: data) else {
                throw OfflineQueueError.invalidSha256Format
            }
            guard let handler = onDeliverNote else {
                throw NSError(domain: "DroidLink.OfflineQueue", code: 3, userInfo: [NSLocalizedDescriptionKey: "Note delivery handler unavailable"])
            }
            return try await handler(note, entry.peerDeviceId, entry)

        case .clipboardPush:
            guard let data = entry.decodeVerifiedPayloadData(),
                  let text = String(data: data, encoding: .utf8) else {
                throw OfflineQueueError.invalidSha256Format
            }
            guard let handler = onDeliverClipboard else {
                throw NSError(domain: "DroidLink.OfflineQueue", code: 4, userInfo: [NSLocalizedDescriptionKey: "Clipboard delivery handler unavailable"])
            }
            return try await handler(text, entry.peerDeviceId, entry)

        default:
            return entry.sha256Hex
        }
    }

    private static func defaultQueueURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("DroidLink", isDirectory: true)
            .appendingPathComponent("offline-queue-v3.json")
    }
}
