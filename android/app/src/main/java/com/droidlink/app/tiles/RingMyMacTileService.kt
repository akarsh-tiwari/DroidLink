// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.tiles

import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.R
import com.macconnect.app.service.MacConnectService

/**
 * `[FEAT-13]` Lightweight Quick Settings Tile for ringing / silencing the paired Mac ("Ring My Mac").
 * Zero background polling: strictly event-driven on [onStartListening] and [onClick].
 */
class RingMyMacTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    override fun onClick() {
        super.onClick()
        MacConnectService.wakeForEvent(this)
        val repo = runCatching { MacConnectApplication.repository(this) }.getOrNull()
        val ringing = repo?.findMacState?.value?.isRinging == true
        if (ringing) {
            runCatching { repo?.stopRingingPairedMac() }
            refreshTile(overrideRinging = false)
        } else {
            runCatching { repo?.ringPairedMac() }
            refreshTile(overrideRinging = true)
        }
    }

    private fun refreshTile(overrideRinging: Boolean? = null) {
        val tile = qsTile ?: return
        val repo = runCatching { MacConnectApplication.repository(this) }.getOrNull()
        val connected = repo?.sessionManager?.isConnected == true
        val ringing = overrideRinging ?: (repo?.findMacState?.value?.isRinging == true)

        tile.icon = Icon.createWithResource(this, R.drawable.ic_tile_ring_mac)
        tile.label = getString(R.string.tile_ring_mac_label)
        tile.state = when {
            ringing -> Tile.STATE_ACTIVE
            connected -> Tile.STATE_INACTIVE
            else -> Tile.STATE_UNAVAILABLE
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = getString(
                when {
                    ringing -> R.string.tile_ring_mac_subtitle_ringing
                    connected -> R.string.tile_ring_mac_subtitle_idle
                    else -> R.string.tile_send_clipboard_subtitle_offline
                }
            )
        }
        tile.updateTile()
    }
}
