package com.macconnect.app.service

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.R
import com.macconnect.app.sync.ClipboardSyncActivity
import com.macconnect.app.ui.MainActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

class MacConnectService : Service() {

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
        promoteForeground(buildStatusNotification("Passive standby · 0% idle battery"))

        val repo = MacConnectApplication.repository(this)
        repo.startEventDrivenEngine()

        serviceScope.launch {
            repo.connectionState.collectLatest { state ->
                val summary = when {
                    state.isConnected && state.activeMac != null -> {
                        "Connected to ${state.activeMac.name} (${state.transportLabel})"
                    }
                    state.sleepingIdle -> "Standby · awaiting Wi-Fi or Share event"
                    else -> "Searching nearby (_droidlink._tcp)"
                }
                val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                nm?.notify(STATUS_NOTIFICATION_ID, buildStatusNotification(summary))
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val repo = MacConnectApplication.repository(this)
        when (intent?.action) {
            ACTION_WAKE -> repo.wakeAndReconnectIfNeeded()
            ACTION_DISCONNECT -> repo.disconnectCurrentMac()
            ACTION_CANCEL_TRANSFER -> {
                val sid = intent.getStringExtra(EXTRA_SESSION_ID)
                if (!sid.isNullOrEmpty()) repo.cancelTransferById(sid)
            }
            ACTION_STOP -> {
                repo.stopEngine()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_QUIT -> {
                repo.stopEngine()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                android.os.Process.killProcess(android.os.Process.myPid())
                return START_NOT_STICKY
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        serviceScope.cancel()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun promoteForeground(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                STATUS_NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
            )
        } else {
            startForeground(STATUS_NOTIFICATION_ID, notification)
        }
    }

    private fun ensureChannel() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "DroidLink Continuity Link",
            NotificationManager.IMPORTANCE_MIN
        ).apply {
            description = "Silent event-driven standby for instant Mac ↔ Android transfers"
            setShowBadge(false)
        }
        nm.createNotificationChannel(channel)
    }

    private fun buildStatusNotification(contentText: String): Notification {
        val openPi = PendingIntent.getActivity(
            this,
            100,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val clipPi = PendingIntent.getActivity(
            this,
            101,
            Intent(this, ClipboardSyncActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val stopPi = PendingIntent.getService(
            this,
            102,
            Intent(this, MacConnectService::class.java).apply { action = ACTION_STOP },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val quitPi = PendingIntent.getService(
            this,
            103,
            Intent(this, MacConnectService::class.java).apply { action = ACTION_QUIT },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_tile_link)
            .setContentTitle("DroidLink")
            .setContentText(contentText)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(openPi)
            .addAction(0, "Push Clipboard", clipPi)
            .addAction(0, "Sleep", stopPi)
            .addAction(0, "Quit", quitPi)
            .build()
    }

    companion object {
        private const val CHANNEL_ID = "macconnect_passive_link"
        private const val STATUS_NOTIFICATION_ID = 4792
        const val ACTION_WAKE = "com.macconnect.app.ACTION_WAKE"
        const val ACTION_DISCONNECT = "com.macconnect.app.ACTION_DISCONNECT"
        const val ACTION_CANCEL_TRANSFER = "com.macconnect.app.ACTION_CANCEL_TRANSFER"
        const val ACTION_STOP = "com.macconnect.app.ACTION_STOP"
        const val ACTION_QUIT = "com.macconnect.app.ACTION_QUIT"
        const val EXTRA_SESSION_ID = "session_id"

        fun wakeForEvent(context: Context) {
            val intent = Intent(context, MacConnectService::class.java).apply { action = ACTION_WAKE }
            try {
                ContextCompat.startForegroundService(context.applicationContext, intent)
            } catch (_: Exception) {
                MacConnectApplication.repository(context).startEventDrivenEngine()
            }
        }
    }
}
