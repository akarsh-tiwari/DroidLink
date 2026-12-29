package com.droidlink.app.sync

import com.droidlink.app.productivity.db.OfflineQueueDao
import com.droidlink.app.productivity.db.OfflineQueueEntity
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.NoteUpsertPayload
import com.droidlink.app.protocol.OpenLinkPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.QuickNoteItem
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch
import java.io.File
import java.io.FileInputStream
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.UUID

data class OfflineFlushSummary(
    val attempted: Int,
    val delivered: Int,
    val rescheduled: Int,
    val deadLettered: Int
)

/**
 * `[FEAT-19]` Durable Room-backed Offline Queue Engine for files, quick notes, and browser links.
 *
 * Guarantees:
 * - Priority + FIFO ordering (`ORDER BY priority DESC, createdAtMs ASC`).
 * - Idempotency key deduplication so duplicate retries never enqueue twice.
 * - SHA-256 verification before delivering queued files (constant-time comparison).
 * - Exponential backoff (`2s -> 4s -> 8s -> 20s -> 60s`) with dead-lettering after `maxAttempts`.
 * - Silent delivery upon reconnect (`flushForPeer`).
 */
class OfflineQueueEngine(
    private val dao: OfflineQueueDao,
    private val router: DroidLinkTransportRouter,
    private val onDeliverQueuedFile: suspend (file: File, fileName: String, mimeType: String, sha256: String, targetDeviceId: String?) -> Boolean = { _, _, _, _, _ -> false },
    private val clockMs: () -> Long = { System.currentTimeMillis() }
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun observeActiveQueue(): Flow<List<OfflineQueueEntity>> = dao.observeActiveQueue()

    fun observePendingCount(): Flow<Int> = dao.observePendingCount()

    suspend fun pendingCount(): Int = dao.countPending()

    /**
     * Enqueues a local file with pre-computed SHA-256 for silent verified delivery on reconnect.
     */
    suspend fun enqueueFile(
        file: File,
        fileName: String = file.name,
        mimeType: String = "application/octet-stream",
        targetDeviceId: String? = null,
        priority: Int = PRIORITY_FILE,
        idempotencyKey: String? = null
    ): OfflineQueueEntity {
        val now = clockMs()
        val sha256 = computeFileSha256(file)
        val key = idempotencyKey ?: "file:${file.absolutePath}:$sha256:${targetDeviceId.orEmpty()}"
        dao.getByIdempotencyKey(key)?.let { existing ->
            if (existing.status == OfflineQueueEntity.STATUS_PENDING || existing.status == OfflineQueueEntity.STATUS_IN_FLIGHT) {
                return existing
            }
        }
        val entity = OfflineQueueEntity(
            operationId = UUID.randomUUID().toString(),
            kind = OfflineQueueEntity.KIND_FILE,
            targetDeviceId = targetDeviceId,
            payloadJson = """{"fileName":"${fileName.replace("\"", "\\\"")}","mimeType":"$mimeType"}""",
            filePath = file.absolutePath,
            fileName = fileName,
            mimeType = mimeType,
            fileSizeBytes = file.length(),
            sha256 = sha256,
            priority = priority,
            createdAtMs = now,
            attemptCount = 0,
            maxAttempts = DEFAULT_MAX_ATTEMPTS,
            nextRetryAtMs = now,
            status = OfflineQueueEntity.STATUS_PENDING,
            idempotencyKey = key
        )
        dao.insertIfAbsent(entity)
        return dao.getByIdempotencyKey(key) ?: entity
    }

    /**
     * Enqueues a Quick Note upsert for silent delivery upon reconnect.
     */
    suspend fun enqueueQuickNote(
        note: QuickNoteItem,
        targetDeviceId: String? = null,
        priority: Int = PRIORITY_NOTE,
        idempotencyKey: String? = null
    ): OfflineQueueEntity {
        val now = clockMs()
        val payloadJson = ProtocolCodec.json.encodeToString(
            NoteUpsertPayload.serializer(),
            NoteUpsertPayload(note)
        )
        val key = idempotencyKey ?: "note:${note.noteId}:${note.updatedAtMs}:${targetDeviceId.orEmpty()}"
        dao.getByIdempotencyKey(key)?.let { existing ->
            if (existing.status == OfflineQueueEntity.STATUS_PENDING || existing.status == OfflineQueueEntity.STATUS_IN_FLIGHT) {
                return existing
            }
        }
        val entity = OfflineQueueEntity(
            operationId = UUID.randomUUID().toString(),
            kind = OfflineQueueEntity.KIND_QUICK_NOTE,
            targetDeviceId = targetDeviceId,
            payloadJson = payloadJson,
            sha256 = sha256Hex(payloadJson),
            priority = priority,
            createdAtMs = now,
            attemptCount = 0,
            maxAttempts = DEFAULT_MAX_ATTEMPTS,
            nextRetryAtMs = now,
            status = OfflineQueueEntity.STATUS_PENDING,
            idempotencyKey = key
        )
        dao.insertIfAbsent(entity)
        return dao.getByIdempotencyKey(key) ?: entity
    }

    /**
     * Enqueues an outbound browser link / URL handoff for silent delivery on reconnect.
     */
    suspend fun enqueueLink(
        url: String,
        title: String? = null,
        targetDeviceId: String? = null,
        priority: Int = PRIORITY_LINK,
        idempotencyKey: String? = null
    ): OfflineQueueEntity {
        val now = clockMs()
        val payloadJson = ProtocolCodec.json.encodeToString(
            OpenLinkPayload.serializer(),
            OpenLinkPayload(url = url, title = title, openInBackground = false)
        )
        val key = idempotencyKey ?: "link:${sha256Hex(url)}:${targetDeviceId.orEmpty()}"
        dao.getByIdempotencyKey(key)?.let { existing ->
            if (existing.status == OfflineQueueEntity.STATUS_PENDING || existing.status == OfflineQueueEntity.STATUS_IN_FLIGHT) {
                return existing
            }
        }
        val entity = OfflineQueueEntity(
            operationId = UUID.randomUUID().toString(),
            kind = OfflineQueueEntity.KIND_LINK,
            targetDeviceId = targetDeviceId,
            payloadJson = payloadJson,
            sha256 = sha256Hex(payloadJson),
            priority = priority,
            createdAtMs = now,
            attemptCount = 0,
            maxAttempts = DEFAULT_MAX_ATTEMPTS,
            nextRetryAtMs = now,
            status = OfflineQueueEntity.STATUS_PENDING,
            idempotencyKey = key
        )
        dao.insertIfAbsent(entity)
        return dao.getByIdempotencyKey(key) ?: entity
    }

    /**
     * Triggers an asynchronous silent flush when a Mac peer reconnects.
     */
    fun onPeerReconnected(peerDeviceId: String? = null) {
        scope.launch {
            flushDueItems(peerDeviceId)
        }
    }

    /**
     * Delivers all due pending items ordered by `(priority DESC, createdAtMs ASC)`, verifying
     * SHA-256 digests on queued files before transmitting.
     */
    suspend fun flushDueItems(peerDeviceId: String? = null, limit: Int = 50): OfflineFlushSummary {
        dao.resetInFlightToPending()
        val now = clockMs()
        val due = dao.getDuePending(nowMs = now, targetDeviceId = peerDeviceId, limit = limit)
        var delivered = 0
        var rescheduled = 0
        var deadLettered = 0

        for (item in due) {
            dao.upsert(item.copy(status = OfflineQueueEntity.STATUS_IN_FLIGHT))
            val result = deliverSingle(item, peerDeviceId)
            if (result.success) {
                dao.upsert(
                    item.copy(
                        status = OfflineQueueEntity.STATUS_COMPLETED,
                        lastError = null
                    )
                )
                delivered++
            } else {
                val nextAttempt = item.attemptCount + 1
                if (result.fatal || nextAttempt >= item.maxAttempts) {
                    dao.upsert(
                        item.copy(
                            attemptCount = nextAttempt,
                            status = OfflineQueueEntity.STATUS_DEAD_LETTER,
                            lastError = result.errorMessage
                        )
                    )
                    deadLettered++
                } else {
                    val backoffMs = retryBackoffMs(nextAttempt)
                    dao.upsert(
                        item.copy(
                            attemptCount = nextAttempt,
                            nextRetryAtMs = clockMs() + backoffMs,
                            status = OfflineQueueEntity.STATUS_PENDING,
                            lastError = result.errorMessage
                        )
                    )
                    rescheduled++
                }
            }
        }

        // Clean up completed rows older than 24 hours
        dao.pruneCompletedBefore(now - 86_400_000L)

        return OfflineFlushSummary(
            attempted = due.size,
            delivered = delivered,
            rescheduled = rescheduled,
            deadLettered = deadLettered
        )
    }

    private data class DeliveryOutcome(
        val success: Boolean,
        val fatal: Boolean = false,
        val errorMessage: String? = null
    )

    private suspend fun deliverSingle(item: OfflineQueueEntity, connectedPeerId: String?): DeliveryOutcome {
        val target = item.targetDeviceId ?: connectedPeerId
        return when (item.kind) {
            OfflineQueueEntity.KIND_FILE -> {
                val path = item.filePath ?: return DeliveryOutcome(false, fatal = true, errorMessage = "Missing filePath")
                val file = File(path)
                if (!file.exists() || !file.isFile) {
                    return DeliveryOutcome(false, fatal = true, errorMessage = "Queued file no longer exists")
                }
                val expectedHash = item.sha256.orEmpty()
                val actualHash = computeFileSha256(file)
                if (expectedHash.isNotEmpty() && !constantTimeEquals(expectedHash, actualHash)) {
                    return DeliveryOutcome(
                        success = false,
                        fatal = true,
                        errorMessage = "SHA-256 integrity mismatch before offline delivery"
                    )
                }
                val sent = runCatching {
                    onDeliverQueuedFile(
                        file,
                        item.fileName ?: file.name,
                        item.mimeType ?: "application/octet-stream",
                        actualHash,
                        target
                    )
                }.getOrElse { err ->
                    return DeliveryOutcome(false, fatal = false, errorMessage = err.message ?: "File delivery error")
                }
                if (sent) DeliveryOutcome(true) else DeliveryOutcome(false, fatal = false, errorMessage = "Peer rejected or disconnected")
            }

            OfflineQueueEntity.KIND_QUICK_NOTE -> {
                runCatching {
                    val payload = ProtocolCodec.json.decodeFromString(
                        NoteUpsertPayload.serializer(),
                        item.payloadJson
                    )
                    router.send(
                        type = MessageTypes.NOTE_UPSERT,
                        payload = payload,
                        serializer = NoteUpsertPayload.serializer(),
                        targetDeviceId = target
                    )
                    DeliveryOutcome(true)
                }.getOrElse { err ->
                    DeliveryOutcome(false, fatal = false, errorMessage = err.message ?: "Quick note delivery failed")
                }
            }

            OfflineQueueEntity.KIND_LINK -> {
                runCatching {
                    val payload = ProtocolCodec.json.decodeFromString(
                        OpenLinkPayload.serializer(),
                        item.payloadJson
                    )
                    router.send(
                        type = MessageTypes.OPEN_LINK,
                        payload = payload,
                        serializer = OpenLinkPayload.serializer(),
                        targetDeviceId = target
                    )
                    DeliveryOutcome(true)
                }.getOrElse { err ->
                    DeliveryOutcome(false, fatal = false, errorMessage = err.message ?: "Link delivery failed")
                }
            }

            else -> DeliveryOutcome(false, fatal = true, errorMessage = "Unknown offline queue kind: ${item.kind}")
        }
    }

    companion object {
        const val PRIORITY_LINK: Int = 80
        const val PRIORITY_NOTE: Int = 70
        const val PRIORITY_FILE: Int = 50
        const val DEFAULT_MAX_ATTEMPTS: Int = 5

        /** Retry schedule matching `[OPT-6]` backoff ladder: 2s -> 4s -> 8s -> 20s -> 60s. */
        val RETRY_BACKOFF_SCHEDULE_MS: LongArray = longArrayOf(2_000L, 4_000L, 8_000L, 20_000L, 60_000L)

        fun retryBackoffMs(attemptCount: Int): Long {
            val idx = (attemptCount - 1).coerceIn(0, RETRY_BACKOFF_SCHEDULE_MS.lastIndex)
            return RETRY_BACKOFF_SCHEDULE_MS[idx]
        }

        fun computeFileSha256(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(65_536)
            FileInputStream(file).use { input ->
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    digest.update(buffer, 0, read)
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }

        fun sha256Hex(text: String): String {
            val digest = MessageDigest.getInstance("SHA-256")
                .digest(text.toByteArray(StandardCharsets.UTF_8))
            return digest.joinToString("") { "%02x".format(it) }
        }

        fun constantTimeEquals(expectedHex: String, actualHex: String): Boolean {
            val a = expectedHex.trim().lowercase().toByteArray(StandardCharsets.UTF_8)
            val b = actualHex.trim().lowercase().toByteArray(StandardCharsets.UTF_8)
            return MessageDigest.isEqual(a, b)
        }
    }
}
