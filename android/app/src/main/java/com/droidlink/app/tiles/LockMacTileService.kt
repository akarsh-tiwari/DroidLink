// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.tiles

import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import com.droidlink.app.productivity.MacRemoteActionKind
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.R
import com.macconnect.app.service.MacConnectService

/**
 * `[FEAT-13]` Lightweight Quick Settings Tile to instantly lock the paired Mac over mTLS 1.3.
 * Zero background polling: strictly event-driven on [onStartListening] and [onClick].
 */
class LockMacTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        refreshTile(justTriggered = false)
    }

    override fun onClick() {
        super.onClick()
        MacConnectService.wakeForEvent(this)
        val action = {
            runCatching {
                val repo = MacConnectApplication.repository(this)
                repo.v2Bridge.continuityV3.triggerMacAction(MacRemoteActionKind.LOCK_SCREEN)
            }
            refreshTile(justTriggered = true)
        }
        if (isLocked) {
            unlockAndRun(action)
        } else {
            action()
        }
    }

    private fun refreshTile(justTriggered: Boolean) {
        val tile = qsTile ?: return
        val connected = runCatching {
            MacConnectApplication.repository(this).sessionManager.isConnected
        }.getOrDefault(false)

        tile.icon = Icon.createWithResource(this, R.drawable.ic_tile_lock_mac)
        tile.label = getString(R.string.tile_lock_mac_label)
        tile.state = when {
            justTriggered -> Tile.STATE_ACTIVE
            connected -> Tile.STATE_INACTIVE
            else -> Tile.STATE_UNAVAILABLE
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = getString(
                when {
                    justTriggered -> R.string.tile_lock_mac_subtitle_locked
                    connected -> R.string.tile_lock_mac_subtitle_ready
                    else -> R.string.tile_send_clipboard_subtitle_offline
                }
            )
        }
        tile.updateTile()
    }
}
