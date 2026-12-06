package com.macconnect.app.sync

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.util.Base64
import androidx.core.content.FileProvider
import com.macconnect.app.protocol.ClipboardUpdatePayload
import com.macconnect.app.protocol.WireProtocol
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.charset.StandardCharsets
import java.util.UUID

class ClipboardBridge(
    private val context: Context,
    private val onSendClipboard: (ClipboardUpdatePayload) -> Unit
) {
    @Volatile var syncEnabled: Boolean = true
    @Volatile var imageSyncEnabled: Boolean = true

    private val clipboard = context.applicationContext.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
    private val recentHashes = ArrayDeque<String>(24)
    private val lock = Any()

    init {
        clipboard?.addPrimaryClipChangedListener {
            if (syncEnabled) readAndSendCurrentClipboard(force = false)
        }
    }

    fun pushPlainText(text: String) {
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
        val cm = clipboard ?: return false
        val clip = try { cm.primaryClip } catch (_: SecurityException) { null } ?: return false
        if (clip.itemCount <= 0) return false

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val isSensitive = clip.description?.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false) ?: false
            if (isSensitive) return false
        }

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

    fun applyRemoteClipboard(update: ClipboardUpdatePayload) {
        if (!syncEnabled) return
        val cm = clipboard ?: return

        when (update.mimeType) {
            "text/plain" -> {
                val text = update.textContent ?: return
                val bytes = text.toByteArray(StandardCharsets.UTF_8)
                if (bytes.isEmpty() || bytes.size > 512 * 1024) return
                val computed = WireProtocol.sha256Hex(bytes)
                if (!computed.equals(update.contentHash, ignoreCase = true)) return
                rememberHash(computed)
                cm.setPrimaryClip(ClipData.newPlainText("Mac-connect Clipboard", text))
            }
            "image/png" -> {
                if (!imageSyncEnabled) return
                val b64 = update.imageBase64 ?: return
                val pngBytes = try { Base64.decode(b64, Base64.DEFAULT) } catch (_: Exception) { return }
                if (pngBytes.isEmpty() || pngBytes.size > WireProtocol.MAX_CLIPBOARD_IMAGE_BYTES) return
                val computed = WireProtocol.sha256Hex(pngBytes)
                if (!computed.equals(update.contentHash, ignoreCase = true)) return
                rememberHash(computed)

                try {
                    val dir = File(context.cacheDir, "clipboard").apply { mkdirs() }
                    val imgFile = File(dir, "mac_clipboard.png")
                    FileOutputStream(imgFile).use { it.write(pngBytes) }
                    val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", imgFile)
                    cm.setPrimaryClip(ClipData.newUri(context.contentResolver, "Mac-connect Image", uri))
                } catch (_: Exception) {
                }
            }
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
