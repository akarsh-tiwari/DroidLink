package com.droidlink.app.transfer

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Base64
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.ScreenshotConfigPayload
import com.droidlink.app.protocol.ScreenshotPushPayload
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Collections

/**
 * Pure filter + debounce helper for Android Screenshots detection so unit tests can verify
 * strict Screenshots directory matching and duplicate suppression without MediaStore side effects.
 */
class ScreenshotDetectionFilter(
    private val debounceWindowMs: Long = 1_500L
) {
    private val recentIds = Collections.synchronizedMap(LinkedHashMap<String, Long>())
    private var lastAcceptedTimestampMs: Long = 0L
    private var lastAcceptedFileName: String? = null

    fun isScreenshotPath(relativePath: String?, bucketName: String?, displayName: String?, fullPath: String? = null): Boolean {
        val rel = relativePath?.lowercase().orEmpty()
        val bucket = bucketName?.lowercase().orEmpty()
        val full = fullPath?.lowercase().orEmpty()
        val name = displayName?.lowercase().orEmpty()

        val inScreenshotsDir = rel.contains("screenshots") ||
            bucket == "screenshots" ||
            full.contains("/screenshots/") ||
            full.contains("\\screenshots\\")

        if (!inScreenshotsDir) return false
        if (name.startsWith(".pending-")) return false
        return true
    }

    @Synchronized
    fun shouldDispatch(mediaId: String, fileName: String, nowMs: Long): Boolean {
        val prevSeen = recentIds[mediaId]
        if (prevSeen != null && (nowMs - prevSeen) < 60_000L) {
            return false
        }
        if (fileName == lastAcceptedFileName && (nowMs - lastAcceptedTimestampMs) < debounceWindowMs) {
            return false
        }
        recentIds[mediaId] = nowMs
        if (recentIds.size > 64) {
            val oldest = recentIds.keys.firstOrNull()
            if (oldest != null) recentIds.remove(oldest)
        }
        lastAcceptedFileName = fileName
        lastAcceptedTimestampMs = nowMs
        return true
    }
}

/**
 * Phase 3 (#16): Monitors MediaStore.Images via ContentObserver strictly filtered for the
 * Screenshots directory, debounces duplicates, and automatically pushes new screenshots to macOS
 * with preview thumbnail + optional full file transfer and clipboard auto-copy flag.
 */
class ScreenshotAutoPushModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    var onPushFullScreenshotFile: (suspend (File, String) -> String?)? = null
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    val filter = ScreenshotDetectionFilter()

    override val handledTypes: Set<String> = setOf(
        MessageTypes.SCREENSHOT_CONFIG
    )

    private val _config = MutableStateFlow(
        ScreenshotConfigPayload(
            enabled = prefs.getBoolean(KEY_ENABLED, true),
            autoCopyToClipboard = prefs.getBoolean(KEY_AUTO_COPY, true)
        )
    )
    val config: StateFlow<ScreenshotConfigPayload> = _config.asStateFlow()

    private val _lastPushedScreenshot = MutableStateFlow<ScreenshotPushPayload?>(null)
    val lastPushedScreenshot: StateFlow<ScreenshotPushPayload?> = _lastPushedScreenshot.asStateFlow()

    private var observer: ContentObserver? = null
    private var pendingDebounceJob: Job? = null

    val isObserverRegistered: Boolean
        get() = observer != null

    /**
     * `[OPT-6]` Registers MediaStore screenshot observer ONLY while connected to a Mac,
     * eliminating idle MediaStore wakeups when disconnected.
     */
    fun onConnectionStateChanged(connected: Boolean) {
        if (connected && _config.value.enabled) {
            startMonitoring()
        } else {
            stopMonitoring()
        }
    }

    fun startMonitoring() {
        if (observer != null) return
        val obs = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean, uri: Uri?) {
                if (!_config.value.enabled) return
                pendingDebounceJob?.cancel()
                pendingDebounceJob = scope.launch {
                    delay(900L) // Allow system screenshot writer to finish flushing file bytes
                    inspectLatestScreenshot(uri)
                }
            }
        }
        runCatching {
            appContext.contentResolver.registerContentObserver(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                true,
                obs
            )
            observer = obs
        }
    }

    fun stopMonitoring() {
        pendingDebounceJob?.cancel()
        observer?.let { runCatching { appContext.contentResolver.unregisterContentObserver(it) } }
        observer = null
    }

    fun updateConfig(enabled: Boolean = _config.value.enabled, autoCopyToClipboard: Boolean = _config.value.autoCopyToClipboard, syncToPeer: Boolean = true) {
        val next = ScreenshotConfigPayload(enabled = enabled, autoCopyToClipboard = autoCopyToClipboard)
        _config.value = next
        prefs.edit()
            .putBoolean(KEY_ENABLED, enabled)
            .putBoolean(KEY_AUTO_COPY, autoCopyToClipboard)
            .apply()
        if (syncToPeer) {
            scope.launch {
                router.send(
                    type = MessageTypes.SCREENSHOT_CONFIG,
                    payload = next,
                    serializer = ScreenshotConfigPayload.serializer()
                )
            }
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        if (envelope.type == MessageTypes.SCREENSHOT_CONFIG) {
            val cfg = ProtocolCodec.decodePayload(envelope, ScreenshotConfigPayload.serializer())
            updateConfig(enabled = cfg.enabled, autoCopyToClipboard = cfg.autoCopyToClipboard, syncToPeer = false)
        }
    }

    private suspend fun inspectLatestScreenshot(changedUri: Uri?) {
        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.READ_MEDIA_IMAGES) != PackageManager.PERMISSION_GRANTED) {
            return
        }
        val queryUri = if (changedUri != null && changedUri.toString().startsWith(MediaStore.Images.Media.EXTERNAL_CONTENT_URI.toString())) {
            changedUri
        } else {
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        }

        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.MIME_TYPE,
            MediaStore.Images.Media.SIZE,
            MediaStore.Images.Media.DATE_ADDED,
            MediaStore.Images.Media.RELATIVE_PATH,
            MediaStore.Images.Media.BUCKET_DISPLAY_NAME,
            MediaStore.Images.Media.IS_PENDING
        )

        runCatching {
            appContext.contentResolver.query(
                queryUri,
                projection,
                null,
                null,
                "${MediaStore.Images.Media.DATE_ADDED} DESC"
            )?.use { cursor ->
                if (!cursor.moveToFirst()) return
                val idCol = cursor.getColumnIndex(MediaStore.Images.Media._ID)
                val nameCol = cursor.getColumnIndex(MediaStore.Images.Media.DISPLAY_NAME)
                val mimeCol = cursor.getColumnIndex(MediaStore.Images.Media.MIME_TYPE)
                val sizeCol = cursor.getColumnIndex(MediaStore.Images.Media.SIZE)
                val dateCol = cursor.getColumnIndex(MediaStore.Images.Media.DATE_ADDED)
                val relCol = cursor.getColumnIndex(MediaStore.Images.Media.RELATIVE_PATH)
                val bucketCol = cursor.getColumnIndex(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)
                val pendingCol = cursor.getColumnIndex(MediaStore.Images.Media.IS_PENDING)

                val isPending = if (pendingCol >= 0) cursor.getInt(pendingCol) == 1 else false
                if (isPending) return

                val mediaId = if (idCol >= 0) cursor.getString(idCol) else return
                val fileName = if (nameCol >= 0) cursor.getString(nameCol).orEmpty() else "screenshot.png"
                val mime = if (mimeCol >= 0) cursor.getString(mimeCol).orEmpty().ifBlank { "image/png" } else "image/png"
                val size = if (sizeCol >= 0) cursor.getLong(sizeCol) else 0L
                val dateAddedSec = if (dateCol >= 0) cursor.getLong(dateCol) else (System.currentTimeMillis() / 1000L)
                val relPath = if (relCol >= 0) cursor.getString(relCol) else null
                val bucket = if (bucketCol >= 0) cursor.getString(bucketCol) else null

                if (size <= 0L) return
                val now = System.currentTimeMillis()
                // Ignore historical images older than 45 seconds
                if (now - (dateAddedSec * 1000L) > 45_000L) return
                if (!filter.isScreenshotPath(relPath, bucket, fileName)) return
                if (!filter.shouldDispatch(mediaId, fileName, now)) return

                val itemUri = Uri.withAppendedPath(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, mediaId)
                pushScreenshotUri(mediaId, itemUri, fileName, mime, size, dateAddedSec * 1000L)
            }
        }
    }

    internal suspend fun pushScreenshotUri(
        screenshotId: String,
        uri: Uri,
        fileName: String,
        mimeType: String,
        sizeBytes: Long,
        timestampMs: Long
    ) {
        val rawBytes = runCatching {
            appContext.contentResolver.openInputStream(uri)?.use { it.readBytes() }
        }.getOrNull() ?: return

        val previewBase64 = createPreviewBase64(rawBytes)
        val inlineImageBase64 = if (rawBytes.size <= MAX_INLINE_IMAGE_BYTES) {
            Base64.encodeToString(rawBytes, Base64.NO_WRAP)
        } else null

        var transferId: String? = null
        if (inlineImageBase64 == null) {
            val cacheFile = File(appContext.cacheDir, "screenshot_${screenshotId}_$fileName")
            cacheFile.writeBytes(rawBytes)
            transferId = onPushFullScreenshotFile?.invoke(cacheFile, mimeType)
        }

        val payload = ScreenshotPushPayload(
            screenshotId = screenshotId,
            fileName = fileName,
            mimeType = mimeType,
            sizeBytes = rawBytes.size.toLong().coerceAtLeast(sizeBytes),
            timestampMs = timestampMs,
            previewBase64 = previewBase64,
            imageBase64 = inlineImageBase64,
            transferId = transferId,
            autoCopyToClipboard = _config.value.autoCopyToClipboard
        )
        _lastPushedScreenshot.value = payload
        router.send(
            type = MessageTypes.SCREENSHOT_PUSH,
            payload = payload,
            serializer = ScreenshotPushPayload.serializer()
        )
    }

    private fun createPreviewBase64(rawBytes: ByteArray): String? = runCatching {
        val bitmap = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size) ?: return null
        val maxDim = 480f
        val scale = minOf(1f, maxDim / maxOf(bitmap.width, bitmap.height).coerceAtLeast(1))
        val scaled = Bitmap.createScaledBitmap(
            bitmap,
            (bitmap.width * scale).toInt().coerceAtLeast(1),
            (bitmap.height * scale).toInt().coerceAtLeast(1),
            true
        )
        val out = ByteArrayOutputStream()
        scaled.compress(Bitmap.CompressFormat.JPEG, 78, out)
        Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
    }.getOrNull()

    companion object {
        private const val PREFS_NAME = "droidlink_screenshot_autopush_v3"
        private const val KEY_ENABLED = "enabled"
        private const val KEY_AUTO_COPY = "auto_copy"
        private const val MAX_INLINE_IMAGE_BYTES = 1_400_000 // 1.4 MB fits comfortably under 2 MB WS frame limit
    }
}
