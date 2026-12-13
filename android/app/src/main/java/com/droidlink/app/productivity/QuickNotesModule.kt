package com.droidlink.app.productivity

import android.content.Context
import com.droidlink.app.productivity.db.DroidLinkProductivityDatabase
import com.droidlink.app.productivity.db.LwwSyncMerger
import com.droidlink.app.productivity.db.QuickNoteDao
import com.droidlink.app.productivity.db.QuickNoteEntity
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.NoteDeletePayload
import com.droidlink.app.protocol.NoteUpsertPayload
import com.droidlink.app.protocol.NotesSyncRequestPayload
import com.droidlink.app.protocol.NotesSyncResponsePayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.QuickNoteItem
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.util.UUID

/**
 * Phase 3 (#18): Shared Quick Notes / Scratchpad module with Room offline persistence,
 * conflict-safe Last-Write-Wins (LWW) timestamp sync, Markdown body support, and instant search.
 */
class QuickNotesModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val noteDao: QuickNoteDao = DroidLinkProductivityDatabase.getInstance(context).quickNoteDao()
) : DroidLinkFeatureModule {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.NOTES_SYNC_REQUEST,
        MessageTypes.NOTES_SYNC_RESPONSE,
        MessageTypes.NOTE_UPSERT,
        MessageTypes.NOTE_DELETE
    )

    private val _notes = MutableStateFlow<List<QuickNoteItem>>(emptyList())
    val notes: StateFlow<List<QuickNoteItem>> = _notes.asStateFlow()

    init {
        scope.launch {
            noteDao.observeActiveNotes().collect { entities ->
                _notes.value = entities.map { it.toWire() }
            }
        }
    }

    fun search(query: String): List<QuickNoteItem> {
        val q = query.trim().lowercase()
        if (q.isEmpty()) return _notes.value
        return _notes.value.filter { note ->
            note.title.lowercase().contains(q) || note.bodyMarkdown.lowercase().contains(q)
        }
    }

    suspend fun upsertLocalNote(
        noteId: String = UUID.randomUUID().toString(),
        title: String,
        bodyMarkdown: String,
        isPinned: Boolean = false,
        nowMs: Long = System.currentTimeMillis()
    ): QuickNoteItem {
        val existing = noteDao.getById(noteId)
        val cleanTitle = title.trim().ifEmpty {
            bodyMarkdown.trim().lines().firstOrNull()?.removePrefix("#")?.trim()?.take(48).orEmpty().ifEmpty { "Untitled Note" }
        }
        val entity = QuickNoteEntity(
            noteId = noteId,
            title = cleanTitle,
            bodyMarkdown = bodyMarkdown,
            updatedAtMs = maxOf(nowMs, (existing?.updatedAtMs ?: 0L) + 1L),
            createdAtMs = existing?.createdAtMs ?: nowMs,
            isPinned = isPinned,
            isDeleted = false,
            authorDeviceId = router.localDeviceId
        )
        noteDao.upsert(entity)
        val wire = entity.toWire()
        router.send(
            type = MessageTypes.NOTE_UPSERT,
            payload = NoteUpsertPayload(note = wire),
            serializer = NoteUpsertPayload.serializer()
        )
        return wire
    }

    suspend fun deleteLocalNote(noteId: String, nowMs: Long = System.currentTimeMillis()) {
        val existing = noteDao.getById(noteId) ?: return
        val tombstone = existing.copy(
            isDeleted = true,
            updatedAtMs = maxOf(nowMs, existing.updatedAtMs + 1L),
            authorDeviceId = router.localDeviceId
        )
        noteDao.upsert(tombstone)
        router.send(
            type = MessageTypes.NOTE_DELETE,
            payload = NoteDeletePayload(noteId = noteId, deletedAtMs = tombstone.updatedAtMs),
            serializer = NoteDeletePayload.serializer()
        )
    }

    suspend fun requestFullSync(targetDeviceId: String? = null) {
        router.send(
            type = MessageTypes.NOTES_SYNC_REQUEST,
            payload = NotesSyncRequestPayload(sinceTimestampMs = null),
            serializer = NotesSyncRequestPayload.serializer(),
            targetDeviceId = targetDeviceId
        )
    }

    suspend fun mergeRemoteNotes(remoteNotes: List<QuickNoteItem>): List<QuickNoteEntity> {
        val mergedList = mutableListOf<QuickNoteEntity>()
        for (remote in remoteNotes) {
            val local = noteDao.getById(remote.noteId)
            val winner = LwwSyncMerger.mergeNote(local, QuickNoteEntity.fromWire(remote))
            noteDao.upsert(winner)
            mergedList.add(winner)
        }
        return mergedList
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.NOTES_SYNC_REQUEST -> {
                val req = ProtocolCodec.decodePayload(envelope, NotesSyncRequestPayload.serializer())
                val all = noteDao.getAllIncludingDeleted()
                    .filter { req.sinceTimestampMs == null || it.updatedAtMs >= req.sinceTimestampMs }
                    .map { it.toWire() }
                router.send(
                    type = MessageTypes.NOTES_SYNC_RESPONSE,
                    payload = NotesSyncResponsePayload(notes = all),
                    serializer = NotesSyncResponsePayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
            }

            MessageTypes.NOTES_SYNC_RESPONSE -> {
                val resp = ProtocolCodec.decodePayload(envelope, NotesSyncResponsePayload.serializer())
                mergeRemoteNotes(resp.notes)
            }

            MessageTypes.NOTE_UPSERT -> {
                val upsert = ProtocolCodec.decodePayload(envelope, NoteUpsertPayload.serializer())
                mergeRemoteNotes(listOf(upsert.note))
            }

            MessageTypes.NOTE_DELETE -> {
                val del = ProtocolCodec.decodePayload(envelope, NoteDeletePayload.serializer())
                val local = noteDao.getById(del.noteId)
                val tombstone = (local ?: QuickNoteEntity(
                    noteId = del.noteId,
                    title = "",
                    bodyMarkdown = "",
                    updatedAtMs = del.deletedAtMs,
                    createdAtMs = del.deletedAtMs,
                    isPinned = false,
                    isDeleted = true,
                    authorDeviceId = envelope.deviceId
                )).copy(
                    isDeleted = true,
                    updatedAtMs = del.deletedAtMs,
                    authorDeviceId = envelope.deviceId
                )
                val winner = LwwSyncMerger.mergeNote(local, tombstone)
                noteDao.upsert(winner)
            }
        }
    }
}
