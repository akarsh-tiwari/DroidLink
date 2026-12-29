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
 * `[FEAT-13]` Lightweight Quick Settings Tile for toggling Virtual Webcam streaming to macOS.
 * Zero background polling: strictly event-driven on [onStartListening] and [onClick].
 */
class VirtualWebcamTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    override fun onClick() {
        super.onClick()
        MacConnectService.wakeForEvent(this)
        val action = {
            val repo = runCatching { MacConnectApplication.repository(this) }.getOrNull()
            val streaming = repo?.webcamState?.value?.isStreaming == true
            if (streaming) {
                runCatching { repo?.stopVirtualWebcam() }
                refreshTile(overrideActive = false)
            } else {
                runCatching { repo?.startVirtualWebcam() }
                refreshTile(overrideActive = true)
            }
        }
        if (isLocked) {
            unlockAndRun(action)
        } else {
            action()
        }
    }

    private fun refreshTile(overrideActive: Boolean? = null) {
        val tile = qsTile ?: return
        val repo = runCatching { MacConnectApplication.repository(this) }.getOrNull()
        val connected = repo?.sessionManager?.isConnected == true
        val streaming = overrideActive ?: (repo?.webcamState?.value?.isStreaming == true)

        tile.icon = Icon.createWithResource(this, R.drawable.ic_tile_virtual_webcam)
        tile.label = getString(R.string.tile_virtual_webcam_label)
        tile.state = when {
            streaming -> Tile.STATE_ACTIVE
            connected -> Tile.STATE_INACTIVE
            else -> Tile.STATE_UNAVAILABLE
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = getString(
                when {
                    streaming -> R.string.tile_virtual_webcam_subtitle_active
                    connected -> R.string.tile_virtual_webcam_subtitle_idle
                    else -> R.string.tile_send_clipboard_subtitle_offline
                }
            )
        }
        tile.updateTile()
    }
}
