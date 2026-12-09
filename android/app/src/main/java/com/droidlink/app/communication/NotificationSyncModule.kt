package com.droidlink.app.communication

import android.app.Notification
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.Drawable
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Base64
import android.util.LruCache
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.NotificationActionItem
import com.droidlink.app.protocol.NotificationActionPayload
import com.droidlink.app.protocol.NotificationDismissPayload
import com.droidlink.app.protocol.NotificationPostPayload
import com.droidlink.app.protocol.NotificationReplyPayload
import com.droidlink.app.protocol.NotificationSyncRequestPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap

private data class CachedReplyAction(
    val actionId: String,
    val title: String,
    val pendingIntent: PendingIntent,
    val remoteInput: RemoteInput?
)

/**
 * Coordinates Android <-> Mac notification mirroring, RemoteInput inline replies,
 * action execution, and two-way dismissal.
 */
class NotificationSyncModule(
    context: Context,
    private val router: DroidLinkTransportRouter
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.NOTIFICATION_REPLY,
        MessageTypes.NOTIFICATION_DISMISS,
        MessageTypes.NOTIFICATION_ACTION,
        MessageTypes.NOTIFICATION_SYNC_REQUEST
    )

    private val iconBase64Cache = LruCache<String, String>(64)
    private val cachedActionsByKey = ConcurrentHashMap<String, List<CachedReplyAction>>()

    @Volatile
    private var listenerService: DroidLinkNotificationListenerService? = null

    init {
        NotificationSyncBridge.attachModule(this)
    }

    internal fun attachService(service: DroidLinkNotificationListenerService?) {
        listenerService = service
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.NOTIFICATION_REPLY -> {
                val reply = ProtocolCodec.decodePayload(envelope, NotificationReplyPayload.serializer())
                executeRemoteInputReply(reply)
            }
            MessageTypes.NOTIFICATION_DISMISS -> {
                val dismiss = ProtocolCodec.decodePayload(envelope, NotificationDismissPayload.serializer())
                cachedActionsByKey.remove(dismiss.key)
                listenerService?.dismissByKey(dismiss.key)
            }
            MessageTypes.NOTIFICATION_ACTION -> {
                val actionReq = ProtocolCodec.decodePayload(envelope, NotificationActionPayload.serializer())
                executeAction(actionReq)
            }
            MessageTypes.NOTIFICATION_SYNC_REQUEST -> {
                val req = ProtocolCodec.decodePayload(envelope, NotificationSyncRequestPayload.serializer())
                pushAllActiveNotifications(includeIcons = req.includeIcons)
            }
        }
    }

    internal fun onNotificationPosted(sbn: StatusBarNotification, isUpdate: Boolean = false) {
        if (shouldIgnore(sbn)) return
        val payload = buildPayload(sbn, includeIcon = true) ?: return

        scope.launch {
            router.send(
                type = if (isUpdate) MessageTypes.NOTIFICATION_UPDATE else MessageTypes.NOTIFICATION_POST,
                payload = payload,
                serializer = NotificationPostPayload.serializer()
            )
        }
    }

    internal fun onNotificationRemoved(sbn: StatusBarNotification) {
        cachedActionsByKey.remove(sbn.key)
        scope.launch {
            router.send(
                type = MessageTypes.NOTIFICATION_DISMISS,
                payload = NotificationDismissPayload(key = sbn.key, packageName = sbn.packageName),
                serializer = NotificationDismissPayload.serializer()
            )
        }
    }

    private fun pushAllActiveNotifications(includeIcons: Boolean) {
        val active = listenerService?.safeGetActiveNotifications().orEmpty()
        scope.launch {
            for (sbn in active) {
                if (shouldIgnore(sbn)) continue
                val payload = buildPayload(sbn, includeIcon = includeIcons) ?: continue
                router.send(
                    type = MessageTypes.NOTIFICATION_POST,
                    payload = payload,
                    serializer = NotificationPostPayload.serializer()
                )
            }
        }
    }

    private fun shouldIgnore(sbn: StatusBarNotification): Boolean {
        if (sbn.packageName == appContext.packageName) return true
        val notif = sbn.notification ?: return true
        if ((notif.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return true
        if ((notif.flags and Notification.FLAG_ONGOING_EVENT) != 0 && notif.category != Notification.CATEGORY_CALL) {
            return true
        }
        return false
    }

    private fun buildPayload(sbn: StatusBarNotification, includeIcon: Boolean): NotificationPostPayload? {
        val notif = sbn.notification ?: return null
        val extras = notif.extras ?: Bundle.EMPTY

        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
        val subText = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString()
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()

        if (title.isBlank() && text.isBlank() && bigText.isNullOrBlank()) return null

        val pm = appContext.packageManager
        val appName = runCatching {
            val appInfo = pm.getApplicationInfo(sbn.packageName, 0)
            pm.getApplicationLabel(appInfo).toString()
        }.getOrDefault(sbn.packageName)

        val cachedActions = mutableListOf<CachedReplyAction>()
        val wireActions = mutableListOf<NotificationActionItem>()
        var canReply = false
        var replyLabel: String? = null

        notif.actions?.forEachIndexed { idx, action ->
            val actionId = "act_$idx"
            val actionTitle = action.title?.toString() ?: "Action"
            val remoteInput = action.remoteInputs?.firstOrNull()
            val isReply = remoteInput != null
            if (isReply && !canReply) {
                canReply = true
                replyLabel = actionTitle
            }
            if (action.actionIntent != null) {
                cachedActions.add(
                    CachedReplyAction(
                        actionId = actionId,
                        title = actionTitle,
                        pendingIntent = action.actionIntent,
                        remoteInput = remoteInput
                    )
                )
                wireActions.add(NotificationActionItem(id = actionId, title = actionTitle, isReply = isReply))
            }
        }

        if (cachedActions.isNotEmpty()) {
            cachedActionsByKey[sbn.key] = cachedActions
        }

        val iconBase64 = if (includeIcon) loadAppIconBase64(sbn.packageName, pm) else null

        return NotificationPostPayload(
            key = sbn.key,
            packageName = sbn.packageName,
            appName = appName,
            title = title,
            text = text,
            subText = subText,
            bigText = bigText,
            timestamp = sbn.postTime,
            canReply = canReply,
            replyActionLabel = replyLabel,
            isOngoing = sbn.isOngoing,
            category = notif.category,
            groupKey = sbn.groupKey,
            appIconBase64 = iconBase64,
            actions = wireActions
        )
    }

    private fun executeRemoteInputReply(reply: NotificationReplyPayload) {
        val actions = cachedActionsByKey[reply.key] ?: return
        val target = if (!reply.actionId.isNullOrBlank()) {
            actions.firstOrNull { it.actionId == reply.actionId && it.remoteInput != null }
        } else {
            actions.firstOrNull { it.remoteInput != null }
        } ?: return

        val remoteInput = target.remoteInput ?: return
        val localIntent = Intent()
        val resultsBundle = Bundle().apply {
            putCharSequence(remoteInput.resultKey, reply.replyText)
        }
        RemoteInput.addResultsToIntent(arrayOf(remoteInput), localIntent, resultsBundle)
        runCatching {
            target.pendingIntent.send(appContext, 0, localIntent)
        }
    }

    private fun executeAction(actionReq: NotificationActionPayload) {
        val actions = cachedActionsByKey[actionReq.key] ?: return
        val target = actions.firstOrNull { it.actionId == actionReq.actionId } ?: return
        runCatching {
            target.pendingIntent.send()
        }
    }

    private fun loadAppIconBase64(packageName: String, pm: PackageManager): String? {
        iconBase64Cache.get(packageName)?.let { return it }
        return runCatching {
            val drawable = pm.getApplicationIcon(packageName)
            val bitmap = drawableToBitmap(drawable, targetSizePx = 72)
            val baos = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 90, baos)
            val encoded = Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
            iconBase64Cache.put(packageName, encoded)
            encoded
        }.getOrNull()
    }

    private fun drawableToBitmap(drawable: Drawable, targetSizePx: Int): Bitmap {
        if (drawable is BitmapDrawable && drawable.bitmap != null) {
            return Bitmap.createScaledBitmap(drawable.bitmap, targetSizePx, targetSizePx, true)
        }
        val bitmap = Bitmap.createBitmap(targetSizePx, targetSizePx, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, canvas.width, canvas.height)
        drawable.draw(canvas)
        return bitmap
    }
}

object NotificationSyncBridge {
    @Volatile
    private var module: NotificationSyncModule? = null

    @Volatile
    private var service: DroidLinkNotificationListenerService? = null

    fun attachModule(m: NotificationSyncModule) {
        module = m
        m.attachService(service)
    }

    fun attachService(s: DroidLinkNotificationListenerService?) {
        service = s
        module?.attachService(s)
    }

    fun onPosted(sbn: StatusBarNotification) {
        module?.onNotificationPosted(sbn, isUpdate = false)
    }

    fun onRemoved(sbn: StatusBarNotification) {
        module?.onNotificationRemoved(sbn)
    }
}

class DroidLinkNotificationListenerService : NotificationListenerService() {
    override fun onListenerConnected() {
        super.onListenerConnected()
        NotificationSyncBridge.attachService(this)
    }

    override fun onListenerDisconnected() {
        NotificationSyncBridge.attachService(null)
        super.onListenerDisconnected()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn != null) {
            NotificationSyncBridge.onPosted(sbn)
        }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        if (sbn != null) {
            NotificationSyncBridge.onRemoved(sbn)
        }
    }

    fun dismissByKey(key: String) {
        runCatching { cancelNotification(key) }
    }

    fun safeGetActiveNotifications(): Array<StatusBarNotification> =
        runCatching { activeNotifications ?: emptyArray() }.getOrDefault(emptyArray())
}
