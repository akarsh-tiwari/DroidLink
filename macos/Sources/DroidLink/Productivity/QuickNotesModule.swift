import Foundation
import SwiftData
import SwiftUI

/// SwiftData persistent model for Shared Quick Notes (#18) on macOS 14+.
@Model
public final class QuickNoteRecord {
    @Attribute(.unique) public var noteId: String
    public var title: String
    public var bodyMarkdown: String
    public var updatedAtMs: Int64
    public var createdAtMs: Int64
    public var isPinned: Bool
    public var isDeleted: Bool
    public var authorDeviceId: String

    public init(
        noteId: String,
        title: String,
        bodyMarkdown: String,
        updatedAtMs: Int64,
        createdAtMs: Int64,
        isPinned: Bool,
        isDeleted: Bool,
        authorDeviceId: String
    ) {
        self.noteId = noteId
        self.title = title
        self.bodyMarkdown = bodyMarkdown
        self.updatedAtMs = updatedAtMs
        self.createdAtMs = createdAtMs
        self.isPinned = isPinned
        self.isDeleted = isDeleted
        self.authorDeviceId = authorDeviceId
    }

    public func toWireItem() -> QuickNoteItem {
        QuickNoteItem(
            noteId: noteId,
            title: title,
            bodyMarkdown: bodyMarkdown,
            updatedAtMs: updatedAtMs,
            createdAtMs: createdAtMs,
            isPinned: isPinned,
            isDeleted: isDeleted,
            authorDeviceId: authorDeviceId
        )
    }

    public func update(from item: QuickNoteItem) {
        self.title = item.title
        self.bodyMarkdown = item.bodyMarkdown
        self.updatedAtMs = item.updatedAtMs
        self.createdAtMs = item.createdAtMs
        self.isPinned = item.isPinned
        self.isDeleted = item.isDeleted
        self.authorDeviceId = item.authorDeviceId
    }
}

/// Pure deterministic Last-Write-Wins conflict resolver shared between live sync and unit tests.
public enum QuickNoteSyncEngine {
    public static func merge(local: QuickNoteItem?, incoming: QuickNoteItem) -> QuickNoteItem {
        guard let local else { return incoming }
        if incoming.updatedAtMs > local.updatedAtMs { return incoming }
        if local.updatedAtMs > incoming.updatedAtMs { return local }
        // Equal timestamp tie-break: tombstone wins; otherwise lexical note/author order.
        if incoming.isDeleted != local.isDeleted {
            return incoming.isDeleted ? incoming : local
        }
        return incoming.authorDeviceId >= local.authorDeviceId ? incoming : local
    }
}

/// Synced Shared Quick Notes / Scratchpad module with SwiftData offline persistence,
/// conflict-safe LWW timestamp sync, Markdown preview, and instant search.
@MainActor
public final class QuickNotesModule: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var notes: [QuickNoteItem] = []
    @Published public var searchQuery: String = ""

    public var filteredNotes: [QuickNoteItem] {
        let active = notes.filter { !$0.isDeleted }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return active }
        return active.filter {
            $0.title.lowercased().contains(q) || $0.bodyMarkdown.lowercased().contains(q)
        }
    }

    public let handledTypes: Set<MessageType> = [
        .notesSyncRequest,
        .notesSyncResponse,
        .noteUpsert,
        .noteDelete
    ]

    private weak var router: DroidLinkTransportRouter?
    private var modelContainer: ModelContainer?
    private var recordsById: [String: QuickNoteItem] = [:]

    public init(router: DroidLinkTransportRouter? = nil, inMemoryOnly: Bool = false) {
        self.router = router
        let config = ModelConfiguration(
            "DroidLinkQuickNotes",
            isStoredInMemoryOnly: inMemoryOnly
        )
        self.modelContainer = try? ModelContainer(for: QuickNoteRecord.self, configurations: config)
        loadAllNotes()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func requestFullSync(deviceId: String? = nil, sinceTimestampMs: Int64? = nil) {
        Task {
            try? await router?.send(
                type: .notesSyncRequest,
                payload: NotesSyncRequestPayload(sinceTimestampMs: sinceTimestampMs),
                toDeviceId: deviceId
            )
        }
    }

    @discardableResult
    public func upsertNote(
        noteId: String? = nil,
        title: String,
        bodyMarkdown: String,
        isPinned: Bool = false,
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> QuickNoteItem {
        let id = noteId ?? UUID().uuidString
        let existing = recordsById[id]
        let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Untitled Note"
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        let item = QuickNoteItem(
            noteId: id,
            title: resolvedTitle,
            bodyMarkdown: bodyMarkdown,
            updatedAtMs: max(updatedAtMs, (existing?.updatedAtMs ?? 0) + 1),
            createdAtMs: existing?.createdAtMs ?? updatedAtMs,
            isPinned: isPinned,
            isDeleted: false,
            authorDeviceId: router?.localDeviceId ?? "mac-local"
        )
        applyMergedItem(item)
        Task {
            try? await router?.send(
                type: .noteUpsert,
                payload: NoteUpsertPayload(note: item),
                toDeviceId: nil
            )
        }
        return item
    }

    public func deleteNote(
        noteId: String,
        deletedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        guard let existing = recordsById[noteId] else { return }
        let ts = max(deletedAtMs, existing.updatedAtMs + 1)
        let tombstone = QuickNoteItem(
            noteId: existing.noteId,
            title: existing.title,
            bodyMarkdown: existing.bodyMarkdown,
            updatedAtMs: ts,
            createdAtMs: existing.createdAtMs,
            isPinned: false,
            isDeleted: true,
            authorDeviceId: router?.localDeviceId ?? "mac-local"
        )
        applyMergedItem(tombstone)
        Task {
            try? await router?.send(
                type: .noteDelete,
                payload: NoteDeletePayload(noteId: noteId, deletedAtMs: ts),
                toDeviceId: nil
            )
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .notesSyncRequest:
            let req = try? envelope.decodePayload(NotesSyncRequestPayload.self)
            let since = req?.sinceTimestampMs
            let outgoing = recordsById.values.filter { item in
                guard let since else { return true }
                return item.updatedAtMs >= since
            }
            try? await router?.send(
                type: .notesSyncResponse,
                payload: NotesSyncResponsePayload(notes: Array(outgoing)),
                toDeviceId: envelope.deviceId
            )

        case .notesSyncResponse:
            guard let resp = try? envelope.decodePayload(NotesSyncResponsePayload.self) else { return }
            for incoming in resp.notes {
                applyMergedItem(incoming)
            }

        case .noteUpsert:
            guard let upsert = try? envelope.decodePayload(NoteUpsertPayload.self) else { return }
            applyMergedItem(upsert.note)

        case .noteDelete:
            guard let del = try? envelope.decodePayload(NoteDeletePayload.self) else { return }
            let existing = recordsById[del.noteId]
            let tombstone = QuickNoteItem(
                noteId: del.noteId,
                title: existing?.title ?? "",
                bodyMarkdown: existing?.bodyMarkdown ?? "",
                updatedAtMs: del.deletedAtMs,
                createdAtMs: existing?.createdAtMs ?? del.deletedAtMs,
                isPinned: false,
                isDeleted: true,
                authorDeviceId: envelope.deviceId
            )
            applyMergedItem(tombstone)

        default:
            break
        }
    }

    private func applyMergedItem(_ incoming: QuickNoteItem) {
        let winner = QuickNoteSyncEngine.merge(local: recordsById[incoming.noteId], incoming: incoming)
        recordsById[winner.noteId] = winner
        persistToSwiftData(winner)
        refreshPublishedNotes()
    }

    private func loadAllNotes() {
        guard let context = modelContainer?.mainContext else { return }
        let descriptor = FetchDescriptor<QuickNoteRecord>()
        if let fetched = try? context.fetch(descriptor) {
            for record in fetched {
                recordsById[record.noteId] = record.toWireItem()
            }
            refreshPublishedNotes()
        }
    }

    private func persistToSwiftData(_ item: QuickNoteItem) {
        guard let context = modelContainer?.mainContext else { return }
        let targetId = item.noteId
        let descriptor = FetchDescriptor<QuickNoteRecord>(
            predicate: #Predicate { $0.noteId == targetId }
        )
        if let existing = try? context.fetch(descriptor).first {
            existing.update(from: item)
        } else {
            context.insert(
                QuickNoteRecord(
                    noteId: item.noteId,
                    title: item.title,
                    bodyMarkdown: item.bodyMarkdown,
                    updatedAtMs: item.updatedAtMs,
                    createdAtMs: item.createdAtMs,
                    isPinned: item.isPinned,
                    isDeleted: item.isDeleted,
                    authorDeviceId: item.authorDeviceId
                )
            )
        }
        try? context.save()
    }

    private func refreshPublishedNotes() {
        notes = recordsById.values
            .filter { !$0.isDeleted }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
                return lhs.updatedAtMs > rhs.updatedAtMs
            }
    }
}
