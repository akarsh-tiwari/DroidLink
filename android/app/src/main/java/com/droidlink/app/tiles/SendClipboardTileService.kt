// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.tiles

import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.R
import com.macconnect.app.service.MacConnectService
import com.macconnect.app.sync.ClipboardSyncActivity

/**
 * `[FEAT-13]` Lightweight Quick Settings Tile for 1-tap Send Clipboard to paired Mac.
 * Zero background polling: refreshes tile state only in [onStartListening] and [onClick].
 * Uses translucent foreground [ClipboardSyncActivity] so Android 12–15 clipboard focus rules succeed reliably.
 */
class SendClipboardTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    override fun onClick() {
        super.onClick()
        MacConnectService.wakeForEvent(this)
        val launchIntent = Intent(this, ClipboardSyncActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION)
        }
        launchCollapsedActivity(launchIntent, REQUEST_CODE_CLIPBOARD)
        refreshTile()
    }

    private fun refreshTile() {
        val tile = qsTile ?: return
        val connected = runCatching {
            MacConnectApplication.repository(this).sessionManager.isConnected
        }.getOrDefault(false)

        tile.icon = Icon.createWithResource(this, R.drawable.ic_tile_clipboard)
        tile.label = getString(R.string.tile_send_clipboard_label)
        tile.state = if (connected) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = getString(
                if (connected) R.string.tile_send_clipboard_subtitle_ready
                else R.string.tile_send_clipboard_subtitle_offline
            )
        }
        tile.updateTile()
    }

    private fun launchCollapsedActivity(intent: Intent, requestCode: Int) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pendingIntent = PendingIntent.getActivity(
                this,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            startActivityAndCollapse(pendingIntent)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }

    private companion object {
        const val REQUEST_CODE_CLIPBOARD = 7301
    }
}
