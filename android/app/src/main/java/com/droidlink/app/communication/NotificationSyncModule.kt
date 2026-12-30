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
import com.droidlink.app.productivity.db.DroidLinkProductivityDatabase
import com.droidlink.app.productivity.db.NotificationFilterDao
import com.droidlink.app.productivity.db.NotificationFilterEntity
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.InstalledAppInfo
import com.droidlink.app.protocol.InstalledAppsRequestPayload
import com.droidlink.app.protocol.InstalledAppsResponsePayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.NotificationActionItem
import com.droidlink.app.protocol.NotificationActionPayload
import com.droidlink.app.protocol.NotificationDismissPayload
import com.droidlink.app.protocol.NotificationFilterRule
import com.droidlink.app.protocol.NotificationFilterSyncPayload
import com.droidlink.app.protocol.NotificationPostPayload
import com.droidlink.app.protocol.NotificationReplyPayload
import com.droidlink.app.protocol.NotificationSyncRequestPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap

private data class CachedReplyAction(
    val actionId: String,
    val title: String,
    val semanticAction: String,
    val pendingIntent: PendingIntent,
    val remoteInput: RemoteInput?
)

/**
 * Classifies Android Notification.Action labels and RemoteInputs into canonical semantic actions
 * so macOS renders native UNNotificationAction buttons ("Reply", "Mark as Read", "Archive", "Delete").
 */
object NotificationActionClassifier {
    const val SEMANTIC_REPLY = "reply"
    const val SEMANTIC_MARK_READ = "mark_read"
    const val SEMANTIC_ARCHIVE = "archive"
    const val SEMANTIC_DELETE = "delete"
    const val SEMANTIC_CUSTOM = "custom"

    fun classify(title: String, hasRemoteInput: Boolean): String {
        if (hasRemoteInput) return SEMANTIC_REPLY
        val normalized = title.trim().lowercase()
        return when {
            normalized.contains("mark as read") || normalized.contains("mark read") || normalized == "read" -> SEMANTIC_MARK_READ
            normalized.contains("archive") -> SEMANTIC_ARCHIVE
            normalized.contains("delete") || normalized.contains("trash") || normalized.contains("remove") -> SEMANTIC_DELETE
            normalized.contains("reply") -> SEMANTIC_REPLY
            else -> SEMANTIC_CUSTOM
        }
    }

    /**
     * `[FIX-6]` Resolves a requested action id or semantic alias (`reply`, `mark_read`, `archive`, `delete`)
     * against a notification's advertised actions.
     */
    fun resolveActionIndex(
        actions: List<NotificationActionItem>,
        requestedIdOrSemantic: String
    ): Int {
        val exact = actions.indexOfFirst { it.id == requestedIdOrSemantic }
        if (exact >= 0) return exact
        val normalized = requestedIdOrSemantic.trim().lowercase()
        return actions.indexOfFirst { action ->
            val effectiveSemantic = action.semanticAction?.takeIf { it.isNotBlank() }
                ?: classify(action.title, action.isReply)
            effectiveSemantic.equals(normalized, ignoreCase = true)
        }
    }
}

/**
 * Coordinates Android <-> Mac notification mirroring, RemoteInput inline replies,
 * rich Notification.Action execution (Mark as Read, Archive, Delete, custom),
 * two-way dismissal, and Phase 3 Per-App Notification Allow/Block Filters (#4 & #14).
 */
class NotificationSyncModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val filterDao: NotificationFilterDao = DroidLinkProductivityDatabase.getInstance(context).notificationFilterDao()
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.NOTIFICATION_REPLY,
        MessageTypes.NOTIFICATION_DISMISS,
        MessageTypes.NOTIFICATION_ACTION,
        MessageTypes.NOTIFICATION_SYNC_REQUEST,
        MessageTypes.INSTALLED_APPS_REQUEST,
        MessageTypes.NOTIFICATION_FILTER_SYNC
    )

    private val iconBase64Cache = LruCache<String, String>(96)
    private val cachedActionsByKey = ConcurrentHashMap<String, List<CachedReplyAction>>()
    private val filterRulesByPackage = ConcurrentHashMap<String, Boolean>()

    private val _appFilters = MutableStateFlow<List<InstalledAppInfo>>(emptyList())
    val appFilters: StateFlow<List<InstalledAppInfo>> = _appFilters.asStateFlow()

    @Volatile
    private var listenerService: DroidLinkNotificationListenerService? = null

    @Volatile
    private var externalDismissHandler: ((String) -> Unit)? = null

    @Volatile
    private var externalActiveNotificationsProvider: (() -> Array<StatusBarNotification>)? = null

    private val recentlyPostedFingerprints = ConcurrentHashMap<String, Long>()

    @Volatile
    var onNotificationContentObserved: ((sender: String, appName: String, body: String) -> Unit)? = null

    init {
        NotificationSyncBridge.attachModule(this)
        scope.launch {
            loadPersistedFilters()
            refreshInstalledApps(includeIcons = false)
        }
    }

    internal fun attachService(service: DroidLinkNotificationListenerService?) {
        listenerService = service
    }

    internal fun attachExternalDismissHandler(handler: ((String) -> Unit)?) {
        externalDismissHandler = handler
    }

    internal fun attachExternalActiveNotificationsProvider(provider: (() -> Array<StatusBarNotification>)?) {
        externalActiveNotificationsProvider = provider
    }

    fun isPackageAllowed(packageName: String): Boolean {
        if (packageName == appContext.packageName) return false
        return filterRulesByPackage[packageName] ?: true
    }

    suspend fun loadPersistedFilters() {
        val persisted = runCatching { filterDao.getAll() }.getOrDefault(emptyList())
        persisted.forEach { entity ->
            filterRulesByPackage[entity.packageName] = entity.allowed
        }
        if (persisted.isNotEmpty() && _appFilters.value.isEmpty()) {
            _appFilters.value = persisted.map {
                InstalledAppInfo(
                    packageName = it.packageName,
                    appName = it.appName,
                    allowed = it.allowed,
                    iconBase64 = it.iconBase64,
                    updatedAtMs = it.updatedAtMs
                )
            }
        }
    }

    fun setAppAllowed(packageName: String, allowed: Boolean, syncToPeer: Boolean = true) {
        val now = System.currentTimeMillis()
        filterRulesByPackage[packageName] = allowed
        val currentList = _appFilters.value
        val existing = currentList.firstOrNull { it.packageName == packageName }
        val appName = existing?.appName ?: resolveAppName(packageName)
        val icon = existing?.iconBase64 ?: iconBase64Cache.get(packageName)

        val updatedList = if (existing != null) {
            currentList.map {
                if (it.packageName == packageName) it.copy(allowed = allowed, updatedAtMs = now) else it
            }
        } else {
            (currentList + InstalledAppInfo(packageName, appName, allowed, icon, now))
                .sortedBy { it.appName.lowercase() }
        }
        _appFilters.value = updatedList

        scope.launch {
            runCatching {
                filterDao.upsert(
                    NotificationFilterEntity(
                        packageName = packageName,
                        appName = appName,
                        allowed = allowed,
                        iconBase64 = icon,
                        updatedAtMs = now
                    )
                )
            }
            if (syncToPeer) {
                router.send(
                    type = MessageTypes.NOTIFICATION_FILTER_SYNC,
                    payload = NotificationFilterSyncPayload(
                        rules = listOf(NotificationFilterRule(packageName = packageName, allowed = allowed, updatedAtMs = now)),
                        replaceAll = false
                    ),
                    serializer = NotificationFilterSyncPayload.serializer()
                )
            }
        }
    }

    fun refreshInstalledApps(includeIcons: Boolean = true): List<InstalledAppInfo> {
        val pm = appContext.packageManager
        val launchIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val resolved = runCatching {
            pm.queryIntentActivities(launchIntent, 0)
        }.getOrDefault(emptyList())

        val seen = LinkedHashSet<String>()
        val list = mutableListOf<InstalledAppInfo>()
        for (ri in resolved) {
            val pkg = ri.activityInfo?.packageName ?: continue
            if (pkg == appContext.packageName || !seen.add(pkg)) continue
            val label = runCatching { ri.loadLabel(pm).toString() }.getOrDefault(pkg)
            val icon = if (includeIcons) loadAppIconBase64(pkg, pm) else iconBase64Cache.get(pkg)
            val allowed = filterRulesByPackage[pkg] ?: true
            list.add(
                InstalledAppInfo(
                    packageName = pkg,
                    appName = label,
                    allowed = allowed,
                    iconBase64 = icon,
                    updatedAtMs = System.currentTimeMillis()
                )
            )
        }

        // Preserve any persisted custom rules for non-launcher packages
        for ((pkg, allowed) in filterRulesByPackage) {
            if (seen.add(pkg)) {
                list.add(
                    InstalledAppInfo(
                        packageName = pkg,
                        appName = resolveAppName(pkg),
                        allowed = allowed,
                        iconBase64 = if (includeIcons) loadAppIconBase64(pkg, pm) else iconBase64Cache.get(pkg),
                        updatedAtMs = System.currentTimeMillis()
                    )
                )
            }
        }

        val sorted = list.sortedBy { it.appName.lowercase() }
        _appFilters.value = sorted
        return sorted
    }

    suspend fun applyRemoteFilterSync(sync: NotificationFilterSyncPayload) {
        if (sync.replaceAll) {
            filterRulesByPackage.clear()
        }
        val entities = mutableListOf<NotificationFilterEntity>()
        for (rule in sync.rules) {
            val existing = runCatching { filterDao.getByPackage(rule.packageName) }.getOrNull()
            if (existing == null || rule.updatedAtMs >= existing.updatedAtMs) {
                filterRulesByPackage[rule.packageName] = rule.allowed
                entities.add(
                    NotificationFilterEntity(
                        packageName = rule.packageName,
                        appName = existing?.appName ?: resolveAppName(rule.packageName),
                        allowed = rule.allowed,
                        iconBase64 = existing?.iconBase64 ?: iconBase64Cache.get(rule.packageName),
                        updatedAtMs = rule.updatedAtMs
                    )
                )
            }
        }
        if (entities.isNotEmpty()) {
            runCatching { filterDao.upsertAll(entities) }
        }
        val currentMap = _appFilters.value.associateBy { it.packageName }.toMutableMap()
        for (entity in entities) {
            val prev = currentMap[entity.packageName]
            currentMap[entity.packageName] = InstalledAppInfo(
                packageName = entity.packageName,
                appName = prev?.appName ?: entity.appName,
                allowed = entity.allowed,
                iconBase64 = prev?.iconBase64 ?: entity.iconBase64,
                updatedAtMs = entity.updatedAtMs
            )
        }
        _appFilters.value = currentMap.values.sortedBy { it.appName.lowercase() }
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
                externalDismissHandler?.invoke(dismiss.key)
            }
            MessageTypes.NOTIFICATION_ACTION -> {
                val actionReq = ProtocolCodec.decodePayload(envelope, NotificationActionPayload.serializer())
                executeAction(actionReq)
            }
            MessageTypes.NOTIFICATION_SYNC_REQUEST -> {
                val req = ProtocolCodec.decodePayload(envelope, NotificationSyncRequestPayload.serializer())
                pushAllActiveNotifications(includeIcons = req.includeIcons)
            }
            MessageTypes.INSTALLED_APPS_REQUEST -> {
                val req = ProtocolCodec.decodePayload(envelope, InstalledAppsRequestPayload.serializer())
                loadPersistedFilters()
                val apps = refreshInstalledApps(includeIcons = req.includeIcons)
                router.send(
                    type = MessageTypes.INSTALLED_APPS_RESPONSE,
                    payload = InstalledAppsResponsePayload(apps = apps),
                    serializer = InstalledAppsResponsePayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
            }
            MessageTypes.NOTIFICATION_FILTER_SYNC -> {
                val sync = ProtocolCodec.decodePayload(envelope, NotificationFilterSyncPayload.serializer())
                applyRemoteFilterSync(sync)
            }
        }
    }

    internal fun onNotificationPosted(sbn: StatusBarNotification, isUpdate: Boolean = false) {
        if (shouldIgnore(sbn)) return
        // [FIX-6] Deduplicate when both DroidLinkNotificationListenerService & MacConnectNotificationListener are enabled
        val dedupeKey = "${sbn.key}|${sbn.postTime}"
        val now = System.currentTimeMillis()
        val prev = recentlyPostedFingerprints.put(dedupeKey, now)
        if (prev != null && (now - prev) < 1_500L) return
        if (recentlyPostedFingerprints.size > 128) {
            recentlyPostedFingerprints.entries.removeIf { (now - it.value) > 10_000L }
        }

        val payload = buildPayload(sbn, includeIcon = true) ?: return
        val combinedBody = listOfNotNull(payload.title, payload.text, payload.bigText)
            .filter { it.isNotBlank() }
            .joinToString(" ")
        if (combinedBody.isNotBlank()) {
            onNotificationContentObserved?.invoke(
                payload.title.ifBlank { payload.appName },
                payload.appName,
                combinedBody
            )
        }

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
        if (!isPackageAllowed(sbn.packageName)) return
        scope.launch {
            router.send(
                type = MessageTypes.NOTIFICATION_DISMISS,
                payload = NotificationDismissPayload(key = sbn.key, packageName = sbn.packageName),
                serializer = NotificationDismissPayload.serializer()
            )
        }
    }

    private fun pushAllActiveNotifications(includeIcons: Boolean) {
        val active = listenerService?.safeGetActiveNotifications()?.takeIf { it.isNotEmpty() }
            ?: runCatching { externalActiveNotificationsProvider?.invoke() }.getOrNull().orEmpty()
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

    internal fun shouldIgnore(sbn: StatusBarNotification): Boolean {
        if (!isPackageAllowed(sbn.packageName)) return true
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
        val appName = resolveAppName(sbn.packageName)

        val cachedActions = mutableListOf<CachedReplyAction>()
        val wireActions = mutableListOf<NotificationActionItem>()
        var canReply = false
        var replyLabel: String? = null

        notif.actions?.forEachIndexed { idx, action ->
            val actionId = "act_$idx"
            val actionTitle = action.title?.toString()?.trim().orEmpty().ifEmpty { "Action" }
            val remoteInput = action.remoteInputs?.firstOrNull()
            val isReply = remoteInput != null
            val semantic = NotificationActionClassifier.classify(actionTitle, hasRemoteInput = isReply)
            if (isReply && !canReply) {
                canReply = true
                replyLabel = actionTitle
            }
            if (action.actionIntent != null) {
                cachedActions.add(
                    CachedReplyAction(
                        actionId = actionId,
                        title = actionTitle,
                        semanticAction = semantic,
                        pendingIntent = action.actionIntent,
                        remoteInput = remoteInput
                    )
                )
                wireActions.add(
                    NotificationActionItem(
                        id = actionId,
                        title = actionTitle,
                        isReply = isReply,
                        semanticAction = semantic
                    )
                )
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

    private fun resolveAppName(packageName: String): String {
        val pm = appContext.packageManager
        return runCatching {
            val appInfo = pm.getApplicationInfo(packageName, 0)
            pm.getApplicationLabel(appInfo).toString()
        }.getOrDefault(packageName)
    }

    fun executeInlineReplyByKey(key: String, replyText: String, actionId: String? = null): Boolean {
        val actions = cachedActionsByKey[key] ?: return false
        val target = if (!actionId.isNullOrBlank()) {
            actions.firstOrNull { it.actionId == actionId && it.remoteInput != null }
        } else {
            actions.firstOrNull { it.remoteInput != null }
        } ?: return false

        val remoteInput = target.remoteInput ?: return false
        val localIntent = Intent()
        val resultsBundle = Bundle().apply {
            putCharSequence(remoteInput.resultKey, replyText)
        }
        RemoteInput.addResultsToIntent(arrayOf(remoteInput), localIntent, resultsBundle)
        return runCatching {
            target.pendingIntent.send(appContext, 0, localIntent)
            true
        }.getOrDefault(false)
    }

    private fun executeRemoteInputReply(reply: NotificationReplyPayload) {
        executeInlineReplyByKey(reply.key, reply.replyText, reply.actionId)
    }

    fun executeAction(actionReq: NotificationActionPayload): Boolean {
        val actions = cachedActionsByKey[actionReq.key] ?: return false
        val target = actions.firstOrNull { it.actionId == actionReq.actionId }
            ?: actions.firstOrNull { it.semanticAction.equals(actionReq.actionId, ignoreCase = true) }
            ?: return false
        return runCatching {
            target.pendingIntent.send()
            true
        }.getOrDefault(false)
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

    @Volatile
    private var externalDismissHandler: ((String) -> Unit)? = null

    @Volatile
    private var externalActiveNotificationsProvider: (() -> Array<StatusBarNotification>)? = null

    fun isModuleAttached(): Boolean = module != null

    fun attachModule(m: NotificationSyncModule) {
        module = m
        m.attachService(service)
        m.attachExternalDismissHandler(externalDismissHandler)
        m.attachExternalActiveNotificationsProvider(externalActiveNotificationsProvider)
    }

    fun attachService(s: DroidLinkNotificationListenerService?) {
        service = s
        module?.attachService(s)
    }

    fun attachExternalDismissHandler(handler: ((String) -> Unit)?) {
        externalDismissHandler = handler
        module?.attachExternalDismissHandler(handler)
    }

    fun attachExternalActiveNotificationsProvider(provider: (() -> Array<StatusBarNotification>)?) {
        externalActiveNotificationsProvider = provider
        module?.attachExternalActiveNotificationsProvider(provider)
    }

    fun isPackageAllowed(packageName: String): Boolean =
        module?.isPackageAllowed(packageName) ?: true

    fun onPosted(sbn: StatusBarNotification) {
        module?.onNotificationPosted(sbn, isUpdate = false)
    }

    fun onRemoved(sbn: StatusBarNotification) {
        module?.onNotificationRemoved(sbn)
    }

    fun executeInlineReply(key: String, replyText: String, actionId: String? = null): Boolean =
        module?.executeInlineReplyByKey(key, replyText, actionId) ?: false

    fun executeAction(key: String, actionId: String): Boolean =
        module?.executeAction(NotificationActionPayload(key = key, actionId = actionId)) ?: false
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
