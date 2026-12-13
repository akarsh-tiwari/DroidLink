package com.droidlink.app.transfer.db

import android.content.Context
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Entity
import androidx.room.ForeignKey
import androidx.room.Index
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import androidx.room.Room
import androidx.room.RoomDatabase
import kotlinx.coroutines.flow.Flow

object TransferStatus {
    const val QUEUED = "QUEUED"
    const val RUNNING = "RUNNING"
    const val PAUSED = "PAUSED"
    const val COMPLETED = "COMPLETED"
    const val FAILED = "FAILED"
    const val CANCELLED = "CANCELLED"
}

@Entity(tableName = "transfer_records")
data class TransferRecordEntity(
    @androidx.room.PrimaryKey
    val transferId: String,
    val fileName: String,
    val mimeType: String,
    val direction: String, // "OUTBOUND" or "INBOUND"
    val peerDeviceId: String,
    val peerName: String,
    val localPath: String,
    val totalBytes: Long,
    val bytesTransferred: Long,
    val chunkSizeBytes: Int,
    val totalChunks: Int,
    val verifiedChunks: Int,
    val parallelStreams: Int,
    val fileSha256: String,
    val status: String,
    val speedBytesPerSec: Long = 0L,
    val etaSeconds: Long = 0L,
    val errorMessage: String? = null,
    val createdAtMs: Long = System.currentTimeMillis(),
    val updatedAtMs: Long = System.currentTimeMillis()
) {
    val progressFraction: Float
        get() = if (totalBytes <= 0L) 0f else (bytesTransferred.toDouble() / totalBytes.toDouble()).toFloat().coerceIn(0f, 1f)
}

@Entity(
    tableName = "transfer_chunks",
    primaryKeys = ["transferId", "chunkIndex"],
    foreignKeys = [
        ForeignKey(
            entity = TransferRecordEntity::class,
            parentColumns = ["transferId"],
            childColumns = ["transferId"],
            onDelete = ForeignKey.CASCADE
        )
    ],
    indices = [Index("transferId")]
)
data class TransferChunkEntity(
    val transferId: String,
    val chunkIndex: Int,
    val offsetBytes: Long,
    val lengthBytes: Int,
    val sha256Hex: String,
    val verified: Boolean,
    val updatedAtMs: Long = System.currentTimeMillis()
)

@Dao
interface TransferHistoryDao {
    @Query("SELECT * FROM transfer_records ORDER BY updatedAtMs DESC")
    fun observeAll(): Flow<List<TransferRecordEntity>>

    @Query(
        """
        SELECT * FROM transfer_records
        WHERE fileName LIKE '%' || :query || '%'
           OR peerName LIKE '%' || :query || '%'
           OR status LIKE '%' || :query || '%'
        ORDER BY updatedAtMs DESC
        """
    )
    fun search(query: String): Flow<List<TransferRecordEntity>>

    @Query("SELECT * FROM transfer_records WHERE transferId = :transferId LIMIT 1")
    suspend fun getById(transferId: String): TransferRecordEntity?

    @Query("SELECT * FROM transfer_records WHERE status IN ('RUNNING', 'PAUSED', 'QUEUED') ORDER BY updatedAtMs DESC")
    suspend fun getResumableTransfers(): List<TransferRecordEntity>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertRecord(record: TransferRecordEntity)

    @Query(
        """
        UPDATE transfer_records
        SET status = :status,
            bytesTransferred = :bytesTransferred,
            verifiedChunks = :verifiedChunks,
            speedBytesPerSec = :speedBytesPerSec,
            etaSeconds = :etaSeconds,
            errorMessage = :errorMessage,
            updatedAtMs = :updatedAtMs
        WHERE transferId = :transferId
        """
    )
    suspend fun updateProgress(
        transferId: String,
        status: String,
        bytesTransferred: Long,
        verifiedChunks: Int,
        speedBytesPerSec: Long,
        etaSeconds: Long,
        errorMessage: String?,
        updatedAtMs: Long = System.currentTimeMillis()
    )

    @Query("UPDATE transfer_records SET localPath = :localPath, status = :status, bytesTransferred = totalBytes, verifiedChunks = totalChunks, speedBytesPerSec = 0, etaSeconds = 0, errorMessage = NULL, updatedAtMs = :updatedAtMs WHERE transferId = :transferId")
    suspend fun markCompleted(
        transferId: String,
        localPath: String,
        status: String = TransferStatus.COMPLETED,
        updatedAtMs: Long = System.currentTimeMillis()
    )

    @Query("DELETE FROM transfer_records WHERE transferId = :transferId")
    suspend fun deleteRecord(transferId: String)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertChunks(chunks: List<TransferChunkEntity>)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertChunk(chunk: TransferChunkEntity)

    @Query("SELECT chunkIndex FROM transfer_chunks WHERE transferId = :transferId AND verified = 1 ORDER BY chunkIndex ASC")
    suspend fun getVerifiedChunkIndices(transferId: String): List<Int>

    @Query("SELECT * FROM transfer_chunks WHERE transferId = :transferId ORDER BY chunkIndex ASC")
    suspend fun getChunksForTransfer(transferId: String): List<TransferChunkEntity>

    @Query("SELECT COALESCE(SUM(lengthBytes), 0) FROM transfer_chunks WHERE transferId = :transferId AND verified = 1")
    suspend fun getVerifiedBytesTotal(transferId: String): Long
}

@Database(
    entities = [TransferRecordEntity::class, TransferChunkEntity::class],
    version = 1,
    exportSchema = false
)
abstract class TransferDatabase : RoomDatabase() {
    abstract fun transferHistoryDao(): TransferHistoryDao

    companion object {
        @Volatile
        private var INSTANCE: TransferDatabase? = null

        fun getInstance(context: Context): TransferDatabase {
            return INSTANCE ?: synchronized(this) {
                INSTANCE ?: Room.databaseBuilder(
                    context.applicationContext,
                    TransferDatabase::class.java,
                    "droidlink_transfer_history.db"
                ).build().also { INSTANCE = it }
            }
        }
    }
}

class TransferHistoryRepository(
    private val dao: TransferHistoryDao
) {
    fun observeHistory(searchQuery: String = ""): Flow<List<TransferRecordEntity>> =
        if (searchQuery.isBlank()) dao.observeAll() else dao.search(searchQuery.trim())

    suspend fun getById(transferId: String): TransferRecordEntity? = dao.getById(transferId)

    suspend fun getResumableTransfers(): List<TransferRecordEntity> = dao.getResumableTransfers()

    suspend fun upsertRecord(record: TransferRecordEntity) = dao.upsertRecord(record)

    suspend fun upsertChunks(chunks: List<TransferChunkEntity>) = dao.upsertChunks(chunks)

    suspend fun markChunkVerified(
        transferId: String,
        chunkIndex: Int,
        offsetBytes: Long,
        lengthBytes: Int,
        sha256Hex: String
    ): Long {
        dao.upsertChunk(
            TransferChunkEntity(
                transferId = transferId,
                chunkIndex = chunkIndex,
                offsetBytes = offsetBytes,
                lengthBytes = lengthBytes,
                sha256Hex = sha256Hex,
                verified = true
            )
        )
        return dao.getVerifiedBytesTotal(transferId)
    }

    suspend fun getVerifiedChunkIndices(transferId: String): Set<Int> =
        dao.getVerifiedChunkIndices(transferId).toSet()

    suspend fun getChunksForTransfer(transferId: String): List<TransferChunkEntity> =
        dao.getChunksForTransfer(transferId)

    suspend fun updateProgress(
        transferId: String,
        status: String,
        bytesTransferred: Long,
        verifiedChunks: Int,
        speedBytesPerSec: Long,
        etaSeconds: Long,
        errorMessage: String? = null
    ) {
        dao.updateProgress(
            transferId = transferId,
            status = status,
            bytesTransferred = bytesTransferred,
            verifiedChunks = verifiedChunks,
            speedBytesPerSec = speedBytesPerSec,
            etaSeconds = etaSeconds,
            errorMessage = errorMessage
        )
    }

    suspend fun markCompleted(transferId: String, localPath: String) {
        dao.markCompleted(transferId = transferId, localPath = localPath)
    }

    suspend fun deleteRecord(transferId: String) = dao.deleteRecord(transferId)
}
