package com.macconnect.app.transfer

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.widget.Toast
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.service.MacConnectService

/**
 * Zero-UI Android Share Sheet target (`Send via Mac-connect`).
 * Sharing any photo, video, file, or URL from Gallery/Files wakes the transfer pipeline in the
 * background, auto-connects the paired Mac if asleep, and exits without opening any app window.
 */
class InstantShareActivity : Activity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        dispatchIncomingShare(intent)
        finish()
        @Suppress("DEPRECATION")
        overridePendingTransition(0, 0)
    }

    private fun dispatchIncomingShare(incoming: Intent?) {
        val intent = incoming ?: return
        val repo = MacConnectApplication.repository(this)
        MacConnectService.wakeForEvent(this)

        when (intent.action) {
            Intent.ACTION_SEND -> {
                val uri = readStreamUri(intent)
                if (uri != null) {
                    takePersistableReadIfPossible(intent, listOf(uri))
                    repo.enqueueOrSendUris(listOf(uri))
                    Toast.makeText(this, "Mac-connect: sending to Mac…", Toast.LENGTH_SHORT).show()
                } else {
                    val text = intent.getStringExtra(Intent.EXTRA_TEXT)
                    if (!text.isNullOrBlank()) {
                        repo.enqueueOrSendText(text)
                        Toast.makeText(this, "Mac-connect: sent to Mac", Toast.LENGTH_SHORT).show()
                    }
                }
            }

            Intent.ACTION_SEND_MULTIPLE -> {
                val uris = readStreamUriList(intent)
                if (uris.isNotEmpty()) {
                    takePersistableReadIfPossible(intent, uris)
                    repo.enqueueOrSendUris(uris)
                    Toast.makeText(this, "Mac-connect: sending ${uris.size} items…", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    private fun takePersistableReadIfPossible(intent: Intent, uris: List<Uri>) {
        if ((intent.flags and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION) == 0) return
        for (u in uris) {
            try {
                contentResolver.takePersistableUriPermission(u, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (_: Exception) {
            }
        }
    }

    private fun readStreamUri(intent: Intent): Uri? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_STREAM)
        }
    }

    private fun readStreamUriList(intent: Intent): List<Uri> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        }
    }
}
