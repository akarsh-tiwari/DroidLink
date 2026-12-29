// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.tiles

import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import com.droidlink.app.protocol.MirrorStartPayload
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.R
import com.macconnect.app.service.MacConnectService
import com.macconnect.app.ui.MainActivity

/**
 * `[FEAT-13]` Lightweight Quick Settings Tile for Zero-ADB Screen Mirroring.
 * - If mirroring is active: stops immediately without leaving Quick Settings.
 * - If idle: queues a Mirror start request and opens [MainActivity] for Android MediaProjection consent.
 * Zero background polling: strictly event-driven.
 */
class ScreenMirrorTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    override fun onClick() {
        super.onClick()
        MacConnectService.wakeForEvent(this)
        val repo = runCatching { MacConnectApplication.repository(this) }.getOrNull()
        val isActive = repo?.mirrorState?.value?.isActive == true
        if (isActive) {
            runCatching { repo?.v2Bridge?.zeroAdbMirror?.stopMirroring() }
            refreshTile(overrideActive = false)
            return
        }

        // Queue pending mirror request so MainActivity prompts for MediaProjection consent immediately.
        runCatching {
            repo?.v2Bridge?.zeroAdbMirror?.requestMirrorFromSingleApp(
                config = MirrorStartPayload(),
                requestedByDeviceId = "qs_tile"
            )
        }
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            putExtra(EXTRA_TILE_ACTION, ACTION_START_MIRROR)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pendingIntent = PendingIntent.getActivity(
                this,
                REQUEST_CODE_MIRROR,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            startActivityAndCollapse(pendingIntent)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(launchIntent)
        }
        refreshTile()
    }

    private fun refreshTile(overrideActive: Boolean? = null) {
        val tile = qsTile ?: return
        val repo = runCatching { MacConnectApplication.repository(this) }.getOrNull()
        val connected = repo?.sessionManager?.isConnected == true
        val active = overrideActive ?: (repo?.mirrorState?.value?.isActive == true)

        tile.icon = Icon.createWithResource(this, R.drawable.ic_tile_screen_mirror)
        tile.label = getString(R.string.tile_screen_mirror_label)
        tile.state = when {
            active -> Tile.STATE_ACTIVE
            connected -> Tile.STATE_INACTIVE
            else -> Tile.STATE_UNAVAILABLE
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = getString(
                when {
                    active -> R.string.tile_screen_mirror_subtitle_active
                    connected -> R.string.tile_screen_mirror_subtitle_idle
                    else -> R.string.tile_send_clipboard_subtitle_offline
                }
            )
        }
        tile.updateTile()
    }

    companion object {
        const val EXTRA_TILE_ACTION = "com.droidlink.app.EXTRA_QS_TILE_ACTION"
        const val ACTION_START_MIRROR = "start_screen_mirror"
        private const val REQUEST_CODE_MIRROR = 7302
    }
}
