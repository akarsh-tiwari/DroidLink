package com.macconnect.app.ui

import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.service.MacConnectService

class MainActivity : ComponentActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val repo = MacConnectApplication.repository(this)
        if (repo.settings.value.backgroundListenerEnabled) {
            MacConnectService.wakeForEvent(this)
        } else {
            repo.startEventDrivenEngine()
        }

        handleDeepLink(intent)

        setContent {
            val settings by repo.settings.collectAsState()
            MacConnectTheme(preference = settings.themePreference) {
                MacConnectDashboardScreen(repository = repo)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleDeepLink(intent)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            val repo = MacConnectApplication.repository(this)
            if (repo.settings.value.clipboardSyncEnabled && repo.sessionManager.isConnected) {
                repo.clipboardBridge.readAndSendCurrentClipboard(force = false)
            }
        }
    }

    private fun handleDeepLink(intent: Intent?) {
        val incoming = intent ?: return
        val widgetAction = incoming.getStringExtra(com.droidlink.app.widget.DroidLinkWidgetStateStore.EXTRA_WIDGET_ACTION)
        if (!widgetAction.isNullOrBlank()) {
            MacConnectApplication.repository(this).dispatchWidgetAction(widgetAction)
            incoming.removeExtra(com.droidlink.app.widget.DroidLinkWidgetStateStore.EXTRA_WIDGET_ACTION)
        }
        val tileAction = incoming.getStringExtra(com.droidlink.app.tiles.ScreenMirrorTileService.EXTRA_TILE_ACTION)
        if (tileAction == com.droidlink.app.tiles.ScreenMirrorTileService.ACTION_START_MIRROR) {
            MacConnectApplication.repository(this).dispatchWidgetAction(
                com.droidlink.app.tiles.ScreenMirrorTileService.ACTION_START_MIRROR
            )
            incoming.removeExtra(com.droidlink.app.tiles.ScreenMirrorTileService.EXTRA_TILE_ACTION)
        }
        if (incoming.action == Intent.ACTION_VIEW) {
            val dataStr = incoming.dataString ?: return
            if (dataStr.startsWith("dl2://", ignoreCase = true) ||
                dataStr.startsWith("droidlink://pair", ignoreCase = true) ||
                dataStr.startsWith("macconnect://pair", ignoreCase = true)
            ) {
                if (MacConnectApplication.repository(this).pairWithQrString(dataStr)) {
                    Toast.makeText(this, "DroidLink: pairing with Mac…", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }
}
