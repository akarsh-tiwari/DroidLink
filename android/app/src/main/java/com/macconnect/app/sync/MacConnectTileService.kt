package com.macconnect.app.sync

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.text.format.Formatter
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.service.MacConnectService
import com.macconnect.app.transfer.TransferJob

class MacConnectTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        val repo = MacConnectApplication.repository(this)
        val conn = repo.connectionState.value
        val activeJob = repo.transferJobs.value.firstOrNull { it.state == TransferJob.State.TRANSFERRING }

        qsTile?.apply {
            state = if (conn.isConnected) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
            label = "Sync Mac Clipboard"
            subtitle = when {
                activeJob != null && activeJob.bytesPerSecond > 0 ->
                    "${Formatter.formatFileSize(this@MacConnectTileService, activeJob.bytesPerSecond)}/s"
                conn.isConnected -> conn.activeMac?.name ?: "Connected"
                else -> "Tap to Wake & Sync"
            }
            updateTile()
        }
    }

    override fun onClick() {
        super.onClick()
        MacConnectService.wakeForEvent(this)
        val intent = Intent(this, ClipboardSyncActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pi = PendingIntent.getActivity(
                this,
                201,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            startActivityAndCollapse(pi)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }
}
