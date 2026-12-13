package com.macconnect.app.sync

import android.app.Notification
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.protocol.InputGuard
import com.macconnect.app.protocol.NotificationDismissPayload
import com.macconnect.app.protocol.NotificationPostPayload
import java.util.concurrent.ConcurrentHashMap

class MacConnectNotificationListener : NotificationListenerService() {

    private data class CachedReplyAction(
        val pendingIntent: android.app.PendingIntent,
        val remoteInputs: Array<RemoteInput>
    )

    override fun onListenerConnected() {
        super.onListenerConnected()
        instance = this
    }

    override fun onListenerDisconnected() {
        if (instance === this) instance = null
        replyActionsCache.clear()
        super.onListenerDisconnected()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        val statusNotif = sbn ?: return
        val repo = MacConnectApplication.repositoryOrNull() ?: return
        if (!repo.settings.value.notificationSyncEnabled) return

        if (statusNotif.packageName == packageName) return
        if (!com.droidlink.app.communication.NotificationSyncBridge.isPackageAllowed(statusNotif.packageName)) return
        val notif = statusNotif.notification ?: return
        if ((notif.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return
        if (statusNotif.isOngoing) return

        val extras = notif.extras ?: Bundle.EMPTY
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim()
        val subText = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim()
        val body = (bigText?.takeIf { it.isNotEmpty() } ?: subText).orEmpty()
        if (title.isEmpty() && body.isEmpty()) return

        val appName = try {
            val info = packageManager.getApplicationInfo(statusNotif.packageName, 0)
            packageManager.getApplicationLabel(info).toString()
        } catch (_: Exception) {
            statusNotif.packageName
        }

        var canReply = false
        val actionTitles = mutableListOf<String>()
        for (action in notif.actions.orEmpty()) {
            val titleStr = action.title?.toString()?.trim().orEmpty()
            if (titleStr.isNotEmpty()) actionTitles.add(titleStr)
            val inputs = action.remoteInputs
            if (!inputs.isNullOrEmpty() && action.actionIntent != null && !canReply) {
                canReply = true
                replyActionsCache[statusNotif.key] = CachedReplyAction(action.actionIntent, inputs)
            }
        }

        repo.sendNotificationPosted(
            NotificationPostPayload(
                notifKey = statusNotif.key,
                packageName = statusNotif.packageName,
                appName = InputGuard.sanitizeLabel(appName, statusNotif.packageName),
                title = title.take(200),
                body = body.take(1000),
                timestampMs = statusNotif.postTime,
                canReply = canReply,
                actions = actionTitles.take(4),
                category = notif.category
            )
        )
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        val key = sbn?.key ?: return
        replyActionsCache.remove(key)
        val repo = MacConnectApplication.repositoryOrNull() ?: return
        if (repo.settings.value.notificationSyncEnabled) {
            repo.sendNotificationDismissed(NotificationDismissPayload(key))
        }
    }

    companion object {
        @Volatile private var instance: MacConnectNotificationListener? = null
        private val replyActionsCache = ConcurrentHashMap<String, CachedReplyAction>()

        fun dismissFromMac(notifKey: String) {
            try {
                instance?.cancelNotification(notifKey)
                replyActionsCache.remove(notifKey)
            } catch (_: Exception) {
            }
        }

        fun sendInlineReplyFromMac(context: Context, notifKey: String, replyText: String): Boolean {
            val cached = replyActionsCache[notifKey] ?: return false
            return try {
                val fillIn = Intent().addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
                val results = Bundle()
                for (ri in cached.remoteInputs) {
                    results.putCharSequence(ri.resultKey, replyText)
                }
                RemoteInput.addResultsToIntent(cached.remoteInputs, fillIn, results)
                cached.pendingIntent.send(context, 0, fillIn)
                true
            } catch (_: Exception) {
                false
            }
        }
    }
}
