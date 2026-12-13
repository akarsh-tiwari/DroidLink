package com.droidlink.app.backup

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequest
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequest
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.droidlink.app.productivity.db.BackupManifestDao
import com.droidlink.app.productivity.db.BackupManifestEntity
import com.droidlink.app.productivity.db.DroidLinkProductivityDatabase
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.ScheduledBackupConfigPayload
import com.droidlink.app.protocol.ScheduledBackupManifestSyncPayload
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.io.File
import java.security.MessageDigest
import java.util.Calendar
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.TimeUnit

/**
 * Pure schedule window & YYYY/MM relative path planner for Scheduled Nightly Auto-Backup (#19).
 * Handles midnight wrap-around windows cleanly (e.g., default 23:00 -> 06:00).
 */
object BackupScheduleWindow {
    fun isWithinWindow(
        hourOfDay: Int,
        minute: Int,
        startHour: Int,
        startMinute: Int,
        endHour: Int,
        endMinute: Int
    ): Boolean {
        val current = (hourOfDay.coerceIn(0, 23) * 60) + minute.coerceIn(0, 59)
        val start = (startHour.coerceIn(0, 23) * 60) + startMinute.coerceIn(0, 59)
        val end = (endHour.coerceIn(0, 23) * 60) + endMinute.coerceIn(0, 59)
        return if (start == end) {
            true // 24-hour window
        } else if (start < end) {
            current in start until end
        } else {
            // Wraps past midnight (e.g., 23:00 -> 06:00)
            current >= start || current < end
        }
    }

    fun formatYearMonthRelativePath(timestampMs: Long, fileName: String, timeZone: TimeZone = TimeZone.getDefault()): String {
        val cal = Calendar.getInstance(timeZone).apply { timeInMillis = timestampMs }
        val year = cal.get(Calendar.YEAR)
        val month = cal.get(Calendar.MONTH) + 1
        val safeName = fileName.replace('/', '_').replace('\\', '_').ifBlank { "media.bin" }
        return String.format(Locale.US, "%04d/%02d/%s", year, month, safeName)
    }

    fun buildStrictWorkConstraints(config: ScheduledBackupConfigPayload): Constraints {
        return Constraints.Builder()
            .setRequiredNetworkType(if (config.wifiOnly) NetworkType.UNMETERED else NetworkType.CONNECTED)
            .setRequiresCharging(config.requiresCharging)
            .build()
    }
}

data class BackupCandidateFile(
    val mediaKey: String,
    val fileName: String,
    val mimeType: String,
    val sizeBytes: Long,
    val modifiedMs: Long,
    val sha256: String,
    val sourceFile: File
)

data class ScheduledBackupStatus(
    val config: ScheduledBackupConfigPayload = ScheduledBackupConfigPayload(),
    val backedUpCount: Int = 0,
    val isRunning: Boolean = false,
    val lastRunTimestampMs: Long? = null,
    val lastUploadedInRun: Int = 0,
    val statusMessage: String = "Scheduled nightly backup disabled"
)

/**
 * WorkManager CoroutineWorker enforcing Wi-Fi (`UNMETERED`), Charging, and nighttime window constraints.
 */
class ScheduledBackupWorker(
    appContext: Context,
    params: WorkerParameters
) : CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result {
        val module = ScheduledBackupBridge.moduleOrNull() ?: return Result.success()
        val cfg = module.status.value.config
        if (!cfg.enabled) return Result.success()

        val ignoreWindow = inputData.getBoolean(KEY_IGNORE_WINDOW, false)
        if (!ignoreWindow) {
            val now = Calendar.getInstance()
            val inside = BackupScheduleWindow.isWithinWindow(
                hourOfDay = now.get(Calendar.HOUR_OF_DAY),
                minute = now.get(Calendar.MINUTE),
                startHour = cfg.windowStartHour,
                startMinute = cfg.windowStartMinute,
                endHour = cfg.windowEndHour,
                endMinute = cfg.windowEndMinute
            )
            if (!inside) {
                return Result.success()
            }
        }

        val uploaded = runCatching { module.runIncrementalBackupNow() }.getOrElse { return Result.retry() }
        return if (uploaded >= 0) Result.success() else Result.retry()
    }

    companion object {
        const val PERIODIC_WORK_NAME = "droidlink_scheduled_nightly_backup"
        const val ONE_TIME_WORK_NAME = "droidlink_scheduled_backup_immediate"
        const val KEY_IGNORE_WINDOW = "ignore_window"
    }
}

object ScheduledBackupBridge {
    @Volatile
    private var module: ScheduledBackupModule? = null

    fun attach(m: ScheduledBackupModule) {
        module = m
    }

    fun moduleOrNull(): ScheduledBackupModule? = module
}

/**
 * Phase 3 (#19): Automated Nightly Photo & Folder Backup using WorkManager + Room hashed manifest
 * uploading only new/modified files into organized `YYYY/MM` folders on macOS via the Phase 1 chunked engine.
 */
class ScheduledBackupModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val manifestDao: BackupManifestDao = DroidLinkProductivityDatabase.getInstance(context).backupManifestDao(),
    var uploadViaChunkedEngine: (suspend (File, String, String) -> Boolean)? = null
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.SCHEDULED_BACKUP_CONFIG,
        MessageTypes.SCHEDULED_BACKUP_MANIFEST_SYNC
    )

    private val _status = MutableStateFlow(
        ScheduledBackupStatus(
            config = loadConfig(),
            lastRunTimestampMs = prefs.getLong(KEY_LAST_RUN_MS, 0L).takeIf { it > 0L }
        )
    )
    val status: StateFlow<ScheduledBackupStatus> = _status.asStateFlow()

    init {
        ScheduledBackupBridge.attach(this)
        scope.launch {
            manifestDao.observeAll().collect { entries ->
                _status.value = _status.value.copy(backedUpCount = entries.size)
            }
        }
    }

    fun updateConfig(config: ScheduledBackupConfigPayload, syncToPeer: Boolean = true) {
        val enforced = config.copy(
            windowStartHour = config.windowStartHour.coerceIn(0, 23),
            windowStartMinute = config.windowStartMinute.coerceIn(0, 59),
            windowEndHour = config.windowEndHour.coerceIn(0, 23),
            windowEndMinute = config.windowEndMinute.coerceIn(0, 59)
        )
        persistConfig(enforced)
        _status.value = _status.value.copy(
            config = enforced,
            statusMessage = if (enforced.enabled) {
                String.format(
                    Locale.US,
                    "Armed: %02d:%02d–%02d:%02d (Wi-Fi + Charging)",
                    enforced.windowStartHour,
                    enforced.windowStartMinute,
                    enforced.windowEndHour,
                    enforced.windowEndMinute
                )
            } else {
                "Scheduled nightly backup disabled"
            }
        )
        scheduleOrCancelWork(enforced)
        if (syncToPeer) {
            scope.launch {
                router.send(
                    type = MessageTypes.SCHEDULED_BACKUP_CONFIG,
                    payload = enforced,
                    serializer = ScheduledBackupConfigPayload.serializer()
                )
            }
        }
    }

    fun buildPeriodicWorkRequest(config: ScheduledBackupConfigPayload): PeriodicWorkRequest {
        val constraints = BackupScheduleWindow.buildStrictWorkConstraints(config)
        return PeriodicWorkRequestBuilder<ScheduledBackupWorker>(1, TimeUnit.HOURS)
            .setConstraints(constraints)
            .addTag(WORK_TAG)
            .build()
    }

    fun buildImmediateWorkRequest(config: ScheduledBackupConfigPayload): OneTimeWorkRequest {
        val constraints = BackupScheduleWindow.buildStrictWorkConstraints(config)
        return OneTimeWorkRequestBuilder<ScheduledBackupWorker>()
            .setConstraints(constraints)
            .addTag(WORK_TAG)
            .build()
    }

    private fun scheduleOrCancelWork(config: ScheduledBackupConfigPayload) {
        runCatching {
            val wm = WorkManager.getInstance(appContext)
            if (config.enabled) {
                wm.enqueueUniquePeriodicWork(
                    ScheduledBackupWorker.PERIODIC_WORK_NAME,
                    ExistingPeriodicWorkPolicy.UPDATE,
                    buildPeriodicWorkRequest(config)
                )
            } else {
                wm.cancelUniqueWork(ScheduledBackupWorker.PERIODIC_WORK_NAME)
            }
        }
    }

    fun enqueueManualBackupRun() {
        runCatching {
            val wm = WorkManager.getInstance(appContext)
            val req = OneTimeWorkRequestBuilder<ScheduledBackupWorker>()
                .setConstraints(BackupScheduleWindow.buildStrictWorkConstraints(_status.value.config))
                .setInputData(androidx.work.workDataOf(ScheduledBackupWorker.KEY_IGNORE_WINDOW to true))
                .addTag(WORK_TAG)
                .build()
            wm.enqueueUniqueWork(
                ScheduledBackupWorker.ONE_TIME_WORK_NAME,
                ExistingWorkPolicy.KEEP,
                req
            )
        }
    }

    /**
     * Filters candidate files against the Room SHA-256 manifest, returning ONLY new or modified items.
     */
    suspend fun filterUnbackedUpCandidates(candidates: List<BackupCandidateFile>): List<BackupCandidateFile> {
        val result = mutableListOf<BackupCandidateFile>()
        for (c in candidates) {
            val byKey = manifestDao.getByMediaKey(c.mediaKey)
            if (byKey != null && byKey.sha256 == c.sha256 && byKey.sizeBytes == c.sizeBytes) {
                continue
            }
            val byHash = manifestDao.getByHash(c.sha256)
            if (byHash != null && byHash.sizeBytes == c.sizeBytes) {
                continue
            }
            result.add(c)
        }
        return result
    }

    suspend fun processCandidates(candidates: List<BackupCandidateFile>): Int {
        _status.value = _status.value.copy(isRunning = true, statusMessage = "Scanning backup manifest…")
        val pending = filterUnbackedUpCandidates(candidates)
        var uploaded = 0
        for (item in pending) {
            val relativePath = BackupScheduleWindow.formatYearMonthRelativePath(item.modifiedMs, item.fileName)
            val ok = uploadViaChunkedEngine?.invoke(item.sourceFile, item.mimeType, relativePath) ?: false
            if (ok) {
                uploaded++
                manifestDao.upsert(
                    BackupManifestEntity(
                        mediaKey = item.mediaKey,
                        fileName = item.fileName,
                        relativePath = relativePath,
                        sha256 = item.sha256,
                        sizeBytes = item.sizeBytes,
                        modifiedMs = item.modifiedMs,
                        backedUpAtMs = System.currentTimeMillis()
                    )
                )
            }
        }
        val now = System.currentTimeMillis()
        prefs.edit().putLong(KEY_LAST_RUN_MS, now).apply()
        val totalCount = manifestDao.count()
        _status.value = _status.value.copy(
            isRunning = false,
            backedUpCount = totalCount,
            lastRunTimestampMs = now,
            lastUploadedInRun = uploaded,
            statusMessage = "Backed up $uploaded new item(s) • $totalCount total"
        )
        syncManifestToPeer()
        return uploaded
    }

    suspend fun runIncrementalBackupNow(maxItems: Int = 50): Int {
        val candidates = scanMediaCandidates(maxItems)
        return processCandidates(candidates)
    }

    suspend fun syncManifestToPeer(targetDeviceId: String? = null) {
        val entries = manifestDao.getAll().take(200).map { it.toWire() }
        router.send(
            type = MessageTypes.SCHEDULED_BACKUP_MANIFEST_SYNC,
            payload = ScheduledBackupManifestSyncPayload(
                entries = entries,
                totalBackedUpCount = manifestDao.count(),
                lastRunTimestampMs = _status.value.lastRunTimestampMs
            ),
            serializer = ScheduledBackupManifestSyncPayload.serializer(),
            targetDeviceId = targetDeviceId
        )
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.SCHEDULED_BACKUP_CONFIG -> {
                val cfg = ProtocolCodec.decodePayload(envelope, ScheduledBackupConfigPayload.serializer())
                updateConfig(cfg, syncToPeer = false)
            }
            MessageTypes.SCHEDULED_BACKUP_MANIFEST_SYNC -> {
                val remote = ProtocolCodec.decodePayload(envelope, ScheduledBackupManifestSyncPayload.serializer())
                if (remote.entries.isNotEmpty()) {
                    manifestDao.upsertAll(
                        remote.entries.map {
                            BackupManifestEntity(
                                mediaKey = it.mediaKey,
                                fileName = it.fileName,
                                relativePath = it.relativePath,
                                sha256 = it.sha256,
                                sizeBytes = it.sizeBytes,
                                modifiedMs = it.modifiedMs,
                                backedUpAtMs = it.backedUpAtMs
                            )
                        }
                    )
                }
            }
        }
    }

    private fun scanMediaCandidates(maxItems: Int): List<BackupCandidateFile> {
        if (!_status.value.config.includePhotos) return emptyList()
        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.READ_MEDIA_IMAGES) != PackageManager.PERMISSION_GRANTED) {
            return emptyList()
        }
        val list = mutableListOf<BackupCandidateFile>()
        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.MIME_TYPE,
            MediaStore.Images.Media.SIZE,
            MediaStore.Images.Media.DATE_MODIFIED,
            MediaStore.Images.Media.DATE_TAKEN
        )
        val stageDir = File(appContext.cacheDir, "backup_stage").apply { mkdirs() }
        runCatching {
            appContext.contentResolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                projection,
                null,
                null,
                "${MediaStore.Images.Media.DATE_MODIFIED} DESC"
            )?.use { cursor ->
                val idCol = cursor.getColumnIndex(MediaStore.Images.Media._ID)
                val nameCol = cursor.getColumnIndex(MediaStore.Images.Media.DISPLAY_NAME)
                val mimeCol = cursor.getColumnIndex(MediaStore.Images.Media.MIME_TYPE)
                val sizeCol = cursor.getColumnIndex(MediaStore.Images.Media.SIZE)
                val modCol = cursor.getColumnIndex(MediaStore.Images.Media.DATE_MODIFIED)
                val takenCol = cursor.getColumnIndex(MediaStore.Images.Media.DATE_TAKEN)

                while (cursor.moveToNext() && list.size < maxItems) {
                    val id = if (idCol >= 0) cursor.getString(idCol) else continue
                    val name = if (nameCol >= 0) cursor.getString(nameCol).orEmpty().ifBlank { "IMG_$id.jpg" } else "IMG_$id.jpg"
                    val mime = if (mimeCol >= 0) cursor.getString(mimeCol).orEmpty().ifBlank { "image/jpeg" } else "image/jpeg"
                    val size = if (sizeCol >= 0) cursor.getLong(sizeCol) else 0L
                    if (size <= 0L) continue
                    val taken = if (takenCol >= 0) cursor.getLong(takenCol) else 0L
                    val mod = if (modCol >= 0) cursor.getLong(modCol) * 1000L else System.currentTimeMillis()
                    val ts = if (taken > 0L) taken else mod

                    val uri = Uri.withAppendedPath(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
                    val staged = File(stageDir, "${id}_$name")
                    val digest = MessageDigest.getInstance("SHA-256")
                    val copied = runCatching {
                        appContext.contentResolver.openInputStream(uri)?.use { input ->
                            staged.outputStream().use { output ->
                                val buf = ByteArray(16 * 1024)
                                while (true) {
                                    val n = input.read(buf)
                                    if (n <= 0) break
                                    digest.update(buf, 0, n)
                                    output.write(buf, 0, n)
                                }
                            }
                        }
                        true
                    }.getOrDefault(false)

                    if (copied && staged.exists()) {
                        val sha = digest.digest().joinToString("") { "%02x".format(it) }
                        list.add(
                            BackupCandidateFile(
                                mediaKey = "media_$id",
                                fileName = name,
                                mimeType = mime,
                                sizeBytes = staged.length(),
                                modifiedMs = ts,
                                sha256 = sha,
                                sourceFile = staged
                            )
                        )
                    }
                }
            }
        }
        return list
    }

    private fun loadConfig(): ScheduledBackupConfigPayload = ScheduledBackupConfigPayload(
        enabled = prefs.getBoolean(KEY_ENABLED, false),
        windowStartHour = prefs.getInt(KEY_START_HOUR, 23),
        windowStartMinute = prefs.getInt(KEY_START_MIN, 0),
        windowEndHour = prefs.getInt(KEY_END_HOUR, 6),
        windowEndMinute = prefs.getInt(KEY_END_MIN, 0),
        wifiOnly = prefs.getBoolean(KEY_WIFI_ONLY, true),
        requiresCharging = prefs.getBoolean(KEY_CHARGING, true),
        includePhotos = prefs.getBoolean(KEY_PHOTOS, true),
        includeFolders = prefs.getBoolean(KEY_FOLDERS, true)
    )

    private fun persistConfig(c: ScheduledBackupConfigPayload) {
        prefs.edit()
            .putBoolean(KEY_ENABLED, c.enabled)
            .putInt(KEY_START_HOUR, c.windowStartHour)
            .putInt(KEY_START_MIN, c.windowStartMinute)
            .putInt(KEY_END_HOUR, c.windowEndHour)
            .putInt(KEY_END_MIN, c.windowEndMinute)
            .putBoolean(KEY_WIFI_ONLY, c.wifiOnly)
            .putBoolean(KEY_CHARGING, c.requiresCharging)
            .putBoolean(KEY_PHOTOS, c.includePhotos)
            .putBoolean(KEY_FOLDERS, c.includeFolders)
            .apply()
    }

    companion object {
        private const val PREFS_NAME = "droidlink_scheduled_backup_v3"
        private const val WORK_TAG = "droidlink_scheduled_backup"
        private const val KEY_ENABLED = "enabled"
        private const val KEY_START_HOUR = "start_hour"
        private const val KEY_START_MIN = "start_min"
        private const val KEY_END_HOUR = "end_hour"
        private const val KEY_END_MIN = "end_min"
        private const val KEY_WIFI_ONLY = "wifi_only"
        private const val KEY_CHARGING = "requires_charging"
        private const val KEY_PHOTOS = "include_photos"
        private const val KEY_FOLDERS = "include_folders"
        private const val KEY_LAST_RUN_MS = "last_run_ms"
    }
}
