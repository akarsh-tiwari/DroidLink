package com.droidlink.app.transfer

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.database.ContentObserver
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.FileAcceptPayload
import com.droidlink.app.protocol.FileCompletePayload
import com.droidlink.app.protocol.FileOfferPayload
import com.droidlink.app.protocol.FileProgressPayload
import com.droidlink.app.protocol.FileRejectPayload
import com.droidlink.app.protocol.FolderSyncDiffPayload
import com.droidlink.app.protocol.FolderSyncFileEntry
import com.droidlink.app.protocol.FolderSyncManifestPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.OpenLinkPayload
import com.droidlink.app.protocol.PhotoBackupAckPayload
import com.droidlink.app.protocol.PhotoBackupOfferPayload
import com.droidlink.app.protocol.PhotoBackupRequestPayload
import com.droidlink.app.protocol.PhotoBackupStatusPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

data class AndroidTransferProgress(
    val transferId: String,
    val fileName: String,
    val direction: String,
    val bytesTransferred: Long,
    val totalBytes: Long,
    val speedMBps: Double,
    val etaSeconds: Double?,
    val status: String,
    val errorMessage: String? = null
)

enum class SyncConflictPolicy {
    KEEP_NEWEST,
    KEEP_BOTH_RENAMED,
    PREFER_ANDROID,
    PREFER_MAC
}

data class FolderSyncPlan(
    val pullFromRemotePaths: List<String>,
    val pushToRemotePaths: List<String>,
    val conflictRenameLocalPaths: List<String>,
    val skippedIdenticalCount: Int
)

/**
 * Pure SHA-256 delta-deduplication and deterministic conflict planner for Two-Way Folder Sync.
 * Identical SHA-256 files are always skipped regardless of filesystem timestamp skew.
 */
object FolderSyncPlanner {

    fun plan(
        localEntries: List<FolderSyncFileEntry>,
        remoteEntries: List<FolderSyncFileEntry>,
        policy: SyncConflictPolicy = SyncConflictPolicy.KEEP_NEWEST
    ): FolderSyncPlan {
        val localByPath = localEntries.filterNot { it.deleted }.associateBy { it.relativePath }
        val remoteByPath = remoteEntries.filterNot { it.deleted }.associateBy { it.relativePath }
        val allPaths = (localByPath.keys + remoteByPath.keys).sorted()

        val pullPaths = mutableListOf<String>()
        val pushPaths = mutableListOf<String>()
        val renameConflictPaths = mutableListOf<String>()
        var skippedIdentical = 0

        for (path in allPaths) {
            val local = localByPath[path]
            val remote = remoteByPath[path]
            when {
                local == null && remote != null -> {
                    pullPaths.add(path)
                }
                local != null && remote == null -> {
                    pushPaths.add(path)
                }
                local != null && remote != null -> {
                    val identicalHash = local.sha256.isNotBlank() &&
                        remote.sha256.isNotBlank() &&
                        local.sha256.equals(remote.sha256, ignoreCase = true)
                    if (identicalHash) {
                        skippedIdentical++
                    } else {
                        when (policy) {
                            SyncConflictPolicy.KEEP_NEWEST -> {
                                if (remote.modifiedMs >= local.modifiedMs) {
                                    pullPaths.add(path)
                                } else {
                                    pushPaths.add(path)
                                }
                            }
                            SyncConflictPolicy.KEEP_BOTH_RENAMED -> {
                                renameConflictPaths.add(path)
                                pullPaths.add(path)
                            }
                            SyncConflictPolicy.PREFER_ANDROID -> {
                                pushPaths.add(path)
                            }
                            SyncConflictPolicy.PREFER_MAC -> {
                                pullPaths.add(path)
                            }
                        }
                    }
                }
            }
        }

        return FolderSyncPlan(
            pullFromRemotePaths = pullPaths,
            pushToRemotePaths = pushPaths,
            conflictRenameLocalPaths = renameConflictPaths,
            skippedIdenticalCount = skippedIdentical
        )
    }

    fun buildConflictCopyPath(
        relativePath: String,
        originTag: String = "android",
        timestampMs: Long = System.currentTimeMillis()
    ): String {
        val slashIdx = relativePath.lastIndexOf('/')
        val dir = if (slashIdx >= 0) relativePath.substring(0, slashIdx + 1) else ""
        val fileName = if (slashIdx >= 0) relativePath.substring(slashIdx + 1) else relativePath
        val dotIdx = fileName.lastIndexOf('.')
        val stem = if (dotIdx > 0) fileName.substring(0, dotIdx) else fileName
        val ext = if (dotIdx > 0) fileName.substring(dotIdx) else ""
        return "${dir}${stem}_conflict_${originTag}_${timestampMs}${ext}"
    }
}

/**
 * Android AirDrop-grade File Transfer, Auto Photo Backup (MediaStore watcher on Wi-Fi),
 * Two-Way Folder Sync, and 1-Click Open Link/Text handler.
 */
class FileAndFolderSyncModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val macHostProvider: () -> String?,
    private val socketFactoryProvider: (() -> javax.net.ssl.SSLSocketFactory)? = null,
    private val fallbackHostsProvider: () -> List<String> = { emptyList() }
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.FILE_OFFER,
        MessageTypes.FILE_ACCEPT,
        MessageTypes.FILE_REJECT,
        MessageTypes.FILE_COMPLETE,
        MessageTypes.FOLDER_SYNC_MANIFEST,
        MessageTypes.FOLDER_SYNC_DIFF,
        MessageTypes.PHOTO_BACKUP_REQUEST,
        MessageTypes.PHOTO_BACKUP_ACK,
        MessageTypes.OPEN_LINK
    )

    private val _transfers = MutableStateFlow<List<AndroidTransferProgress>>(emptyList())
    val transfers: StateFlow<List<AndroidTransferProgress>> = _transfers.asStateFlow()

    @Volatile
    var autoPhotoBackupEnabled: Boolean = true

    @Volatile
    var photoBackupWifiOnly: Boolean = true

    @Volatile
    var autoAcceptTrustedMac: Boolean = true

    @Volatile
    var conflictPolicy: SyncConflictPolicy = SyncConflictPolicy.KEEP_NEWEST

    private val syncFolder = File(
        appContext.getExternalFilesDir(Environment.DIRECTORY_DOCUMENTS),
        "DroidLinkSync"
    ).apply { mkdirs() }

    private val pendingOutgoingFiles = ConcurrentHashMap<String, Pair<() -> InputStream?, Long>>()
    private val pendingPhotoMediaIds = ConcurrentHashMap<String, String>()
    private val backedUpMediaIds: MutableSet<String> =
        prefs.getStringSet(KEY_BACKED_UP_IDS, emptySet())?.toMutableSet() ?: mutableSetOf()

    private var mediaObserver: ContentObserver? = null

    val isMediaObserverRegistered: Boolean
        get() = mediaObserver != null

    /**
     * `[OPT-6]` Registers MediaStore photo backup observer strictly while connected to a Mac,
     * eliminating background MediaStore wakeups while disconnected.
     */
    fun onConnectionStateChanged(connected: Boolean) {
        if (connected && autoPhotoBackupEnabled) {
            startAutoPhotoBackupObserver()
        } else {
            stopAutoPhotoBackupObserver()
        }
    }

    fun startAutoPhotoBackupObserver() {
        if (mediaObserver != null) return
        val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) {
                super.onChange(selfChange)
                if (autoPhotoBackupEnabled) {
                    scope.launch { scanAndBackupNewPhotos(maxItems = 20) }
                }
            }
        }
        runCatching {
            appContext.contentResolver.registerContentObserver(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                true,
                observer
            )
            mediaObserver = observer
        }
    }

    fun stopAutoPhotoBackupObserver() {
        mediaObserver?.let { runCatching { appContext.contentResolver.unregisterContentObserver(it) } }
        mediaObserver = null
    }

    // MARK: - Outgoing Send File / Open Link / Folder Sync

    fun sendUriToMac(uri: Uri, fileName: String, mimeType: String, sizeBytes: Long, relativePath: String? = null) {
        scope.launch {
            val transferId = UUID.randomUUID().toString()
            val sha = computeStreamSha256 { appContext.contentResolver.openInputStream(uri) }
            pendingOutgoingFiles[transferId] = ({ appContext.contentResolver.openInputStream(uri) } to sizeBytes)

            upsertProgress(
                AndroidTransferProgress(
                    transferId = transferId,
                    fileName = fileName,
                    direction = "outgoing",
                    bytesTransferred = 0,
                    totalBytes = sizeBytes,
                    speedMBps = 0.0,
                    etaSeconds = null,
                    status = "pending"
                )
            )

            router.send(
                type = MessageTypes.FILE_OFFER,
                payload = FileOfferPayload(
                    transferId = transferId,
                    fileName = fileName,
                    relativePath = relativePath,
                    mimeType = mimeType,
                    sizeBytes = sizeBytes,
                    sha256 = sha,
                    filePort = DroidLinkPorts.FILE_PORT,
                    batchId = null
                ),
                serializer = FileOfferPayload.serializer()
            )
        }
    }

    fun openLinkOnMac(urlOrText: String, title: String? = null) {
        scope.launch {
            router.send(
                type = MessageTypes.OPEN_LINK,
                payload = OpenLinkPayload(url = urlOrText, title = title, openInBackground = false),
                serializer = OpenLinkPayload.serializer()
            )
        }
    }

    // MARK: - DroidLinkFeatureModule

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.FILE_ACCEPT -> {
                val accept = ProtocolCodec.decodePayload(envelope, FileAcceptPayload.serializer())
                streamFileToMac(accept.transferId)
            }

            MessageTypes.FILE_REJECT -> {
                val rej = ProtocolCodec.decodePayload(envelope, FileRejectPayload.serializer())
                pendingOutgoingFiles.remove(rej.transferId)
                updateStatus(rej.transferId, "rejected")
            }

            MessageTypes.FILE_COMPLETE -> {
                val done = ProtocolCodec.decodePayload(envelope, FileCompletePayload.serializer())
                updateStatus(done.transferId, if (done.success) "completed" else "failed")
                pendingOutgoingFiles.remove(done.transferId)
                if (done.success) {
                    pendingPhotoMediaIds.remove(done.transferId)?.let { mediaId ->
                        markPhotoBackedUp(mediaId)
                    }
                }
            }

            MessageTypes.FILE_OFFER -> {
                val offer = ProtocolCodec.decodePayload(envelope, FileOfferPayload.serializer())
                if (autoAcceptTrustedMac) {
                    router.send(
                        type = MessageTypes.FILE_ACCEPT,
                        payload = FileAcceptPayload(transferId = offer.transferId, resumeOffset = 0),
                        serializer = FileAcceptPayload.serializer(),
                        targetDeviceId = envelope.deviceId
                    )
                }
            }

            MessageTypes.PHOTO_BACKUP_REQUEST -> {
                val req = ProtocolCodec.decodePayload(envelope, PhotoBackupRequestPayload.serializer())
                scanAndBackupNewPhotos(sinceTimestamp = req.sinceTimestamp, maxItems = req.maxItems)
            }

            MessageTypes.PHOTO_BACKUP_ACK -> {
                val ack = ProtocolCodec.decodePayload(envelope, PhotoBackupAckPayload.serializer())
                if (ack.alreadyExists) {
                    markPhotoBackedUp(ack.mediaId)
                    pendingOutgoingFiles.remove(ack.transferId)
                    pendingPhotoMediaIds.remove(ack.transferId)
                } else if (ack.accepted) {
                    streamFileToMac(ack.transferId)
                }
            }

            MessageTypes.FOLDER_SYNC_MANIFEST -> {
                val remote = ProtocolCodec.decodePayload(envelope, FolderSyncManifestPayload.serializer())
                handleRemoteSyncManifest(remote, requesterDeviceId = envelope.deviceId)
            }

            MessageTypes.FOLDER_SYNC_DIFF -> {
                val diff = ProtocolCodec.decodePayload(envelope, FolderSyncDiffPayload.serializer())
                for (relPath in diff.requestedPaths) {
                    val file = File(syncFolder, relPath)
                    if (file.exists() && file.isFile) {
                        queueLocalFileOffer(file, relPath, batchId = diff.syncRootId, targetDeviceId = envelope.deviceId)
                    }
                }
            }

            MessageTypes.OPEN_LINK -> {
                val req = ProtocolCodec.decodePayload(envelope, OpenLinkPayload.serializer())
                openLinkOrCopyLocally(req.url)
            }
        }
    }

    // MARK: - Auto Photo Backup (MediaStore -> Mac Wi-Fi Backup)

    suspend fun scanAndBackupNewPhotos(sinceTimestamp: Long? = null, maxItems: Int = 50) {
        if (!autoPhotoBackupEnabled) return
        if (photoBackupWifiOnly && !isOnWifi()) return

        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.MIME_TYPE,
            MediaStore.Images.Media.SIZE,
            MediaStore.Images.Media.DATE_TAKEN,
            MediaStore.Images.Media.BUCKET_DISPLAY_NAME
        )

        val selection = if (sinceTimestamp != null) "${MediaStore.Images.Media.DATE_TAKEN} > ?" else null
        val args = if (sinceTimestamp != null) arrayOf(sinceTimestamp.toString()) else null
        var offeredCount = 0

        appContext.contentResolver.query(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            projection,
            selection,
            args,
            "${MediaStore.Images.Media.DATE_ADDED} DESC"
        )?.use { cursor ->
            val idCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
            val nameCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)
            val mimeCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.MIME_TYPE)
            val sizeCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.SIZE)
            val takenCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_TAKEN)
            val bucketCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)

            while (cursor.moveToNext() && offeredCount < maxItems) {
                val id = cursor.getLong(idCol)
                val mediaId = id.toString()
                if (mediaId in backedUpMediaIds) continue

                val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
                val name = cursor.getString(nameCol) ?: "IMG_$id.jpg"
                val mime = cursor.getString(mimeCol) ?: "image/jpeg"
                val size = cursor.getLong(sizeCol)
                val takenAt = cursor.getLong(takenCol).takeIf { it > 0 } ?: System.currentTimeMillis()
                val bucket = cursor.getString(bucketCol) ?: "Camera"
                val sha = computeStreamSha256 { appContext.contentResolver.openInputStream(uri) }
                if (sha.isBlank()) continue

                val transferId = UUID.randomUUID().toString()
                pendingOutgoingFiles[transferId] = ({ appContext.contentResolver.openInputStream(uri) } to size)
                pendingPhotoMediaIds[transferId] = mediaId

                router.send(
                    type = MessageTypes.PHOTO_BACKUP_OFFER,
                    payload = PhotoBackupOfferPayload(
                        mediaId = mediaId,
                        transferId = transferId,
                        fileName = name,
                        mimeType = mime,
                        sizeBytes = size,
                        takenAt = takenAt,
                        sha256 = sha,
                        bucketName = bucket
                    ),
                    serializer = PhotoBackupOfferPayload.serializer()
                )
                offeredCount++
            }
        }

        router.send(
            type = MessageTypes.PHOTO_BACKUP_STATUS,
            payload = PhotoBackupStatusPayload(
                enabled = autoPhotoBackupEnabled,
                pendingCount = offeredCount,
                backedUpCount = backedUpMediaIds.size,
                lastBackupTimestamp = System.currentTimeMillis(),
                wifiOnly = photoBackupWifiOnly
            ),
            serializer = PhotoBackupStatusPayload.serializer()
        )
    }

    // MARK: - Two-Way Folder Sync

    private suspend fun handleRemoteSyncManifest(remote: FolderSyncManifestPayload, requesterDeviceId: String) {
        val localEntries = scanSyncFolder()
        val plan = FolderSyncPlanner.plan(
            localEntries = localEntries,
            remoteEntries = remote.files,
            policy = conflictPolicy
        )

        // Preserve conflicting local edits under a deterministic renamed copy before pulling remote
        for (conflictRelPath in plan.conflictRenameLocalPaths) {
            val localFile = File(syncFolder, conflictRelPath)
            if (localFile.exists() && localFile.isFile) {
                val backupRelPath = FolderSyncPlanner.buildConflictCopyPath(conflictRelPath, originTag = "android")
                val backupFile = File(syncFolder, backupRelPath)
                backupFile.parentFile?.mkdirs()
                if (localFile.renameTo(backupFile) || runCatching { localFile.copyTo(backupFile, overwrite = true); true }.getOrDefault(false)) {
                    queueLocalFileOffer(
                        file = backupFile,
                        relativePath = backupRelPath,
                        batchId = remote.syncRootId,
                        targetDeviceId = requesterDeviceId
                    )
                }
            }
        }

        if (plan.pullFromRemotePaths.isNotEmpty()) {
            router.send(
                type = MessageTypes.FOLDER_SYNC_DIFF,
                payload = FolderSyncDiffPayload(
                    syncRootId = remote.syncRootId,
                    requestedPaths = plan.pullFromRemotePaths,
                    deletePaths = emptyList()
                ),
                serializer = FolderSyncDiffPayload.serializer(),
                targetDeviceId = requesterDeviceId
            )
        }

        // Offer newer/preferred local Android sync files back to Mac (SHA-256 identical files already skipped)
        for (pushRelPath in plan.pushToRemotePaths) {
            val file = File(syncFolder, pushRelPath)
            if (file.exists() && file.isFile) {
                queueLocalFileOffer(
                    file = file,
                    relativePath = pushRelPath,
                    batchId = remote.syncRootId,
                    targetDeviceId = requesterDeviceId
                )
            }
        }
    }

    private fun scanSyncFolder(): List<FolderSyncFileEntry> {
        val entries = mutableListOf<FolderSyncFileEntry>()
        syncFolder.walkTopDown().filter { it.isFile }.forEach { file ->
            val rel = file.relativeTo(syncFolder).path.replace(File.separatorChar, '/')
            val sha = computeStreamSha256 { FileInputStream(file) }
            entries.add(
                FolderSyncFileEntry(
                    relativePath = rel,
                    sizeBytes = file.length(),
                    modifiedMs = file.lastModified(),
                    sha256 = sha,
                    deleted = false
                )
            )
        }
        return entries
    }

    private suspend fun queueLocalFileOffer(file: File, relativePath: String, batchId: String?, targetDeviceId: String) {
        val transferId = UUID.randomUUID().toString()
        val sha = computeStreamSha256 { FileInputStream(file) }
        pendingOutgoingFiles[transferId] = ({ FileInputStream(file) } to file.length())
        router.send(
            type = MessageTypes.FILE_OFFER,
            payload = FileOfferPayload(
                transferId = transferId,
                fileName = file.name,
                relativePath = relativePath,
                mimeType = "application/octet-stream",
                sizeBytes = file.length(),
                sha256 = sha,
                filePort = DroidLinkPorts.FILE_PORT,
                batchId = batchId
            ),
            serializer = FileOfferPayload.serializer(),
            targetDeviceId = targetDeviceId
        )
    }

    // MARK: - Binary TCP Stream Sender to Mac filePort

    private fun streamFileToMac(transferId: String) {
        val entry = pendingOutgoingFiles[transferId] ?: return
        val candidates = buildList {
            val primary = macHostProvider()
            if (!primary.isNullOrBlank()) {
                val primaryPort = if (primary == "127.0.0.1") DroidLinkPorts.USB_FILE_PORT else DroidLinkPorts.FILE_PORT
                add(primary to primaryPort)
            }
            fallbackHostsProvider().forEach { lanIp ->
                if (lanIp.isNotBlank() && lanIp != "127.0.0.1") {
                    val pair = lanIp to DroidLinkPorts.FILE_PORT
                    if (pair !in this) add(pair)
                }
            }
        }
        if (candidates.isEmpty()) {
            updateStatus(transferId, "failed", "Mac Wi-Fi IP unavailable — reconnect and retry")
            return
        }

        scope.launch {
            val (streamFactory, totalBytes) = entry
            val input = streamFactory() ?: run {
                updateStatus(transferId, "failed", "Unable to read local file")
                return@launch
            }
            runCatching {
                var connectedSocket: Socket? = null
                var lastConnectError: Exception? = null
                for ((host, port) in candidates) {
                    val timeoutMs = if (host == "127.0.0.1" && candidates.size > 1) 2_500 else 10_000
                    val attempt = socketFactoryProvider?.invoke()?.createSocket() ?: Socket()
                    try {
                        if (attempt is javax.net.ssl.SSLSocket) {
                            val supported = attempt.supportedProtocols.toSet()
                            val tls = listOf("TLSv1.3", "TLSv1.2").filter { supported.contains(it) }
                            if (tls.isNotEmpty()) attempt.enabledProtocols = tls.toTypedArray()
                        }
                        attempt.soTimeout = 10_000
                        attempt.tcpNoDelay = true
                        attempt.connect(InetSocketAddress(host, port), timeoutMs)
                        if (attempt is javax.net.ssl.SSLSocket) {
                            attempt.startHandshake()
                        }
                        connectedSocket = attempt
                        break
                    } catch (ex: Exception) {
                        runCatching { attempt.close() }
                        lastConnectError = ex
                    }
                }
                val rawSocket = connectedSocket ?: throw java.io.IOException(
                    "Transfer timed out connecting to Mac (${candidates.joinToString { "${it.first}:${it.second}" }}): ${lastConnectError?.message ?: "10s timeout"}",
                    lastConnectError
                )
                rawSocket.use { socket ->
                    val out = socket.getOutputStream()
                    out.write("$transferId\n".toByteArray(Charsets.UTF_8))

                    val buffer = ByteArray(131_072)
                    var sent = 0L
                    val startedAt = System.currentTimeMillis()
                    var lastProgressEmit = 0L

                    input.use { stream ->
                        while (true) {
                            val read = stream.read(buffer)
                            if (read <= 0) break
                            out.write(buffer, 0, read)
                            sent += read

                            val now = System.currentTimeMillis()
                            if (now - lastProgressEmit >= 250 || sent >= totalBytes) {
                                lastProgressEmit = now
                                val elapsedSec = ((now - startedAt).coerceAtLeast(50)) / 1000.0
                                val speedMBps = (sent / (1024.0 * 1024.0)) / elapsedSec
                                val eta = if (speedMBps > 0.01) ((totalBytes - sent).coerceAtLeast(0) / (1024.0 * 1024.0)) / speedMBps else null
                                updateProgress(transferId, sent, totalBytes, speedMBps, eta)
                                router.send(
                                    type = MessageTypes.FILE_PROGRESS,
                                    payload = FileProgressPayload(transferId, sent, totalBytes),
                                    serializer = FileProgressPayload.serializer()
                                )
                            }
                        }
                    }
                    out.flush()
                }
            }.onFailure { err ->
                updateStatus(transferId, "failed", err.message ?: "Transfer failed (10s timeout)")
            }
        }
    }

    // MARK: - Helpers

    private fun openLinkOrCopyLocally(urlOrText: String) {
        if (urlOrText.startsWith("http://") || urlOrText.startsWith("https://")) {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(urlOrText)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            runCatching { appContext.startActivity(intent) }
        } else {
            val cm = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("DroidLink Link", urlOrText))
        }
    }

    private fun isOnWifi(): Boolean {
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    }

    @Synchronized
    private fun markPhotoBackedUp(mediaId: String) {
        if (backedUpMediaIds.add(mediaId)) {
            prefs.edit().putStringSet(KEY_BACKED_UP_IDS, backedUpMediaIds.toSet()).apply()
        }
    }

    private fun computeStreamSha256(openStream: () -> InputStream?): String = runCatching {
        val digest = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(131_072)
        openStream()?.use { stream ->
            while (true) {
                val n = stream.read(buf)
                if (n <= 0) break
                digest.update(buf, 0, n)
            }
        } ?: return ""
        digest.digest().joinToString("") { "%02x".format(it) }
    }.getOrDefault("")

    private fun upsertProgress(item: AndroidTransferProgress) {
        val current = _transfers.value.filterNot { it.transferId == item.transferId }
        _transfers.value = listOf(item) + current
    }

    private fun updateProgress(transferId: String, sent: Long, total: Long, speedMBps: Double, eta: Double?) {
        _transfers.value = _transfers.value.map {
            if (it.transferId == transferId) {
                it.copy(bytesTransferred = sent, totalBytes = total, speedMBps = speedMBps, etaSeconds = eta, status = "transferring")
            } else it
        }
    }

    private fun updateStatus(transferId: String, status: String, errorMessage: String? = null) {
        _transfers.value = _transfers.value.map {
            if (it.transferId == transferId) it.copy(status = status, errorMessage = errorMessage ?: it.errorMessage) else it
        }
    }

    companion object {
        private const val PREFS_NAME = "droidlink_photo_backup_v2"
        private const val KEY_BACKED_UP_IDS = "backed_up_media_ids"
    }
}
