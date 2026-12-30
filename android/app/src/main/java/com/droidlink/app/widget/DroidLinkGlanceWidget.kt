package com.droidlink.app.widget

import android.content.Context
import android.content.Intent
import androidx.compose.runtime.Composable
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.action.ActionParameters
import androidx.glance.action.actionParametersOf
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetManager
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.action.ActionCallback
import androidx.glance.appwidget.action.actionRunCallback
import androidx.glance.appwidget.action.actionStartActivity
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.provideContent
import androidx.glance.appwidget.updateAll
import androidx.glance.background
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.width
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import com.droidlink.app.control.FindMyMacBridge
import com.droidlink.app.transfer.ClipboardTileBridge
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.sync.ClipboardSyncActivity
import com.macconnect.app.ui.MainActivity

data class DroidLinkWidgetSnapshot(
    val macName: String = "No Mac Paired",
    val isConnected: Boolean = false,
    val transportLabel: String = "Offline",
    val macBatteryPercent: Int? = null,
    val macBatteryCharging: Boolean = false,
    val lastActionStatus: String? = null,
    val updatedAtMs: Long = 0L,
    val rttMs: Int? = null,
    val ecoProfileLabel: String = "Balanced Auto",
    val pendingOfflineQueueCount: Int = 0
)

object DroidLinkWidgetStateStore {
    private const val PREFS_NAME = "droidlink_widget_snapshot_v3"
    private const val KEY_MAC_NAME = "mac_name"
    private const val KEY_CONNECTED = "is_connected"
    private const val KEY_TRANSPORT = "transport"
    private const val KEY_MAC_BATTERY = "mac_battery"
    private const val KEY_MAC_CHARGING = "mac_charging"
    private const val KEY_LAST_STATUS = "last_status"
    private const val KEY_UPDATED_MS = "updated_ms"
    private const val KEY_RTT_MS = "rtt_ms"
    private const val KEY_ECO_PROFILE = "eco_profile"
    private const val KEY_OFFLINE_QUEUE = "offline_queue_count"

    const val EXTRA_WIDGET_ACTION = "com.droidlink.app.EXTRA_WIDGET_ACTION"
    const val ACTION_SEND_FILE = "send_file"

    fun read(context: Context): DroidLinkWidgetSnapshot {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val rawBattery = prefs.getInt(KEY_MAC_BATTERY, -1)
        val rawRtt = prefs.getInt(KEY_RTT_MS, -1)
        return DroidLinkWidgetSnapshot(
            macName = prefs.getString(KEY_MAC_NAME, "No Mac Paired") ?: "No Mac Paired",
            isConnected = prefs.getBoolean(KEY_CONNECTED, false),
            transportLabel = prefs.getString(KEY_TRANSPORT, "Offline") ?: "Offline",
            macBatteryPercent = rawBattery.takeIf { it in 0..100 },
            macBatteryCharging = prefs.getBoolean(KEY_MAC_CHARGING, false),
            lastActionStatus = prefs.getString(KEY_LAST_STATUS, null),
            updatedAtMs = prefs.getLong(KEY_UPDATED_MS, 0L),
            rttMs = rawRtt.takeIf { it >= 0 },
            ecoProfileLabel = prefs.getString(KEY_ECO_PROFILE, "Balanced Auto") ?: "Balanced Auto",
            pendingOfflineQueueCount = prefs.getInt(KEY_OFFLINE_QUEUE, 0).coerceAtLeast(0)
        )
    }

    fun write(context: Context, snapshot: DroidLinkWidgetSnapshot) {
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_MAC_NAME, snapshot.macName)
            .putBoolean(KEY_CONNECTED, snapshot.isConnected)
            .putString(KEY_TRANSPORT, snapshot.transportLabel)
            .putInt(KEY_MAC_BATTERY, snapshot.macBatteryPercent ?: -1)
            .putBoolean(KEY_MAC_CHARGING, snapshot.macBatteryCharging)
            .putString(KEY_LAST_STATUS, snapshot.lastActionStatus)
            .putLong(KEY_UPDATED_MS, snapshot.updatedAtMs)
            .putInt(KEY_RTT_MS, snapshot.rttMs ?: -1)
            .putString(KEY_ECO_PROFILE, snapshot.ecoProfileLabel)
            .putInt(KEY_OFFLINE_QUEUE, snapshot.pendingOfflineQueueCount.coerceAtLeast(0))
            .apply()
    }

    suspend fun updateAndRefreshWidgets(context: Context, snapshot: DroidLinkWidgetSnapshot) {
        write(context, snapshot)
        runCatching {
            val manager = GlanceAppWidgetManager(context.applicationContext)
            if (manager.getGlanceIds(DroidLinkGlanceWidget::class.java).isNotEmpty()) {
                DroidLinkGlanceWidget().updateAll(context.applicationContext)
            }
        }
    }
}

class PushClipboardWidgetAction : ActionCallback {
    override suspend fun onAction(context: Context, glanceId: GlanceId, parameters: ActionParameters) {
        val clipboardIntent = Intent(context.applicationContext, ClipboardSyncActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_NO_ANIMATION or
                Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val launchedForeground = runCatching {
            context.applicationContext.startActivity(clipboardIntent)
            true
        }.getOrDefault(false)
        if (!launchedForeground) {
            val repo = MacConnectApplication.repository(context)
            repo.pushClipboardNow()
            ClipboardTileBridge.triggerPushFromTile()
        }
        val prev = DroidLinkWidgetStateStore.read(context)
        DroidLinkWidgetStateStore.updateAndRefreshWidgets(
            context,
            prev.copy(lastActionStatus = "Clipboard pushed via mTLS", updatedAtMs = System.currentTimeMillis())
        )
    }
}

class RingMacWidgetAction : ActionCallback {
    override suspend fun onAction(context: Context, glanceId: GlanceId, parameters: ActionParameters) {
        val triggered = FindMyMacBridge.ringFromWidget()
        if (!triggered) {
            MacConnectApplication.repository(context).ringPairedMac()
        }
        val prev = DroidLinkWidgetStateStore.read(context)
        DroidLinkWidgetStateStore.updateAndRefreshWidgets(
            context,
            prev.copy(lastActionStatus = "Ringing Mac…", updatedAtMs = System.currentTimeMillis())
        )
    }
}

/**
 * DroidLink v3.1.0 Flagship Home-Screen Widget built with Jetpack Glance.
 * Displays live paired-Mac connection, transport + RTT telemetry, Eco Power profile,
 * Offline Queue count, Mac battery pill, and 1-tap Continuity actions:
 * - Send File (opens DroidLink file picker directly)
 * - Push Clipboard
 * - Find My Mac
 */
class DroidLinkGlanceWidget : GlanceAppWidget() {

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val snapshot = DroidLinkWidgetStateStore.read(context)
        provideContent {
            GlanceTheme {
                DroidLinkWidgetContent(context = context, snapshot = snapshot)
            }
        }
    }
}

@Composable
private fun DroidLinkWidgetContent(
    context: Context,
    snapshot: DroidLinkWidgetSnapshot
) {
    val sendFileIntent = Intent(context, MainActivity::class.java).apply {
        flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
        putExtra(DroidLinkWidgetStateStore.EXTRA_WIDGET_ACTION, DroidLinkWidgetStateStore.ACTION_SEND_FILE)
    }

    val clipboardIntent = Intent(context, ClipboardSyncActivity::class.java).apply {
        flags = Intent.FLAG_ACTIVITY_NEW_TASK or
            Intent.FLAG_ACTIVITY_NO_ANIMATION or
            Intent.FLAG_ACTIVITY_CLEAR_TOP
    }

    val openAppIntent = Intent(context, MainActivity::class.java).apply {
        flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
    }

    Column(
        modifier = GlanceModifier
            .fillMaxSize()
            .cornerRadius(22.dp)
            .background(GlanceTheme.colors.widgetBackground)
            .padding(14.dp)
            .clickable(actionStartActivity(openAppIntent))
    ) {
        // Header: Mac name, live transport + RTT + Eco badge, and battery pill
        Row(
            modifier = GlanceModifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(modifier = GlanceModifier.defaultWeight()) {
                Text(
                    text = snapshot.macName,
                    style = TextStyle(
                        color = GlanceTheme.colors.onSurface,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.Bold
                    ),
                    maxLines = 1
                )
                val rttSegment = snapshot.rttMs?.let { " · ${it}ms" } ?: ""
                val statusLine = if (snapshot.isConnected) {
                    "● ${snapshot.transportLabel}$rttSegment · mTLS 1.3"
                } else {
                    "Standby · ${snapshot.ecoProfileLabel}"
                }
                Text(
                    text = snapshot.lastActionStatus ?: statusLine,
                    style = TextStyle(
                        color = GlanceTheme.colors.onSurfaceVariant,
                        fontSize = 11.sp
                    ),
                    maxLines = 1
                )
            }

            Spacer(modifier = GlanceModifier.width(8.dp))

            val batteryText = snapshot.macBatteryPercent?.let { pct ->
                if (snapshot.macBatteryCharging) "⚡$pct%" else "$pct%"
            } ?: if (snapshot.isConnected) "Live" else "Eco"

            Box(
                modifier = GlanceModifier
                    .cornerRadius(12.dp)
                    .background(
                        if (snapshot.isConnected) GlanceTheme.colors.primaryContainer
                        else GlanceTheme.colors.surfaceVariant
                    )
                    .padding(horizontal = 10.dp, vertical = 5.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    text = batteryText,
                    style = TextStyle(
                        color = if (snapshot.isConnected) GlanceTheme.colors.onPrimaryContainer
                        else GlanceTheme.colors.onSurfaceVariant,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold
                    )
                )
            }
        }

        Spacer(modifier = GlanceModifier.height(8.dp))

        // Compact Telemetry Pill Strip: Eco Profile + Offline Queue Badge
        Row(
            modifier = GlanceModifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                modifier = GlanceModifier
                    .cornerRadius(10.dp)
                    .background(GlanceTheme.colors.surfaceVariant)
                    .padding(horizontal = 8.dp, vertical = 3.dp)
            ) {
                Text(
                    text = "Eco: ${snapshot.ecoProfileLabel}",
                    style = TextStyle(
                        color = GlanceTheme.colors.onSurfaceVariant,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Medium
                    ),
                    maxLines = 1
                )
            }

            Spacer(modifier = GlanceModifier.width(6.dp))

            if (snapshot.pendingOfflineQueueCount > 0) {
                Box(
                    modifier = GlanceModifier
                        .cornerRadius(10.dp)
                        .background(GlanceTheme.colors.tertiaryContainer)
                        .padding(horizontal = 8.dp, vertical = 3.dp)
                ) {
                    Text(
                        text = "${snapshot.pendingOfflineQueueCount} queued",
                        style = TextStyle(
                            color = GlanceTheme.colors.onTertiaryContainer,
                            fontSize = 10.sp,
                            fontWeight = FontWeight.Bold
                        ),
                        maxLines = 1
                    )
                }
            } else {
                Text(
                    text = "DroidLink v3.1.0",
                    style = TextStyle(
                        color = GlanceTheme.colors.onSurfaceVariant,
                        fontSize = 10.sp
                    ),
                    maxLines = 1
                )
            }
        }

        Spacer(modifier = GlanceModifier.height(10.dp))

        // 1-Tap Action Buttons Row (48.dp touch targets)
        Row(
            modifier = GlanceModifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            WidgetQuickActionButton(
                label = "Send File",
                modifier = GlanceModifier
                    .defaultWeight()
                    .clickable(actionStartActivity(sendFileIntent)),
                primary = true
            )
            Spacer(modifier = GlanceModifier.width(8.dp))
            WidgetQuickActionButton(
                label = "Push Clip",
                modifier = GlanceModifier
                    .defaultWeight()
                    .clickable(actionStartActivity(clipboardIntent)),
                primary = false
            )
            Spacer(modifier = GlanceModifier.width(8.dp))
            WidgetQuickActionButton(
                label = "Find Mac",
                modifier = GlanceModifier
                    .defaultWeight()
                    .clickable(actionRunCallback<RingMacWidgetAction>(actionParametersOf())),
                primary = false
            )
        }
    }
}

@Composable
private fun WidgetQuickActionButton(
    label: String,
    modifier: GlanceModifier,
    primary: Boolean
) {
    Box(
        modifier = modifier
            .height(48.dp)
            .cornerRadius(14.dp)
            .background(
                if (primary) GlanceTheme.colors.primary
                else GlanceTheme.colors.secondaryContainer
            )
            .padding(horizontal = 8.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = label,
            style = TextStyle(
                color = if (primary) GlanceTheme.colors.onPrimary
                else GlanceTheme.colors.onSecondaryContainer,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium
            ),
            maxLines = 1
        )
    }
}

class DroidLinkGlanceWidgetReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget: GlanceAppWidget = DroidLinkGlanceWidget()
}
