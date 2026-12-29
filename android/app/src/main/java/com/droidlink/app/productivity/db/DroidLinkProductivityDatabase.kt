package com.droidlink.app.productivity.db

import android.content.Context
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Entity
import androidx.room.Index
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Room
import androidx.room.RoomDatabase
import com.droidlink.app.protocol.BackupManifestEntryPayload
import com.droidlink.app.protocol.NotificationFilterRule
import com.droidlink.app.protocol.PinnedSnippetItem
import com.droidlink.app.protocol.QuickNoteItem
import kotlinx.coroutines.flow.Flow

@Entity(tableName = "quick_notes")
data class QuickNoteEntity(
    @PrimaryKey val noteId: String,
    val title: String,
    val bodyMarkdown: String,
    val updatedAtMs: Long,
    val createdAtMs: Long,
    val isPinned: Boolean = false,
    val isDeleted: Boolean = false,
    val authorDeviceId: String = ""
) {
    fun toWire(): QuickNoteItem = QuickNoteItem(
        noteId = noteId,
        title = title,
        bodyMarkdown = bodyMarkdown,
        updatedAtMs = updatedAtMs,
        createdAtMs = createdAtMs,
        isPinned = isPinned,
        isDeleted = isDeleted,
        authorDeviceId = authorDeviceId
    )

    companion object {
        fun fromWire(item: QuickNoteItem): QuickNoteEntity = QuickNoteEntity(
            noteId = item.noteId,
            title = item.title,
            bodyMarkdown = item.bodyMarkdown,
            updatedAtMs = item.updatedAtMs,
            createdAtMs = item.createdAtMs,
            isPinned = item.isPinned,
            isDeleted = item.isDeleted,
            authorDeviceId = item.authorDeviceId
        )
    }
}

@Entity(tableName = "pinned_snippets")
data class PinnedSnippetEntity(
    @PrimaryKey val snippetId: String,
    val title: String,
    val text: String,
    val updatedAtMs: Long,
    val isDeleted: Boolean = false
) {
    fun toWire(): PinnedSnippetItem = PinnedSnippetItem(
        snippetId = snippetId,
        title = title,
        text = text,
        updatedAtMs = updatedAtMs,
        isDeleted = isDeleted
    )

    companion object {
        fun fromWire(item: PinnedSnippetItem): PinnedSnippetEntity = PinnedSnippetEntity(
            snippetId = item.snippetId,
            title = item.title,
            text = item.text,
            updatedAtMs = item.updatedAtMs,
            isDeleted = item.isDeleted
        )
    }
}

@Entity(tableName = "notification_app_filters")
data class NotificationFilterEntity(
    @PrimaryKey val packageName: String,
    val appName: String,
    val allowed: Boolean = true,
    val iconBase64: String? = null,
    val updatedAtMs: Long = 0L
) {
    fun toRule(): NotificationFilterRule = NotificationFilterRule(
        packageName = packageName,
        allowed = allowed,
        updatedAtMs = updatedAtMs
    )
}

@Entity(tableName = "scheduled_backup_manifest")
data class BackupManifestEntity(
    @PrimaryKey val mediaKey: String,
    val fileName: String,
    val relativePath: String,
    val sha256: String,
    val sizeBytes: Long,
    val modifiedMs: Long,
    val backedUpAtMs: Long
) {
    fun toWire(): BackupManifestEntryPayload = BackupManifestEntryPayload(
        mediaKey = mediaKey,
        fileName = fileName,
        relativePath = relativePath,
        sha256 = sha256,
        sizeBytes = sizeBytes,
        modifiedMs = modifiedMs,
        backedUpAtMs = backedUpAtMs
    )
}

/**
 * `[FEAT-19]` Durable local offline queue for files, quick notes, and browser links
 * awaiting silent SHA-256 verified delivery upon reconnect.
 */
@Entity(
    tableName = "offline_queue_items",
    indices = [
        Index(value = ["status", "priority", "createdAtMs"]),
        Index(value = ["idempotencyKey"], unique = true)
    ]
)
data class OfflineQueueEntity(
    @PrimaryKey val operationId: String,
    /** "file", "quick_note", or "link" */
    val kind: String,
    val targetDeviceId: String? = null,
    val payloadJson: String,
    val filePath: String? = null,
    val fileName: String? = null,
    val mimeType: String? = null,
    val fileSizeBytes: Long = 0L,
    val sha256: String? = null,
    /** Higher values are delivered first; ties broken FIFO by createdAtMs. */
    val priority: Int = 50,
    val createdAtMs: Long,
    val attemptCount: Int = 0,
    val maxAttempts: Int = 5,
    val nextRetryAtMs: Long = 0L,
    /** "pending", "in_flight", "completed", "dead_letter" */
    val status: String = STATUS_PENDING,
    val lastError: String? = null,
    val idempotencyKey: String
) {
    companion object {
        const val KIND_FILE = "file"
        const val KIND_QUICK_NOTE = "quick_note"
        const val KIND_LINK = "link"

        const val STATUS_PENDING = "pending"
        const val STATUS_IN_FLIGHT = "in_flight"
        const val STATUS_COMPLETED = "completed"
        const val STATUS_DEAD_LETTER = "dead_letter"
    }
}

/**
 * `[FEAT-18]` Tamper-evident hash-chained local security audit log entry.
 * `entryHash = SHA-256(prevHash + "|" + sequenceNumber + "|" + timestampMs + "|" + eventType + "|" + actor + "|" + details)`
 */
@Entity(
    tableName = "security_audit_log",
    indices = [Index(value = ["sequenceNumber"], unique = true)]
)
data class SecurityAuditLogEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0L,
    val sequenceNumber: Long,
    val timestampMs: Long,
    val eventType: String,
    val actor: String,
    val details: String,
    val prevHash: String,
    val entryHash: String
)

@Dao
interface QuickNoteDao {
    @Query("SELECT * FROM quick_notes WHERE isDeleted = 0 ORDER BY isPinned DESC, updatedAtMs DESC")
    fun observeActiveNotes(): Flow<List<QuickNoteEntity>>

    @Query("SELECT * FROM quick_notes ORDER BY updatedAtMs DESC")
    suspend fun getAllIncludingDeleted(): List<QuickNoteEntity>

    @Query("SELECT * FROM quick_notes WHERE noteId = :noteId LIMIT 1")
    suspend fun getById(noteId: String): QuickNoteEntity?

    @Query(
        "SELECT * FROM quick_notes WHERE isDeleted = 0 AND " +
            "(title LIKE '%' || :query || '%' OR bodyMarkdown LIKE '%' || :query || '%') " +
            "ORDER BY isPinned DESC, updatedAtMs DESC"
    )
    fun searchActiveNotes(query: String): Flow<List<QuickNoteEntity>>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(note: QuickNoteEntity)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertAll(notes: List<QuickNoteEntity>)
}

@Dao
interface PinnedSnippetDao {
    @Query("SELECT * FROM pinned_snippets WHERE isDeleted = 0 ORDER BY updatedAtMs DESC")
    fun observeActiveSnippets(): Flow<List<PinnedSnippetEntity>>

    @Query("SELECT * FROM pinned_snippets ORDER BY updatedAtMs DESC")
    suspend fun getAllIncludingDeleted(): List<PinnedSnippetEntity>

    @Query("SELECT * FROM pinned_snippets WHERE snippetId = :snippetId LIMIT 1")
    suspend fun getById(snippetId: String): PinnedSnippetEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(snippet: PinnedSnippetEntity)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertAll(snippets: List<PinnedSnippetEntity>)
}

@Dao
interface NotificationFilterDao {
    @Query("SELECT * FROM notification_app_filters ORDER BY appName COLLATE NOCASE ASC")
    fun observeAll(): Flow<List<NotificationFilterEntity>>

    @Query("SELECT * FROM notification_app_filters")
    suspend fun getAll(): List<NotificationFilterEntity>

    @Query("SELECT * FROM notification_app_filters WHERE packageName = :packageName LIMIT 1")
    suspend fun getByPackage(packageName: String): NotificationFilterEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(entity: NotificationFilterEntity)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertAll(entities: List<NotificationFilterEntity>)
}

@Dao
interface BackupManifestDao {
    @Query("SELECT * FROM scheduled_backup_manifest ORDER BY backedUpAtMs DESC")
    fun observeAll(): Flow<List<BackupManifestEntity>>

    @Query("SELECT * FROM scheduled_backup_manifest ORDER BY backedUpAtMs DESC")
    suspend fun getAll(): List<BackupManifestEntity>

    @Query("SELECT * FROM scheduled_backup_manifest WHERE mediaKey = :mediaKey LIMIT 1")
    suspend fun getByMediaKey(mediaKey: String): BackupManifestEntity?

    @Query("SELECT * FROM scheduled_backup_manifest WHERE sha256 = :sha256 LIMIT 1")
    suspend fun getByHash(sha256: String): BackupManifestEntity?

    @Query("SELECT COUNT(*) FROM scheduled_backup_manifest")
    suspend fun count(): Int

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(entry: BackupManifestEntity)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertAll(entries: List<BackupManifestEntity>)

    @Query("DELETE FROM scheduled_backup_manifest")
    suspend fun clearAll()
}

@Dao
interface OfflineQueueDao {
    @Query(
        "SELECT * FROM offline_queue_items " +
            "WHERE status = 'pending' AND nextRetryAtMs <= :nowMs " +
            "AND (:targetDeviceId IS NULL OR targetDeviceId IS NULL OR targetDeviceId = :targetDeviceId) " +
            "ORDER BY priority DESC, createdAtMs ASC LIMIT :limit"
    )
    suspend fun getDuePending(nowMs: Long, targetDeviceId: String?, limit: Int = 50): List<OfflineQueueEntity>

    @Query("SELECT * FROM offline_queue_items WHERE status IN ('pending', 'in_flight') ORDER BY priority DESC, createdAtMs ASC")
    fun observeActiveQueue(): Flow<List<OfflineQueueEntity>>

    @Query("SELECT * FROM offline_queue_items ORDER BY createdAtMs DESC LIMIT :limit")
    suspend fun getRecent(limit: Int = 100): List<OfflineQueueEntity>

    @Query("SELECT COUNT(*) FROM offline_queue_items WHERE status = 'pending'")
    fun observePendingCount(): Flow<Int>

    @Query("SELECT COUNT(*) FROM offline_queue_items WHERE status = 'pending'")
    suspend fun countPending(): Int

    @Query("SELECT * FROM offline_queue_items WHERE operationId = :operationId LIMIT 1")
    suspend fun getById(operationId: String): OfflineQueueEntity?

    @Query("SELECT * FROM offline_queue_items WHERE idempotencyKey = :key LIMIT 1")
    suspend fun getByIdempotencyKey(key: String): OfflineQueueEntity?

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertIfAbsent(item: OfflineQueueEntity): Long

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(item: OfflineQueueEntity)

    @Query("UPDATE offline_queue_items SET status = 'pending' WHERE status = 'in_flight'")
    suspend fun resetInFlightToPending()

    @Query("DELETE FROM offline_queue_items WHERE status = 'completed' AND createdAtMs < :olderThanMs")
    suspend fun pruneCompletedBefore(olderThanMs: Long)

    @Query("DELETE FROM offline_queue_items WHERE operationId = :operationId")
    suspend fun deleteById(operationId: String)
}

@Dao
interface SecurityAuditLogDao {
    @Query("SELECT * FROM security_audit_log ORDER BY sequenceNumber DESC LIMIT :limit")
    fun observeRecent(limit: Int = 200): Flow<List<SecurityAuditLogEntity>>

    @Query("SELECT * FROM security_audit_log ORDER BY sequenceNumber ASC")
    suspend fun getAllOrdered(): List<SecurityAuditLogEntity>

    @Query("SELECT * FROM security_audit_log ORDER BY sequenceNumber DESC LIMIT 1")
    suspend fun getLatest(): SecurityAuditLogEntity?

    @Query("SELECT COUNT(*) FROM security_audit_log")
    suspend fun count(): Int

    @Insert(onConflict = OnConflictStrategy.ABORT)
    suspend fun insert(entry: SecurityAuditLogEntity): Long

    @Query("DELETE FROM security_audit_log")
    suspend fun clearAll()
}

@Database(
    entities = [
        QuickNoteEntity::class,
        PinnedSnippetEntity::class,
        NotificationFilterEntity::class,
        BackupManifestEntity::class,
        OfflineQueueEntity::class,
        SecurityAuditLogEntity::class
    ],
    version = 2,
    exportSchema = false
)
abstract class DroidLinkProductivityDatabase : RoomDatabase() {
    abstract fun quickNoteDao(): QuickNoteDao
    abstract fun pinnedSnippetDao(): PinnedSnippetDao
    abstract fun notificationFilterDao(): NotificationFilterDao
    abstract fun backupManifestDao(): BackupManifestDao
    abstract fun offlineQueueDao(): OfflineQueueDao
    abstract fun securityAuditLogDao(): SecurityAuditLogDao

    companion object {
        @Volatile
        private var instance: DroidLinkProductivityDatabase? = null

        fun getInstance(context: Context): DroidLinkProductivityDatabase {
            return instance ?: synchronized(this) {
                instance ?: Room.databaseBuilder(
                    context.applicationContext,
                    DroidLinkProductivityDatabase::class.java,
                    "droidlink_productivity.db"
                ).fallbackToDestructiveMigration().build().also { instance = it }
            }
        }
    }
}

/**
 * Pure conflict-safe Last-Write-Wins (LWW) merger for Quick Notes and Pinned Snippets.
 * Uses `updatedAtMs` as primary timestamp and deterministic `noteId`/`authorDeviceId` tie-breaking.
 */
object LwwSyncMerger {
    fun mergeNote(local: QuickNoteEntity?, remote: QuickNoteEntity): QuickNoteEntity {
        if (local == null) return remote
        return when {
            remote.updatedAtMs > local.updatedAtMs -> remote
            remote.updatedAtMs < local.updatedAtMs -> local
            // Deterministic tie-breaker when timestamps match identically
            remote.isDeleted != local.isDeleted -> if (remote.isDeleted) remote else local
            remote.authorDeviceId >= local.authorDeviceId -> remote
            else -> local
        }
    }

    fun mergeSnippet(local: PinnedSnippetEntity?, remote: PinnedSnippetEntity): PinnedSnippetEntity {
        if (local == null) return remote
        return when {
            remote.updatedAtMs > local.updatedAtMs -> remote
            remote.updatedAtMs < local.updatedAtMs -> local
            remote.isDeleted != local.isDeleted -> if (remote.isDeleted) remote else local
            else -> remote
        }
    }
}
