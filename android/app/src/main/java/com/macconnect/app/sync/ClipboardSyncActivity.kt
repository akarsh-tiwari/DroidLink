package com.macconnect.app.sync

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.service.MacConnectService

/**
 * `[FIX-5]` Translucent foreground trampoline activity used by Quick Settings Tiles
 * (`MacConnectTileService`, `DroidLinkClipboardTileService`) and `ACTION_PROCESS_TEXT`
 * so Android 12–15 grants temporary window focus for reliable clipboard read without duplicates.
 */
class ClipboardSyncActivity : Activity() {

    private var handled = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        MacConnectService.wakeForEvent(this)

        if (intent?.action == Intent.ACTION_PROCESS_TEXT) {
            val selectedText = intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
            if (!selectedText.isNullOrEmpty()) {
                val ok = MacConnectApplication.repository(this).pushPlainTextToClipboardBridge(selectedText)
                Toast.makeText(
                    this,
                    if (ok) "DroidLink: selection sent to Mac" else "Blocked by Privacy Shield",
                    Toast.LENGTH_SHORT
                ).show()
            }
            handled = true
            finish()
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && !handled) {
            handled = true
            val ok = MacConnectApplication.repository(this).pushCurrentClipboardFromForeground()
            Toast.makeText(
                this,
                if (ok) "DroidLink: clipboard synced" else "Clipboard empty or protected",
                Toast.LENGTH_SHORT
            ).show()
            finish()
        }
    }
}
