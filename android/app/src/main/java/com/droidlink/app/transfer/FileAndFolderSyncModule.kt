// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.transfer

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.database.ContentObserver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Base64
import android.util.Size
import com.droidlink.app.protocol.CameraRollFetchPayload
import com.droidlink.app.protocol.CameraRollFetchResponsePayload
import com.droidlink.app.protocol.CameraRollListPayload
import com.droidlink.app.protocol.CameraRollListResponsePayload
import com.droidlink.app.protocol.CameraRollMediaItem
import com.droidlink.app.protocol.CameraRollThumbItem
import com.droidlink.app.protocol.CameraRollThumbPayload
import com.droidlink.app.protocol.CameraRollThumbResponsePayload
import com.droidlink.app.protocol.DeltaConflictPayload
import com.droidlink.app.protocol.DeltaPatchAckPayload
import com.droidlink.app.protocol.DeltaPatchPayload
import com.droidlink.app.protocol.DeltaSigPayload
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
import com.droidlink.app.sync.DeltaFileSignature
import com.droidlink.app.sync.DeltaPatch
import com.droidlink.app.sync.DeltaSyncEngine
import com.droidlink.app.sync.DeltaSyncResolution
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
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

enum class DeltaConflictResolutionChoice {
    KEEP_LOCAL,
    KEEP_REMOTE,
    KEEP_BOTH
}

data class CameraRollLazyState(
    val thumbnailsPushedCount: Int = 0,
    val fullOriginalsFetchedCount: Int = 0,
    val pushedThumbnailMediaIds: Set<String> = emptySet(),
    val fetchedOriginalMediaIds: Set<String> = emptySet(),
    val lastThumbPushAtMs: Long? = null
)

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
 * Rolling-Hash Block Delta Sync with 3-Way Conflict Resolution (`FEAT-21`),
 * Instant Camera Roll Lazy Preview (`FEAT-21`), and 1-Click Open Link/Text handler.
 */
class FileAndFolderSyncModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val macHostProvider: () -> String?,
    private val socketFactoryProvider: (() -> javax.net.ssl.SSLSocketFactory)? = null,
    private val fallbackHostsProvider: () -> List<String> = { emptyList() },
    customSyncRoot: File? = null
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val ancestorPrefs = appContext.getSharedPreferences(ANCESTOR_PREFS_NAME, Context.MODE_PRIVATE)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.FILE_OFFER,
        MessageTypes.FILE_ACCEPT,
        MessageTypes.FILE_REJECT,
        MessageTypes.FILE_COMPLETE,
        MessageTypes.FOLDER_SYNC_MANIFEST,
        MessageTypes.FOLDER_SYNC_DIFF,
        MessageTypes.PHOTO_BACKUP_REQUEST,
        MessageTypes.PHOTO_BACKUP_ACK,
        MessageTypes.OPEN_LINK,
        // Batch 5 [FEAT-21] Delta Sync & Instant Camera Roll Lazy Preview
        MessageTypes.DELTA_SIG,
        MessageTypes.DELTA_PATCH,
        MessageTypes.DELTA_PATCH_ACK,
        MessageTypes.DELTA_CONFLICT,
        MessageTypes.CAMERA_ROLL_LIST,
        MessageTypes.CAMERA_ROLL_THUMB,
        MessageTypes.CAMERA_ROLL_FETCH
    )

    private val _transfers = MutableStateFlow<List<AndroidTransferProgress>>(emptyList())
    val transfers: StateFlow<List<AndroidTransferProgress>> = _transfers.asStateFlow()

    private val _pendingDeltaConflicts = MutableStateFlow<List<DeltaConflictPayload>>(emptyList())
    val pendingDeltaConflicts: StateFlow<List<DeltaConflictPayload>> = _pendingDeltaConflicts.asStateFlow()

    private val _cameraRollLazyState = MutableStateFlow(CameraRollLazyState())
    val cameraRollLazyState: StateFlow<CameraRollLazyState> = _cameraRollLazyState.asStateFlow()

    @Volatile
    var autoPhotoBackupEnabled: Boolean = true

    @Volatile
    var instantCameraRollLazyPreviewEnabled: Boolean = true

    @Volatile
    var photoBackupWifiOnly: Boolean = true

    @Volatile
    var autoAcceptTrustedMac: Boolean = true

    @Volatile
    var conflictPolicy: SyncConflictPolicy = SyncConflictPolicy.KEEP_NEWEST

    val syncFolder: File = (customSyncRoot ?: File(
        appContext.getExternalFilesDir(Environment.DIRECTORY_DOCUMENTS),
        "DroidLinkSync"
    )).apply { mkdirs() }

    private val pendingOutgoingFiles = ConcurrentHashMap<String, Pair<() -> InputStream?, Long>>()
    private val pendingPhotoMediaIds = ConcurrentHashMap<String, String>()
    private val deferredDeltaPatches = ConcurrentHashMap<String, DeltaPatchPayload>()
    private val backedUpMediaIds: MutableSet<String> =
        prefs.getStringSet(KEY_BACKED_UP_IDS, emptySet())?.toMutableSet() ?: mutableSetOf()

    private var mediaObserver: ContentObserver? = null

    val isMediaObserverRegistered: Boolean
        get() = mediaObserver != null

    /**
     * `[OPT-6]` Registers MediaStore photo observer strictly while connected to a Mac,
     * eliminating background MediaStore wakeups while disconnected.
     */
    fun onConnectionStateChanged(connected: Boolean) {
        if (connected && (autoPhotoBackupEnabled || instantCameraRollLazyPreviewEnabled)) {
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
                scope.launch {
                    if (instantCameraRollLazyPreviewEnabled) {
                        pushLatestCameraRollThumbnails(limit = 6)
                    }
                    if (autoPhotoBackupEnabled) {
                        scanAndBackupNewPhotos(maxItems = 20)
                    }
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

    // MARK: - [FEAT-21] Rolling-Hash Block Delta Sync & 3-Way Conflict Resolution

    fun recordCommonAncestorSha(syncRootId: String, relativePath: String, sha256: String) {
        ancestorPrefs.edit().putString("$syncRootId::$relativePath", sha256.lowercase()).apply()
    }

    fun getCommonAncestorSha(syncRootId: String, relativePath: String): String? =
        ancestorPrefs.getString("$syncRootId::$relativePath", null)

    suspend fun sendDeltaSignatureForFile(
        syncRootId: String,
        relativePath: String,
        targetDeviceId: String?,
        blockSize: Int = DeltaSyncEngine.DEFAULT_BLOCK_SIZE
    ): DeltaSigPayload? {
        val file = resolveSafeSyncFile(relativePath) ?: return null
        if (!file.exists() || !file.isFile) return null
        val bytes = file.readBytes()
        val sig = DeltaSyncEngine.computeSignature(
            data = bytes,
            relativePath = relativePath,
            blockSize = blockSize,
            modifiedMs = file.lastModified(),
            revisionId = "rev_${file.lastModified()}"
        )
        val wire = sig.toWirePayload(syncRootId)
        router.send(
            type = MessageTypes.DELTA_SIG,
            payload = wire,
            serializer = DeltaSigPayload.serializer(),
            targetDeviceId = targetDeviceId
        )
        return wire
    }

    suspend fun handleIncomingDeltaSignature(remoteSig: DeltaSigPayload, peerDeviceId: String) {
        val file = resolveSafeSyncFile(remoteSig.relativePath) ?: return
        if (!file.exists() || !file.isFile) return

        val localBytes = file.readBytes()
        val localSha = DeltaSyncEngine.sha256Hex(localBytes)
        val ancestorSha = getCommonAncestorSha(remoteSig.syncRootId, remoteSig.relativePath)

        val conflictReport = DeltaSyncEngine.detectConflict(
            relativePath = remoteSig.relativePath,
            commonAncestorSha256 = ancestorSha,
            localSha256 = localSha,
            remoteSha256 = remoteSig.fileSha256,
            localModifiedMs = file.lastModified(),
            remoteModifiedMs = remoteSig.modifiedMs,
            localDeviceId = router.localDeviceId,
            remoteDeviceId = peerDeviceId
        )

        when (conflictReport.resolution) {
            DeltaSyncResolution.IDENTICAL -> {
                recordCommonAncestorSha(remoteSig.syncRootId, remoteSig.relativePath, localSha)
            }

            DeltaSyncResolution.FAST_FORWARD_REMOTE -> {
                val baseSig = DeltaFileSignature.fromWirePayload(remoteSig)
                val patch = DeltaSyncEngine.computePatch(
                    baseSignature = baseSig,
                    targetData = localBytes,
                    targetRevisionId = "rev_${file.lastModified()}"
                )
                router.send(
                    type = MessageTypes.DELTA_PATCH,
                    payload = patch.toWirePayload(remoteSig.syncRootId),
                    serializer = DeltaPatchPayload.serializer(),
                    targetDeviceId = peerDeviceId
                )
            }

            DeltaSyncResolution.FAST_FORWARD_LOCAL -> {
                // Local matches common ancestor while remote advanced; wait for remote's patch or send local sig.
                sendDeltaSignatureForFile(remoteSig.syncRootId, remoteSig.relativePath, peerDeviceId, remoteSig.blockSizeBytes)
            }

            DeltaSyncResolution.CONFLICT -> {
                val conflictWire = conflictReport.toWirePayload(remoteSig.syncRootId)
                recordPendingConflict(conflictWire)
                router.send(
                    type = MessageTypes.DELTA_CONFLICT,
                    payload = conflictWire,
                    serializer = DeltaConflictPayload.serializer(),
                    targetDeviceId = peerDeviceId
                )
            }
        }
    }

    suspend fun handleIncomingDeltaPatch(patchWire: DeltaPatchPayload, peerDeviceId: String): DeltaPatchAckPayload {
        val file = resolveSafeSyncFile(patchWire.relativePath)
            ?: return DeltaPatchAckPayload(
                syncRootId = patchWire.syncRootId,
                relativePath = patchWire.relativePath,
                appliedRevisionId = patchWire.targetRevisionId,
                verifiedSha256 = "",
                success = false,
                errorMessage = "Rejected unsafe relative path"
            )

        val baseBytes = if (file.exists() && file.isFile) file.readBytes() else ByteArray(0)
        val localSha = DeltaSyncEngine.sha256Hex(baseBytes)
        val ancestorSha = getCommonAncestorSha(patchWire.syncRootId, patchWire.relativePath)

        // If local diverged from the patch's expected base, surface a deterministic 3-way conflict prompt.
        if (file.exists() && !localSha.equals(patchWire.baseFileSha256, ignoreCase = true)) {
            val report = DeltaSyncEngine.detectConflict(
                relativePath = patchWire.relativePath,
                commonAncestorSha256 = ancestorSha ?: patchWire.baseFileSha256,
                localSha256 = localSha,
                remoteSha256 = patchWire.targetFileSha256,
                localModifiedMs = file.lastModified(),
                remoteModifiedMs = System.currentTimeMillis(),
                localDeviceId = router.localDeviceId,
                remoteDeviceId = peerDeviceId
            )
            if (report.resolution == DeltaSyncResolution.CONFLICT) {
                val conflictPayload = report.toWirePayload(patchWire.syncRootId)
                deferredDeltaPatches[patchWire.relativePath] = patchWire
                recordPendingConflict(conflictPayload)
                router.send(
                    type = MessageTypes.DELTA_CONFLICT,
                    payload = conflictPayload,
                    serializer = DeltaConflictPayload.serializer(),
                    targetDeviceId = peerDeviceId
                )
                return DeltaPatchAckPayload(
                    syncRootId = patchWire.syncRootId,
                    relativePath = patchWire.relativePath,
                    appliedRevisionId = patchWire.targetRevisionId,
                    verifiedSha256 = localSha,
                    success = false,
                    errorMessage = "Conflict detected — awaiting user resolution"
                )
            }
        }

        val ack = runCatching {
            val patch = DeltaPatch.fromWirePayload(patchWire)
            val reconstructed = DeltaSyncEngine.applyPatch(patch, baseBytes)
            file.parentFile?.mkdirs()
            val tempFile = File(file.parentFile, ".${file.name}.dlpatch.tmp")
            tempFile.writeBytes(reconstructed)
            if (!tempFile.renameTo(file)) {
                tempFile.copyTo(file, overwrite = true)
                tempFile.delete()
            }
            val verifiedSha = DeltaSyncEngine.sha256Hex(reconstructed)
            recordCommonAncestorSha(patchWire.syncRootId, patchWire.relativePath, verifiedSha)
            DeltaPatchAckPayload(
                syncRootId = patchWire.syncRootId,
                relativePath = patchWire.relativePath,
                appliedRevisionId = patchWire.targetRevisionId,
                verifiedSha256 = verifiedSha,
                success = true
            )
        }.getOrElse { err ->
            DeltaPatchAckPayload(
                syncRootId = patchWire.syncRootId,
                relativePath = patchWire.relativePath,
                appliedRevisionId = patchWire.targetRevisionId,
                verifiedSha256 = "",
                success = false,
                errorMessage = err.message ?: "Failed to apply delta patch"
            )
        }

        router.send(
            type = MessageTypes.DELTA_PATCH_ACK,
            payload = ack,
            serializer = DeltaPatchAckPayload.serializer(),
            targetDeviceId = peerDeviceId
        )
        return ack
    }

    suspend fun resolveDeltaConflict(
        relativePath: String,
        choice: DeltaConflictResolutionChoice,
        peerDeviceId: String
    ): Boolean {
        val conflict = _pendingDeltaConflicts.value.firstOrNull { it.relativePath == relativePath } ?: return false
        val localFile = resolveSafeSyncFile(relativePath) ?: return false

        when (choice) {
            DeltaConflictResolutionChoice.KEEP_LOCAL -> {
                if (localFile.exists()) {
                    queueLocalFileOffer(localFile, relativePath, conflict.syncRootId, peerDeviceId)
                    recordCommonAncestorSha(conflict.syncRootId, relativePath, DeltaSyncEngine.sha256Hex(localFile.readBytes()))
                }
            }

            DeltaConflictResolutionChoice.KEEP_REMOTE -> {
                router.send(
                    type = MessageTypes.FOLDER_SYNC_DIFF,
                    payload = FolderSyncDiffPayload(
                        syncRootId = conflict.syncRootId,
                        requestedPaths = listOf(relativePath),
                        deletePaths = emptyList()
                    ),
                    serializer = FolderSyncDiffPayload.serializer(),
                    targetDeviceId = peerDeviceId
                )
            }

            DeltaConflictResolutionChoice.KEEP_BOTH -> {
                val backupRel = conflict.conflictCopyPath
                    ?: DeltaSyncEngine.buildConflictCopyPath(relativePath, router.localDeviceId, System.currentTimeMillis())
                val backupFile = resolveSafeSyncFile(backupRel)
                if (localFile.exists() && backupFile != null) {
                    backupFile.parentFile?.mkdirs()
                    localFile.copyTo(backupFile, overwrite = true)
                    queueLocalFileOffer(backupFile, backupRel, conflict.syncRootId, peerDeviceId)
                }
                router.send(
                    type = MessageTypes.FOLDER_SYNC_DIFF,
                    payload = FolderSyncDiffPayload(
                        syncRootId = conflict.syncRootId,
                        requestedPaths = listOf(relativePath),
                        deletePaths = emptyList()
                    ),
                    serializer = FolderSyncDiffPayload.serializer(),
                    targetDeviceId = peerDeviceId
                )
            }
        }

        deferredDeltaPatches.remove(relativePath)
        _pendingDeltaConflicts.value = _pendingDeltaConflicts.value.filterNot { it.relativePath == relativePath }
        return true
    }

    // MARK: - [FEAT-21] Instant Camera Roll Lazy Preview

    /**
     * Pushes lightweight thumbnails of newly captured Camera Roll photos immediately to Mac
     * without transferring full-resolution originals until the user opens or drags them.
     */
    suspend fun pushLatestCameraRollThumbnails(limit: Int = 6, maxDimensionPx: Int = 240, quality: Int = 72) {
        val recent = queryCameraRollItems(limit = limit, offset = 0, includeVideos = true)
        val newItems = recent.filter { it.mediaId !in _cameraRollLazyState.value.pushedThumbnailMediaIds }
        if (newItems.isEmpty()) return

        val thumbs = newItems.mapNotNull { item ->
            loadCameraRollThumbnail(item.mediaId, maxDimensionPx, quality)
        }
        if (thumbs.isEmpty()) return

        router.send(
            type = MessageTypes.CAMERA_ROLL_THUMB_RESPONSE,
            payload = CameraRollThumbResponsePayload(
                requestId = "push_${UUID.randomUUID()}",
                thumbnails = thumbs
            ),
            serializer = CameraRollThumbResponsePayload.serializer()
        )
        recordThumbnailsPushed(thumbs.map { it.mediaId })
    }

    fun recordThumbnailsPushed(mediaIds: Collection<String>) {
        if (mediaIds.isEmpty()) return
        val current = _cameraRollLazyState.value
        val updatedIds = current.pushedThumbnailMediaIds + mediaIds
        _cameraRollLazyState.value = current.copy(
            thumbnailsPushedCount = updatedIds.size,
            pushedThumbnailMediaIds = updatedIds,
            lastThumbPushAtMs = System.currentTimeMillis()
        )
    }

    fun recordOriginalFetched(mediaId: String) {
        val current = _cameraRollLazyState.value
        val updated = current.fetchedOriginalMediaIds + mediaId
        _cameraRollLazyState.value = current.copy(
            fullOriginalsFetchedCount = updated.size,
            fetchedOriginalMediaIds = updated
        )
    }

    private suspend fun handleCameraRollList(req: CameraRollListPayload, peerDeviceId: String) {
        val offset = req.cursor?.toIntOrNull()?.coerceAtLeast(0) ?: 0
        val limit = req.limit.coerceIn(1, 200)
        val items = queryCameraRollItems(limit = limit + 1, offset = offset, includeVideos = req.includeVideos)
        val page = items.take(limit)
        val nextCursor = if (items.size > limit) (offset + limit).toString() else null

        router.send(
            type = MessageTypes.CAMERA_ROLL_LIST_RESPONSE,
            payload = CameraRollListResponsePayload(
                requestId = req.requestId,
                items = page,
                nextCursor = nextCursor
            ),
            serializer = CameraRollListResponsePayload.serializer(),
            targetDeviceId = peerDeviceId
        )
    }

    private suspend fun handleCameraRollThumb(req: CameraRollThumbPayload, peerDeviceId: String) {
        val maxDim = req.maxDimensionPx.coerceIn(64, 512)
        val quality = req.quality.coerceIn(40, 92)
        val thumbs = req.mediaIds.take(40).mapNotNull { mediaId ->
            loadCameraRollThumbnail(mediaId, maxDim, quality)
        }
        recordThumbnailsPushed(thumbs.map { it.mediaId })
        router.send(
            type = MessageTypes.CAMERA_ROLL_THUMB_RESPONSE,
            payload = CameraRollThumbResponsePayload(
                requestId = req.requestId,
                thumbnails = thumbs
            ),
            serializer = CameraRollThumbResponsePayload.serializer(),
            targetDeviceId = peerDeviceId
        )
    }

    private suspend fun handleCameraRollFetch(req: CameraRollFetchPayload, peerDeviceId: String) {
        val idLong = req.mediaId.toLongOrNull()
        if (idLong == null) {
            router.send(
                type = MessageTypes.CAMERA_ROLL_FETCH_RESPONSE,
                payload = CameraRollFetchResponsePayload(
                    requestId = req.requestId,
                    mediaId = req.mediaId,
                    fileName = "",
                    mimeType = "application/octet-stream",
                    sizeBytes = 0L,
                    accepted = false,
                    errorMessage = "Invalid mediaId"
                ),
                serializer = CameraRollFetchResponsePayload.serializer(),
                targetDeviceId = peerDeviceId
            )
            return
        }

        val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, idLong)
        val meta = querySingleCameraRollItem(idLong)
        if (meta == null) {
            router.send(
                type = MessageTypes.CAMERA_ROLL_FETCH_RESPONSE,
                payload = CameraRollFetchResponsePayload(
                    requestId = req.requestId,
                    mediaId = req.mediaId,
                    fileName = "",
                    mimeType = "application/octet-stream",
                    sizeBytes = 0L,
                    accepted = false,
                    errorMessage = "Camera Roll item not found"
                ),
                serializer = CameraRollFetchResponsePayload.serializer(),
                targetDeviceId = peerDeviceId
            )
            return
        }

        val transferId = UUID.randomUUID().toString()
        val sha = computeStreamSha256 { appContext.contentResolver.openInputStream(uri) }
        pendingOutgoingFiles[transferId] = ({ appContext.contentResolver.openInputStream(uri) } to meta.sizeBytes)
        recordOriginalFetched(req.mediaId)

        router.send(
            type = MessageTypes.CAMERA_ROLL_FETCH_RESPONSE,
            payload = CameraRollFetchResponsePayload(
                requestId = req.requestId,
                mediaId = req.mediaId,
                transferId = transferId,
                fileName = meta.fileName,
                mimeType = meta.mimeType,
                sizeBytes = meta.sizeBytes,
                sha256 = sha,
                accepted = true
            ),
            serializer = CameraRollFetchResponsePayload.serializer(),
            targetDeviceId = peerDeviceId
        )

        router.send(
            type = MessageTypes.FILE_OFFER,
            payload = FileOfferPayload(
                transferId = transferId,
                fileName = meta.fileName,
                relativePath = "CameraRoll/${meta.fileName}",
                mimeType = meta.mimeType,
                sizeBytes = meta.sizeBytes,
                sha256 = sha,
                filePort = req.preferredTransferPort ?: DroidLinkPorts.FILE_PORT,
                batchId = "camera_roll_lazy"
            ),
            serializer = FileOfferPayload.serializer(),
            targetDeviceId = peerDeviceId
        )
    }

    private fun queryCameraRollItems(limit: Int, offset: Int, includeVideos: Boolean): List<CameraRollMediaItem> {
        val result = mutableListOf<CameraRollMediaItem>()
        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.MIME_TYPE,
            MediaStore.Images.Media.SIZE,
            MediaStore.Images.Media.WIDTH,
            MediaStore.Images.Media.HEIGHT,
            MediaStore.Images.Media.DATE_TAKEN,
            MediaStore.Images.Media.BUCKET_DISPLAY_NAME
        )
        runCatching {
            appContext.contentResolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                projection,
                null,
                null,
                "${MediaStore.Images.Media.DATE_ADDED} DESC"
            )?.use { cursor ->
                val idCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
                val nameCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)
                val mimeCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.MIME_TYPE)
                val sizeCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.SIZE)
                val widthCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.WIDTH)
                val heightCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.HEIGHT)
                val takenCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_TAKEN)
                val bucketCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)

                var skipped = 0
                while (cursor.moveToNext() && result.size < limit) {
                    if (skipped < offset) {
                        skipped++
                        continue
                    }
                    val id = cursor.getLong(idCol)
                    result.add(
                        CameraRollMediaItem(
                            mediaId = id.toString(),
                            fileName = cursor.getString(nameCol) ?: "IMG_$id.jpg",
                            mimeType = cursor.getString(mimeCol) ?: "image/jpeg",
                            sizeBytes = cursor.getLong(sizeCol),
                            width = cursor.getInt(widthCol),
                            height = cursor.getInt(heightCol),
                            durationMs = null,
                            takenAtMs = cursor.getLong(takenCol).takeIf { it > 0 } ?: System.currentTimeMillis(),
                            bucketName = cursor.getString(bucketCol) ?: "Camera"
                        )
                    )
                }
            }
        }
        return result
    }

    private fun querySingleCameraRollItem(mediaId: Long): CameraRollMediaItem? {
        val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, mediaId)
        val projection = arrayOf(
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.MIME_TYPE,
            MediaStore.Images.Media.SIZE,
            MediaStore.Images.Media.WIDTH,
            MediaStore.Images.Media.HEIGHT,
            MediaStore.Images.Media.DATE_TAKEN,
            MediaStore.Images.Media.BUCKET_DISPLAY_NAME
        )
        return runCatching {
            appContext.contentResolver.query(uri, projection, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null
                CameraRollMediaItem(
                    mediaId = mediaId.toString(),
                    fileName = cursor.getString(0) ?: "IMG_$mediaId.jpg",
                    mimeType = cursor.getString(1) ?: "image/jpeg",
                    sizeBytes = cursor.getLong(2),
                    width = cursor.getInt(3),
                    height = cursor.getInt(4),
                    durationMs = null,
                    takenAtMs = cursor.getLong(5).takeIf { it > 0 } ?: System.currentTimeMillis(),
                    bucketName = cursor.getString(6) ?: "Camera"
                )
            }
        }.getOrNull()
    }

    private fun loadCameraRollThumbnail(mediaId: String, maxDimensionPx: Int, quality: Int): CameraRollThumbItem? {
        val idLong = mediaId.toLongOrNull() ?: return null
        val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, idLong)
        val bitmap: Bitmap = runCatching {
            appContext.contentResolver.loadThumbnail(uri, Size(maxDimensionPx, maxDimensionPx), null)
        }.getOrNull() ?: runCatching {
            appContext.contentResolver.openInputStream(uri)?.use { stream ->
                BitmapFactory.decodeStream(stream)?.let { full ->
                    val scale = minOf(maxDimensionPx.toFloat() / full.width, maxDimensionPx.toFloat() / full.height, 1f)
                    val scaled = Bitmap.createScaledBitmap(
                        full,
                        (full.width * scale).toInt().coerceAtLeast(1),
                        (full.height * scale).toInt().coerceAtLeast(1),
                        true
                    )
                    if (scaled !== full) full.recycle()
                    scaled
                }
            }
        }.getOrNull() ?: return null

        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
        val w = bitmap.width
        val h = bitmap.height
        bitmap.recycle()

        return CameraRollThumbItem(
            mediaId = mediaId,
            mimeType = "image/jpeg",
            width = w,
            height = h,
            thumbnailBase64 = Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
        )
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
                    val file = resolveSafeSyncFile(relPath) ?: continue
                    if (file.exists() && file.isFile) {
                        queueLocalFileOffer(file, relPath, batchId = diff.syncRootId, targetDeviceId = envelope.deviceId)
                    }
                }
            }

            MessageTypes.DELTA_SIG -> {
                val sig = ProtocolCodec.decodePayload(envelope, DeltaSigPayload.serializer())
                handleIncomingDeltaSignature(sig, peerDeviceId = envelope.deviceId)
            }

            MessageTypes.DELTA_PATCH -> {
                val patch = ProtocolCodec.decodePayload(envelope, DeltaPatchPayload.serializer())
                handleIncomingDeltaPatch(patch, peerDeviceId = envelope.deviceId)
            }

            MessageTypes.DELTA_PATCH_ACK -> {
                val ack = ProtocolCodec.decodePayload(envelope, DeltaPatchAckPayload.serializer())
                if (ack.success && ack.verifiedSha256.isNotBlank()) {
                    recordCommonAncestorSha(ack.syncRootId, ack.relativePath, ack.verifiedSha256)
                }
            }

            MessageTypes.DELTA_CONFLICT -> {
                val conflict = ProtocolCodec.decodePayload(envelope, DeltaConflictPayload.serializer())
                recordPendingConflict(conflict)
            }

            MessageTypes.CAMERA_ROLL_LIST -> {
                val req = ProtocolCodec.decodePayload(envelope, CameraRollListPayload.serializer())
                handleCameraRollList(req, peerDeviceId = envelope.deviceId)
            }

            MessageTypes.CAMERA_ROLL_THUMB -> {
                val req = ProtocolCodec.decodePayload(envelope, CameraRollThumbPayload.serializer())
                handleCameraRollThumb(req, peerDeviceId = envelope.deviceId)
            }

            MessageTypes.CAMERA_ROLL_FETCH -> {
                val req = ProtocolCodec.decodePayload(envelope, CameraRollFetchPayload.serializer())
                handleCameraRollFetch(req, peerDeviceId = envelope.deviceId)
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

    // MARK: - Two-Way Folder Sync (Upgraded with Rolling-Hash Delta Signatures)

    private suspend fun handleRemoteSyncManifest(remote: FolderSyncManifestPayload, requesterDeviceId: String) {
        val localEntries = scanSyncFolder()
        val localByPath = localEntries.associateBy { it.relativePath }
        val remoteByPath = remote.files.filterNot { it.deleted }.associateBy { it.relativePath }

        // For files existing on both sides with different SHA-256 hashes, run 3-way Delta Sync first.
        val deltaHandledPaths = mutableSetOf<String>()
        for ((relPath, localEntry) in localByPath) {
            val remoteEntry = remoteByPath[relPath] ?: continue
            if (localEntry.sha256.equals(remoteEntry.sha256, ignoreCase = true)) {
                recordCommonAncestorSha(remote.syncRootId, relPath, localEntry.sha256)
                continue
            }
            val ancestorSha = getCommonAncestorSha(remote.syncRootId, relPath)
            val report = DeltaSyncEngine.detectConflict(
                relativePath = relPath,
                commonAncestorSha256 = ancestorSha,
                localSha256 = localEntry.sha256,
                remoteSha256 = remoteEntry.sha256,
                localModifiedMs = localEntry.modifiedMs,
                remoteModifiedMs = remoteEntry.modifiedMs,
                localDeviceId = router.localDeviceId,
                remoteDeviceId = requesterDeviceId
            )
            when (report.resolution) {
                DeltaSyncResolution.FAST_FORWARD_LOCAL -> {
                    // Send local block signature so Mac can ship a minimal rolling-hash DeltaPatch.
                    sendDeltaSignatureForFile(remote.syncRootId, relPath, requesterDeviceId)
                    deltaHandledPaths.add(relPath)
                }
                DeltaSyncResolution.CONFLICT -> {
                    val conflictWire = report.toWirePayload(remote.syncRootId)
                    recordPendingConflict(conflictWire)
                    router.send(
                        type = MessageTypes.DELTA_CONFLICT,
                        payload = conflictWire,
                        serializer = DeltaConflictPayload.serializer(),
                        targetDeviceId = requesterDeviceId
                    )
                    deltaHandledPaths.add(relPath)
                }
                else -> Unit
            }
        }

        val plan = FolderSyncPlanner.plan(
            localEntries = localEntries.filterNot { it.relativePath in deltaHandledPaths },
            remoteEntries = remote.files.filterNot { it.relativePath in deltaHandledPaths },
            policy = conflictPolicy
        )

        for (conflictRelPath in plan.conflictRenameLocalPaths) {
            val localFile = resolveSafeSyncFile(conflictRelPath) ?: continue
            if (localFile.exists() && localFile.isFile) {
                val backupRelPath = FolderSyncPlanner.buildConflictCopyPath(conflictRelPath, originTag = "android")
                val backupFile = resolveSafeSyncFile(backupRelPath) ?: continue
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

        for (pushRelPath in plan.pushToRemotePaths) {
            val file = resolveSafeSyncFile(pushRelPath) ?: continue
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
        syncFolder.walkTopDown().filter { it.isFile && !it.name.endsWith(".dlpatch.tmp") }.forEach { file ->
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

    private fun resolveSafeSyncFile(relativePath: String): File? {
        val cleaned = relativePath.replace('\\', '/').trimStart('/')
        if (cleaned.isEmpty() || cleaned.contains('\u0000') || cleaned.split('/').any { it == ".." }) {
            return null
        }
        val rootCanonical = runCatching { syncFolder.canonicalFile }.getOrDefault(syncFolder)
        val candidate = File(rootCanonical, cleaned)
        val candidateCanonical = runCatching { candidate.canonicalFile }.getOrDefault(candidate)
        val prefix = if (rootCanonical.path.endsWith(File.separator)) rootCanonical.path else "${rootCanonical.path}${File.separator}"
        return if (candidateCanonical.path.startsWith(prefix)) candidate else null
    }

    private fun recordPendingConflict(conflict: DeltaConflictPayload) {
        val existing = _pendingDeltaConflicts.value.filterNot { it.relativePath == conflict.relativePath }
        _pendingDeltaConflicts.value = listOf(conflict) + existing
    }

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
        private const val ANCESTOR_PREFS_NAME = "droidlink_delta_ancestors_v3"
        private const val KEY_BACKED_UP_IDS = "backed_up_media_ids"
    }
}
