package com.droidlink.app.transfer

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Base64
import com.droidlink.app.productivity.db.DroidLinkProductivityDatabase
import com.droidlink.app.productivity.db.LwwSyncMerger
import com.droidlink.app.productivity.db.PinnedSnippetDao
import com.droidlink.app.productivity.db.PinnedSnippetEntity
import com.droidlink.app.protocol.ClipboardFileHandlePayload
import com.droidlink.app.protocol.ClipboardFilePullPayload
import com.droidlink.app.protocol.ClipboardHistoryResponsePayload
import com.droidlink.app.protocol.ClipboardPinnedSyncPayload
import com.droidlink.app.protocol.ClipboardPushPayload
import com.droidlink.app.protocol.ClipboardSyncRequestPayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.PinnedSnippetItem
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.builtins.ListSerializer
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Bidirectional Android <-> Mac Universal Clipboard Sync:
 * - Text, URL, and image sync with SHA-256 loop prevention
 * - Sensitive / password-manager exclusion via ClipDescription.EXTRA_IS_SENSITIVE
 * - Persistent 20-item searchable Clipboard History
 * - Phase 3 (#12): Persistent synced Pinned Snippets (Room-backed, searchable, 1-tap copy)
 * - Phase 3 (#12): Cross-device File Copy-Paste via lightweight metadata handles + Phase 1 chunked pull
 */
class ClipboardHistoryModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val pinnedDao: PinnedSnippetDao = DroidLinkProductivityDatabase.getInstance(context).pinnedSnippetDao(),
    var onServeLocalFileHandle: (suspend (File, ClipboardFileHandlePayload, String?) -> Unit)? = null
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val clipboardManager = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.CLIPBOARD_PUSH,
        MessageTypes.CLIPBOARD_SYNC_REQUEST,
        MessageTypes.CLIPBOARD_HISTORY_RESPONSE,
        MessageTypes.CLIPBOARD_PINNED_SYNC,
        MessageTypes.CLIPBOARD_FILE_HANDLE,
        MessageTypes.CLIPBOARD_FILE_PULL
    )

    private val _history = MutableStateFlow<List<ClipboardPushPayload>>(emptyList())
    val history: StateFlow<List<ClipboardPushPayload>> = _history.asStateFlow()

    private val _pinnedSnippets = MutableStateFlow<List<PinnedSnippetItem>>(emptyList())
    val pinnedSnippets: StateFlow<List<PinnedSnippetItem>> = _pinnedSnippets.asStateFlow()

    private val _remoteFileHandle = MutableStateFlow<ClipboardFileHandlePayload?>(null)
    val remoteFileHandle: StateFlow<ClipboardFileHandlePayload?> = _remoteFileHandle.asStateFlow()

    private val _localFileHandle = MutableStateFlow<ClipboardFileHandlePayload?>(null)
    val localFileHandle: StateFlow<ClipboardFileHandlePayload?> = _localFileHandle.asStateFlow()

    private val stagedLocalFiles = ConcurrentHashMap<String, Pair<ClipboardFileHandlePayload, File>>()

    @Volatile
    var autoSyncEnabled: Boolean = true

    @Volatile
    private var lastAppliedHash: String? = null

    @Volatile
    private var lastAppliedAtMs: Long = 0L

    private val clipListener = ClipboardManager.OnPrimaryClipChangedListener {
        if (autoSyncEnabled) {
            pushCurrentClipboardToMac()
        }
    }

    init {
        loadHistory()
        ClipboardTileBridge.attach(this)
        scope.launch {
            pinnedDao.observeActiveSnippets().collect { entities ->
                _pinnedSnippets.value = entities.map { it.toWire() }
            }
        }
    }

    fun startMonitoring() {
        clipboardManager.addPrimaryClipChangedListener(clipListener)
    }

    fun stopMonitoring() {
        clipboardManager.removePrimaryClipChangedListener(clipListener)
    }

    fun searchHistory(query: String): List<ClipboardPushPayload> {
        val q = query.trim().lowercase()
        if (q.isEmpty()) return _history.value
        return _history.value.filter { item ->
            item.text?.lowercase()?.contains(q) == true ||
                item.sourceApp?.lowercase()?.contains(q) == true ||
                item.mimeType.lowercase().contains(q)
        }
    }

    fun searchPinnedSnippets(query: String): List<PinnedSnippetItem> {
        val q = query.trim().lowercase()
        if (q.isEmpty()) return _pinnedSnippets.value
        return _pinnedSnippets.value.filter { item ->
            item.title.lowercase().contains(q) || item.text.lowercase().contains(q)
        }
    }

    suspend fun pinSnippet(title: String, text: String, snippetId: String = UUID.randomUUID().toString()): PinnedSnippetItem {
        val cleanText = text.trim()
        val cleanTitle = title.trim().ifEmpty { cleanText.lines().firstOrNull()?.take(36).orEmpty().ifEmpty { "Snippet" } }
        val item = PinnedSnippetItem(
            snippetId = snippetId,
            title = cleanTitle,
            text = cleanText,
            updatedAtMs = System.currentTimeMillis(),
            isDeleted = false
        )
        pinnedDao.upsert(PinnedSnippetEntity.fromWire(item))
        router.send(
            type = MessageTypes.CLIPBOARD_PINNED_SYNC,
            payload = ClipboardPinnedSyncPayload(snippets = listOf(item), fullSync = false),
            serializer = ClipboardPinnedSyncPayload.serializer()
        )
        return item
    }

    suspend fun unpinSnippet(snippetId: String) {
        val existing = pinnedDao.getById(snippetId) ?: return
        val tombstone = existing.copy(isDeleted = true, updatedAtMs = System.currentTimeMillis())
        pinnedDao.upsert(tombstone)
        router.send(
            type = MessageTypes.CLIPBOARD_PINNED_SYNC,
            payload = ClipboardPinnedSyncPayload(snippets = listOf(tombstone.toWire()), fullSync = false),
            serializer = ClipboardPinnedSyncPayload.serializer()
        )
    }

    fun copyPinnedSnippet(item: PinnedSnippetItem, alsoPushToMac: Boolean = true) {
        val payload = ClipboardPushPayload(
            entryId = UUID.randomUUID().toString(),
            mimeType = "text/plain",
            text = item.text,
            imageBase64 = null,
            timestamp = System.currentTimeMillis(),
            sourceApp = "DroidLink Pinned"
        )
        applyToAndroidClipboard(payload)
        recordEntry(payload)
        if (alsoPushToMac) {
            scope.launch {
                router.send(
                    type = MessageTypes.CLIPBOARD_PUSH,
                    payload = payload,
                    serializer = ClipboardPushPayload.serializer()
                )
            }
        }
    }

    suspend fun syncAllPinnedSnippets(targetDeviceId: String? = null) {
        val all = pinnedDao.getAllIncludingDeleted().map { it.toWire() }
        router.send(
            type = MessageTypes.CLIPBOARD_PINNED_SYNC,
            payload = ClipboardPinnedSyncPayload(snippets = all, fullSync = true),
            serializer = ClipboardPinnedSyncPayload.serializer(),
            targetDeviceId = targetDeviceId
        )
    }

    /**
     * Stages a local Android file as a cross-device clipboard file handle so macOS can pull it on paste.
     */
    suspend fun stageLocalFileHandle(file: File, mimeType: String = "application/octet-stream"): ClipboardFileHandlePayload {
        val sha = sha256FileHex(file)
        val handle = ClipboardFileHandlePayload(
            handleId = UUID.randomUUID().toString(),
            fileName = file.name,
            mimeType = mimeType,
            sizeBytes = file.length(),
            sha256 = sha,
            sourcePlatform = "android",
            createdAtMs = System.currentTimeMillis()
        )
        stagedLocalFiles[handle.handleId] = handle to file
        _localFileHandle.value = handle
        router.send(
            type = MessageTypes.CLIPBOARD_FILE_HANDLE,
            payload = handle,
            serializer = ClipboardFileHandlePayload.serializer()
        )
        return handle
    }

    /**
     * Requests macOS to transmit the currently copied file over the Phase 1 chunked transfer engine.
     */
    suspend fun requestPullRemoteFile(handle: ClipboardFileHandlePayload? = _remoteFileHandle.value): String? {
        val target = handle ?: return null
        val transferId = UUID.randomUUID().toString()
        router.send(
            type = MessageTypes.CLIPBOARD_FILE_PULL,
            payload = ClipboardFilePullPayload(handleId = target.handleId, transferId = transferId),
            serializer = ClipboardFilePullPayload.serializer()
        )
        return transferId
    }

    fun pushCurrentClipboardToMac() {
        val clip = runCatching { clipboardManager.primaryClip }.getOrNull() ?: return
        val desc = clip.description ?: return
        if (isSensitiveClip(desc)) return
        if (clip.itemCount <= 0) return

        val item = clip.getItemAt(0)
        val text = item.coerceToText(appContext)?.toString()
        val uri = item.uri
        val now = System.currentTimeMillis()

        val payload = when {
            !text.isNullOrEmpty() -> {
                val hash = sha256Hex(text)
                if (isLoopEcho(hash)) return
                lastAppliedHash = hash
                lastAppliedAtMs = now
                val mime = if (text.startsWith("http://") || text.startsWith("https://")) {
                    "text/uri-list"
                } else {
                    "text/plain"
                }
                ClipboardPushPayload(
                    entryId = UUID.randomUUID().toString(),
                    mimeType = mime,
                    text = text,
                    imageBase64 = null,
                    timestamp = now,
                    sourceApp = "Android"
                )
            }

            uri != null -> {
                val b64 = encodeImageUriToBase64(uri) ?: return
                val hash = sha256Hex(b64)
                if (isLoopEcho(hash)) return
                lastAppliedHash = hash
                lastAppliedAtMs = now
                ClipboardPushPayload(
                    entryId = UUID.randomUUID().toString(),
                    mimeType = "image/png",
                    text = null,
                    imageBase64 = b64,
                    timestamp = now,
                    sourceApp = "Android"
                )
            }

            else -> return
        }

        recordEntry(payload)
        scope.launch {
            router.send(
                type = MessageTypes.CLIPBOARD_PUSH,
                payload = payload,
                serializer = ClipboardPushPayload.serializer()
            )
        }
    }

    fun copyFromHistory(entry: ClipboardPushPayload, alsoPushToMac: Boolean = false) {
        applyToAndroidClipboard(entry)
        if (alsoPushToMac) {
            scope.launch {
                router.send(
                    type = MessageTypes.CLIPBOARD_PUSH,
                    payload = entry,
                    serializer = ClipboardPushPayload.serializer()
                )
            }
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.CLIPBOARD_PUSH -> {
                val item = ProtocolCodec.decodePayload(envelope, ClipboardPushPayload.serializer())
                recordEntry(item)
                if (autoSyncEnabled) {
                    applyToAndroidClipboard(item)
                }
            }

            MessageTypes.CLIPBOARD_SYNC_REQUEST -> {
                val req = ProtocolCodec.decodePayload(envelope, ClipboardSyncRequestPayload.serializer())
                val slice = _history.value.take(req.limit.coerceIn(1, MAX_ITEMS))
                router.send(
                    type = MessageTypes.CLIPBOARD_HISTORY_RESPONSE,
                    payload = ClipboardHistoryResponsePayload(entries = slice),
                    serializer = ClipboardHistoryResponsePayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
                syncAllPinnedSnippets(targetDeviceId = envelope.deviceId)
            }

            MessageTypes.CLIPBOARD_HISTORY_RESPONSE -> {
                val resp = ProtocolCodec.decodePayload(envelope, ClipboardHistoryResponsePayload.serializer())
                resp.entries.reversed().forEach { recordEntry(it) }
            }

            MessageTypes.CLIPBOARD_PINNED_SYNC -> {
                val sync = ProtocolCodec.decodePayload(envelope, ClipboardPinnedSyncPayload.serializer())
                for (remote in sync.snippets) {
                    val local = pinnedDao.getById(remote.snippetId)
                    val merged = LwwSyncMerger.mergeSnippet(local, PinnedSnippetEntity.fromWire(remote))
                    pinnedDao.upsert(merged)
                }
            }

            MessageTypes.CLIPBOARD_FILE_HANDLE -> {
                val handle = ProtocolCodec.decodePayload(envelope, ClipboardFileHandlePayload.serializer())
                _remoteFileHandle.value = handle
            }

            MessageTypes.CLIPBOARD_FILE_PULL -> {
                val req = ProtocolCodec.decodePayload(envelope, ClipboardFilePullPayload.serializer())
                val staged = stagedLocalFiles[req.handleId]
                if (staged != null && staged.second.exists()) {
                    onServeLocalFileHandle?.invoke(staged.second, staged.first, req.transferId)
                }
            }
        }
    }

    private fun applyToAndroidClipboard(entry: ClipboardPushPayload) {
        val text = entry.text ?: return
        lastAppliedHash = sha256Hex(text)
        lastAppliedAtMs = System.currentTimeMillis()
        val clip = ClipData.newPlainText("DroidLink", text)
        runCatching { clipboardManager.setPrimaryClip(clip) }
    }

    private fun isSensitiveClip(description: ClipDescription): Boolean {
        val extras = description.extras
        if (extras != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                if (extras.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false)) return true
            }
            if (extras.getBoolean("android.content.extra.IS_SENSITIVE", false)) return true
        }
        val label = description.label?.toString()?.lowercase().orEmpty()
        return label.contains("password") || label.contains("passcode") || label.contains("otp") || label.contains("1password") || label.contains("bitwarden")
    }

    private fun isLoopEcho(hash: String): Boolean {
        return hash == lastAppliedHash && (System.currentTimeMillis() - lastAppliedAtMs) < 4_000L
    }

    @Synchronized
    private fun recordEntry(entry: ClipboardPushPayload) {
        val sig = entry.text ?: entry.imageBase64 ?: entry.entryId
        val updated = (listOf(entry) + _history.value.filterNot { (it.text ?: it.imageBase64 ?: it.entryId) == sig })
            .take(MAX_ITEMS)
        _history.value = updated
        persistHistory(updated)
    }

    private fun encodeImageUriToBase64(uri: Uri): String? = runCatching {
        val source = ImageDecoder.createSource(appContext.contentResolver, uri)
        val bitmap = ImageDecoder.decodeBitmap(source)
        val maxDim = 1280f
        val scale = minOf(1f, maxDim / maxOf(bitmap.width, bitmap.height).coerceAtLeast(1))
        val scaled = Bitmap.createScaledBitmap(
            bitmap,
            (bitmap.width * scale).toInt().coerceAtLeast(1),
            (bitmap.height * scale).toInt().coerceAtLeast(1),
            true
        )
        val baos = ByteArrayOutputStream()
        scaled.compress(Bitmap.CompressFormat.JPEG, 80, baos)
        Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
    }.getOrNull()

    private fun loadHistory() {
        val raw = prefs.getString(KEY_HISTORY, null) ?: return
        runCatching {
            ProtocolCodec.json.decodeFromString(ListSerializer(ClipboardPushPayload.serializer()), raw)
        }.onSuccess { list ->
            _history.value = list.take(MAX_ITEMS)
        }
    }

    private fun persistHistory(list: List<ClipboardPushPayload>) {
        val raw = ProtocolCodec.json.encodeToString(ListSerializer(ClipboardPushPayload.serializer()), list)
        prefs.edit().putString(KEY_HISTORY, raw).apply()
    }

    private fun sha256Hex(value: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(value.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    private fun sha256FileHex(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(16 * 1024)
            while (true) {
                val read = input.read(buf)
                if (read <= 0) break
                md.update(buf, 0, read)
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    companion object {
        private const val PREFS_NAME = "droidlink_clipboard_v2"
        private const val KEY_HISTORY = "history_json"
        private const val MAX_ITEMS = 20
    }
}

object ClipboardTileBridge {
    @Volatile
    private var module: ClipboardHistoryModule? = null

    fun attach(m: ClipboardHistoryModule) {
        module = m
    }

    fun triggerPushFromTile() {
        module?.pushCurrentClipboardToMac()
    }
}

/**
 * Android Quick Settings Tile ("Send Clipboard to Mac") so users can push clipboard items
 * reliably from any screen without bringing DroidLink to the foreground.
 */
class DroidLinkClipboardTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        qsTile?.apply {
            state = Tile.STATE_ACTIVE
            label = "Sync Clipboard"
            updateTile()
        }
    }

    override fun onClick() {
        super.onClick()
        ClipboardTileBridge.triggerPushFromTile()
        qsTile?.apply {
            subtitle = "Sent to Mac"
            updateTile()
        }
    }
}
