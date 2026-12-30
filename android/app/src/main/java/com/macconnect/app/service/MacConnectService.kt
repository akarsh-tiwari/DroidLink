package com.macconnect.app.service

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.R
import com.macconnect.app.sync.ClipboardSyncActivity
import com.macconnect.app.transfer.TransferJob
import com.macconnect.app.ui.MainActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch

class MacConnectService : Service() {

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var streamWakeLock: PowerManager.WakeLock? = null
    private var currentForegroundTypeMask: Int = 0

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
        promoteForeground(
            notification = buildStatusNotification("Passive standby · 0% idle battery"),
            typeMask = computeForegroundServiceTypes(
                webcamVideoActive = false,
                webcamAudioActive = false,
                reverseAudioActive = false
            )
        )

        val repo = MacConnectApplication.repository(this)
        repo.startEventDrivenEngine()

        serviceScope.launch {
            val remoteDisplayFlow = combine(
                repo.v2Bridge.macRemoteDesktop.state,
                repo.v2Bridge.sidecarDisplay.state
            ) { remote, sidecar ->
                (remote.active || remote.connecting) to sidecar.active
            }
            val baseStreamFlow = combine(
                repo.webcamState,
                repo.reverseAudioState,
                repo.mirrorState,
                repo.transferJobs,
                repo.chunkedTelemetry
            ) { webcam, reverseAudio, mirror, jobs, chunked ->
                val activeTransfer = jobs.any {
                    it.state == TransferJob.State.TRANSFERRING || it.state == TransferJob.State.WAITING
                } || chunked.isNotEmpty()
                val webcamVideoActive = webcam.isStreaming && !webcam.isAudioOnly
                val webcamAudioActive = webcam.isStreaming
                val reverseAudioActive = reverseAudio.isStreaming
                val mirrorActive = mirror.isActive
                ActiveWorkload(
                    webcamVideoActive = webcamVideoActive,
                    webcamAudioActive = webcamAudioActive,
                    webcamFps = webcam.fps.toInt(),
                    reverseAudioActive = reverseAudioActive,
                    mirrorActive = mirrorActive,
                    remoteDesktopActive = false,
                    sidecarActive = false,
                    activeTransfer = activeTransfer
                )
            }
            val streamAndTransferFlow = combine(baseStreamFlow, remoteDisplayFlow) { base, (remoteActive, sidecarActive) ->
                base.copy(
                    remoteDesktopActive = remoteActive,
                    sidecarActive = sidecarActive
                )
            }
            combine(repo.connectionState, streamAndTransferFlow) { conn, work ->
                val summary = when {
                    work.webcamVideoActive -> "Virtual Webcam live (${work.webcamFps} FPS · mTLS)"
                    work.webcamAudioActive -> "Virtual Mic live · mTLS 1.3"
                    work.mirrorActive -> "Screen Mirroring live · mTLS 1.3"
                    work.remoteDesktopActive -> "Mac Remote Desktop live · mTLS 1.3"
                    work.sidecarActive -> "Sidecar Display live · mTLS 1.3"
                    work.reverseAudioActive -> "Reverse Audio playing from Mac"
                    work.activeTransfer -> "Transferring files over mTLS 1.3…"
                    conn.isConnected && conn.activeMac != null -> {
                        "Connected to ${conn.activeMac.name} (${conn.transportLabel})"
                    }
                    conn.sleepingIdle -> "Passive standby · 0% idle battery"
                    else -> "Searching nearby (_droidlink._tcp)"
                }
                val targetTypes = computeForegroundServiceTypes(
                    webcamVideoActive = work.webcamVideoActive,
                    webcamAudioActive = work.webcamAudioActive,
                    reverseAudioActive = work.reverseAudioActive
                )
                val needsWakeLock = work.webcamVideoActive ||
                    work.webcamAudioActive ||
                    work.reverseAudioActive ||
                    work.mirrorActive ||
                    work.remoteDesktopActive ||
                    work.sidecarActive ||
                    work.activeTransfer
                Triple(summary, targetTypes, needsWakeLock)
            }.collectLatest { (summary, targetTypes, needsWakeLock) ->
                updateWakeLock(needsWakeLock)
                repo.v2Bridge.ecoPower.updateActiveStreamOrTransfer(needsWakeLock)
                val notification = buildStatusNotification(summary)
                if (targetTypes != currentForegroundTypeMask) {
                    promoteForeground(notification, targetTypes)
                } else {
                    val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                    nm?.notify(STATUS_NOTIFICATION_ID, notification)
                }
            }
        }
    }

    private data class ActiveWorkload(
        val webcamVideoActive: Boolean,
        val webcamAudioActive: Boolean,
        val webcamFps: Int,
        val reverseAudioActive: Boolean,
        val mirrorActive: Boolean,
        val remoteDesktopActive: Boolean,
        val sidecarActive: Boolean,
        val activeTransfer: Boolean
    )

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
                releaseWakeLock()
                repo.stopEngine()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_QUIT -> {
                releaseWakeLock()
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
        releaseWakeLock()
        serviceScope.cancel()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun computeForegroundServiceTypes(
        webcamVideoActive: Boolean,
        webcamAudioActive: Boolean,
        reverseAudioActive: Boolean
    ): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return 0
        var mask = ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE or
            ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC

        if (reverseAudioActive) {
            mask = mask or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            if (webcamVideoActive && hasPermission(Manifest.permission.CAMERA)) {
                mask = mask or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
            }
            if (webcamAudioActive && hasPermission(Manifest.permission.RECORD_AUDIO)) {
                mask = mask or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            }
        }
        return mask
    }

    private fun promoteForeground(notification: Notification, typeMask: Int) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                startForeground(STATUS_NOTIFICATION_ID, notification, typeMask)
                currentForegroundTypeMask = typeMask
            } catch (_: SecurityException) {
                val safeFallback = ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE or
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                runCatching {
                    startForeground(STATUS_NOTIFICATION_ID, notification, safeFallback)
                    currentForegroundTypeMask = safeFallback
                }
            }
        } else {
            startForeground(STATUS_NOTIFICATION_ID, notification)
            currentForegroundTypeMask = 0
        }
    }

    private fun updateWakeLock(needed: Boolean) {
        if (needed) {
            if (streamWakeLock?.isHeld == true) return
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            val wl = streamWakeLock ?: pm.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "DroidLink:ActiveStreamWakeLock"
            ).apply {
                setReferenceCounted(false)
                streamWakeLock = this
            }
            runCatching { wl.acquire(60 * 60 * 1000L) }
        } else {
            releaseWakeLock()
        }
    }

    private fun releaseWakeLock() {
        runCatching {
            if (streamWakeLock?.isHeld == true) {
                streamWakeLock?.release()
            }
        }
    }

    private fun hasPermission(permission: String): Boolean =
        ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED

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
