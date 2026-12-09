package com.macconnect.app.transfer

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.text.format.Formatter
import androidx.core.app.NotificationCompat
import com.macconnect.app.R
import com.macconnect.app.service.MacConnectService

/**
 * Displays a live transfer speed & ETA notification strictly while a transfer is active,
 * and auto-dismisses it immediately upon completion, cancellation, or failure.
 */
class TransferNotificationController(context: Context) {

    private val appContext = context.applicationContext
    private val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager

    init {
        val channel = NotificationChannel(
            CHANNEL_ID,
            "DroidLink Active Transfers",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Live speed and ETA indicator shown only during active file transfers"
            setShowBadge(false)
        }
        manager?.createNotificationChannel(channel)
    }

    fun updateForJob(job: TransferJob) {
        val nm = manager ?: return
        when (job.state) {
            TransferJob.State.AWAITING_ACCEPTANCE, TransferJob.State.WAITING, TransferJob.State.TRANSFERRING -> {
                val pct = (job.progressFraction * 100f).toInt().coerceIn(0, 100)
                val speedStr = if (job.bytesPerSecond > 0L) {
                    "${Formatter.formatFileSize(appContext, job.bytesPerSecond)}/s"
                } else {
                    "Starting…"
                }
                val etaStr = job.etaSeconds?.let { if (it >= 60) "${it / 60}m ${it % 60}s left" else "${it}s left" } ?: ""
                val detail = listOf(speedStr, etaStr).filter { it.isNotEmpty() }.joinToString(" · ")

                val cancelIntent = Intent(appContext, MacConnectService::class.java).apply {
                    action = MacConnectService.ACTION_CANCEL_TRANSFER
                    putExtra(MacConnectService.EXTRA_SESSION_ID, job.sessionId)
                }
                val cancelPi = PendingIntent.getService(
                    appContext,
                    job.sessionId.hashCode(),
                    cancelIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )

                val directionLabel = if (job.isOutbound) "Sending to ${job.peerName}" else "Receiving from ${job.peerName}"
                val notification = NotificationCompat.Builder(appContext, CHANNEL_ID)
                    .setSmallIcon(R.drawable.ic_tile_link)
                    .setContentTitle("$directionLabel ($pct%)")
                    .setContentText("${job.fileNames.firstOrNull().orEmpty()} · $detail")
                    .setProgress(1000, (job.progressFraction * 1000f).toInt(), job.state == TransferJob.State.WAITING)
                    .setOngoing(true)
                    .setOnlyAlertOnce(true)
                    .addAction(0, "Cancel", cancelPi)
                    .build()

                try {
                    nm.notify(ACTIVE_TRANSFER_ID, notification)
                } catch (_: SecurityException) {
                }
            }

            TransferJob.State.COMPLETED, TransferJob.State.CANCELLED, TransferJob.State.FAILED -> {
                nm.cancel(ACTIVE_TRANSFER_ID)
            }
        }
    }

    companion object {
        private const val CHANNEL_ID = "macconnect_active_transfer"
        private const val ACTIVE_TRANSFER_ID = 4795
    }
}
