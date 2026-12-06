package com.macconnect.app.sync

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.service.MacConnectService

class ClipboardSyncActivity : Activity() {

    private var handled = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        MacConnectService.wakeForEvent(this)

        if (intent?.action == Intent.ACTION_PROCESS_TEXT) {
            val selectedText = intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
            if (!selectedText.isNullOrEmpty()) {
                MacConnectApplication.repository(this).clipboardBridge.pushPlainText(selectedText)
                Toast.makeText(this, "Mac-connect: selection sent to Mac", Toast.LENGTH_SHORT).show()
            }
            handled = true
            finish()
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && !handled) {
            handled = true
            val ok = MacConnectApplication.repository(this).clipboardBridge.readAndSendCurrentClipboard(force = true)
            Toast.makeText(
                this,
                if (ok) "Mac-connect: clipboard synced" else "Clipboard empty or protected",
                Toast.LENGTH_SHORT
            ).show()
            finish()
        }
    }
}
