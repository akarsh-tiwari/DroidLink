package com.macconnect.app.sync

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import androidx.core.content.FileProvider
import com.droidlink.app.transfer.ClipboardSensitiveFilter
import com.macconnect.app.protocol.ClipboardUpdatePayload
import com.macconnect.app.protocol.WireProtocol
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.charset.StandardCharsets
import java.util.UUID

/**
 * Legacy v1/bridge clipboard helper with `[FIX-5]` deduplicated listener control and
 * strict `EXTRA_IS_SENSITIVE` + Privacy Shield enforcement.
 *
 * When `DroidLinkV2Bridge` owns the primary `OnPrimaryClipChangedListener`, callers disable
 * [registerPrimaryClipListener] / call [setListenerDelegatedToV2] so only ONE listener fires per copy.
 */
class ClipboardBridge(
    private val context: Context,
    private val onSendClipboard: (ClipboardUpdatePayload) -> Unit,
    registerPrimaryClipListener: Boolean = true
) {
    @Volatile var syncEnabled: Boolean = true
    @Volatile var imageSyncEnabled: Boolean = true

    /** Optional Privacy Shield predicate blocking clipboard sync while a sensitive app is focused. */
    @Volatile var shouldBlockForPrivacy: (() -> Boolean)? = null

    @Volatile
    var isPrimaryListenerAttached: Boolean = false
        private set

    private val clipboard = context.applicationContext.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
    private val recentHashes = ArrayDeque<String>(24)
    private val lock = Any()

    private val primaryClipListener = ClipboardManager.OnPrimaryClipChangedListener {
        if (syncEnabled) readAndSendCurrentClipboard(force = false)
    }

    init {
        if (registerPrimaryClipListener) {
            attachPrimaryListener()
        }
    }

    /**
     * `[FIX-5]` Detaches this bridge's duplicate `OnPrimaryClipChangedListener` when
     * `ClipboardHistoryModule` (Protocol V2) is the single authoritative listener.
     */
    fun setListenerDelegatedToV2(delegated: Boolean) {
        if (delegated) {
            detachPrimaryListener()
        } else {
            attachPrimaryListener()
        }
    }

    fun attachPrimaryListener() {
        synchronized(lock) {
            if (isPrimaryListenerAttached) return
            clipboard?.addPrimaryClipChangedListener(primaryClipListener)
            isPrimaryListenerAttached = clipboard != null
        }
    }

    fun detachPrimaryListener() {
        synchronized(lock) {
            if (!isPrimaryListenerAttached) return
            runCatching { clipboard?.removePrimaryClipChangedListener(primaryClipListener) }
            isPrimaryListenerAttached = false
        }
    }

    fun pushPlainText(text: String) {
        if (shouldBlockForPrivacy?.invoke() == true) return
        if (text.isEmpty() || text.toByteArray(StandardCharsets.UTF_8).size > 512 * 1024) return
        val hash = WireProtocol.sha256Hex(text.toByteArray(StandardCharsets.UTF_8))
        rememberHash(hash)
        onSendClipboard(
            ClipboardUpdatePayload(
                clipId = UUID.randomUUID().toString(),
                mimeType = "text/plain",
                contentHash = hash,
                textContent = text,
                imageBase64 = null
            )
        )
    }

    fun readAndSendCurrentClipboard(force: Boolean = false): Boolean {
        if (shouldBlockForPrivacy?.invoke() == true) return false
        val cm = clipboard ?: return false
        val clip = try { cm.primaryClip } catch (_: SecurityException) { null } ?: return false
        if (clip.itemCount <= 0) return false

        // [FIX-5] Strictly block EXTRA_IS_SENSITIVE and legacy IS_SENSITIVE extras on all API levels
        if (ClipboardSensitiveFilter.isSensitiveClip(clip.description)) return false

        val item = clip.getItemAt(0)
        val text = item.text?.toString()
        if (!text.isNullOrEmpty() && text.toByteArray(StandardCharsets.UTF_8).size <= 512 * 1024) {
            val hash = WireProtocol.sha256Hex(text.toByteArray(StandardCharsets.UTF_8))
            if (!force && isRecentHash(hash)) return false
            rememberHash(hash)
            onSendClipboard(
                ClipboardUpdatePayload(
                    clipId = UUID.randomUUID().toString(),
                    mimeType = "text/plain",
                    contentHash = hash,
                    textContent = text,
                    imageBase64 = null
                )
            )
            return true
        }

        if (!imageSyncEnabled && !force) return false
        val uri = item.uri ?: return false
        return try {
            val bytes = context.contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: return false
            val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return false
            val pngOut = ByteArrayOutputStream()
            bmp.compress(Bitmap.CompressFormat.PNG, 100, pngOut)
            val pngBytes = pngOut.toByteArray()
            if (pngBytes.size > WireProtocol.MAX_CLIPBOARD_IMAGE_BYTES) return false
            val hash = WireProtocol.sha256Hex(pngBytes)
            if (!force && isRecentHash(hash)) return false
            rememberHash(hash)
            onSendClipboard(
                ClipboardUpdatePayload(
                    clipId = UUID.randomUUID().toString(),
                    mimeType = "image/png",
                    contentHash = hash,
                    textContent = null,
                    imageBase64 = Base64.encodeToString(pngBytes, Base64.NO_WRAP)
                )
            )
            true
        } catch (_: Exception) {
            false
        }
    }

    fun applyRemoteClipboard(update: ClipboardUpdatePayload): Boolean {
        if (!syncEnabled) return false
        if (shouldBlockForPrivacy?.invoke() == true) return false
        val cm = clipboard ?: return false

        return when (update.mimeType) {
            "text/plain" -> {
                val text = update.textContent ?: return false
                val bytes = text.toByteArray(StandardCharsets.UTF_8)
                if (bytes.isEmpty() || bytes.size > 512 * 1024) return false
                val computed = WireProtocol.sha256Hex(bytes)
                if (!computed.equals(update.contentHash, ignoreCase = true)) return false
                rememberHash(computed)
                cm.setPrimaryClip(ClipData.newPlainText("Mac-connect Clipboard", text))
                true
            }
            "image/png" -> {
                if (!imageSyncEnabled) return false
                val b64 = update.imageBase64 ?: return false
                val pngBytes = try { Base64.decode(b64, Base64.DEFAULT) } catch (_: Exception) { return false }
                if (pngBytes.isEmpty() || pngBytes.size > WireProtocol.MAX_CLIPBOARD_IMAGE_BYTES) return false
                val computed = WireProtocol.sha256Hex(pngBytes)
                if (!computed.equals(update.contentHash, ignoreCase = true)) return false
                rememberHash(computed)

                try {
                    val dir = File(context.cacheDir, "clipboard").apply { mkdirs() }
                    val imgFile = File(dir, "mac_clipboard.png")
                    FileOutputStream(imgFile).use { it.write(pngBytes) }
                    val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", imgFile)
                    cm.setPrimaryClip(ClipData.newUri(context.contentResolver, "Mac-connect Image", uri))
                    true
                } catch (_: Exception) {
                    false
                }
            }
            else -> false
        }
    }

    private fun isRecentHash(hash: String): Boolean = synchronized(lock) {
        recentHashes.contains(hash.uppercase())
    }

    private fun rememberHash(hash: String) = synchronized(lock) {
        val upper = hash.uppercase()
        recentHashes.remove(upper)
        recentHashes.addLast(upper)
        while (recentHashes.size > 24) recentHashes.removeFirst()
    }
}
