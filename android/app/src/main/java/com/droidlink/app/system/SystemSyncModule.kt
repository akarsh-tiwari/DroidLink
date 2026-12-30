package com.droidlink.app.system

import android.Manifest
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.BatteryManager
import android.os.Environment
import android.os.PowerManager
import android.os.StatFs
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.BatteryStatusPayload
import com.droidlink.app.protocol.DndSetPayload
import com.droidlink.app.protocol.DndStatePayload
import com.droidlink.app.protocol.DndSyncConfigPayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.LowBatteryAlertPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.StorageStatusPayload
import com.droidlink.app.protocol.StorageStatusRequestPayload
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.util.UUID

enum class DndSyncDirection(val wireValue: String, val label: String) {
    BIDIRECTIONAL("bidirectional", "Bidirectional"),
    PHONE_TO_MAC("phone_to_mac", "Phone → Mac"),
    MAC_TO_PHONE("mac_to_phone", "Mac → Phone"),
    OFF("off", "Off");

    companion object {
        fun fromWire(value: String?): DndSyncDirection =
            entries.firstOrNull { it.wireValue == value?.lowercase() } ?: BIDIRECTIONAL
    }
}

/**
 * Pure, deterministic state machine that throttles Low-Battery alerts to fire at most
 * ONCE per discharge cycle (resets once charging begins or battery recovers by >= 5%).
 */
class LowBatteryCycleMonitor(
    initialThresholdPercent: Int = 15
) {
    var thresholdPercent: Int = initialThresholdPercent.coerceIn(5, 50)
        private set

    private var alertedInCurrentCycle: Boolean = false
    private var currentCycleId: String = UUID.randomUUID().toString()

    fun setThreshold(percent: Int) {
        thresholdPercent = percent.coerceIn(5, 50)
    }

    fun evaluate(
        levelPercent: Int,
        isCharging: Boolean,
        temperatureC: Double? = null,
        nowMs: Long = System.currentTimeMillis()
    ): LowBatteryAlertPayload? {
        if (isCharging || levelPercent >= (thresholdPercent + 5).coerceAtMost(100)) {
            if (alertedInCurrentCycle) {
                alertedInCurrentCycle = false
                currentCycleId = UUID.randomUUID().toString()
            }
            return null
        }

        if (!alertedInCurrentCycle && levelPercent in 1..thresholdPercent) {
            alertedInCurrentCycle = true
            return LowBatteryAlertPayload(
                levelPercent = levelPercent,
                thresholdPercent = thresholdPercent,
                isCharging = false,
                temperatureC = temperatureC,
                cycleId = currentCycleId,
                timestampMs = nowMs
            )
        }
        return null
    }
}

/**
 * `[OPT-6]` Debounces `ACTION_BATTERY_CHANGED` broadcasts strictly to integer `%`,
 * charging state, and power-save transitions, ignoring noisy thermal jitter.
 */
class BatteryChangeDebouncer {
    private var lastSignature: String? = null

    @Synchronized
    fun shouldEmit(levelPercent: Int, isCharging: Boolean, isPowerSave: Boolean): Boolean {
        val sig = "$levelPercent|$isCharging|$isPowerSave"
        if (sig == lastSignature) return false
        lastSignature = sig
        return true
    }

    @Synchronized
    fun reset() {
        lastSignature = null
    }
}

/**
 * Monitors Android Battery (%, charging, health, temperature °C, power-save mode, low-battery alerts),
 * Storage Dashboard telemetry (StatFs internal/external + MediaStore photos/media estimate),
 * and bidirectional Do Not Disturb / Focus Mode Sync (#8 & #11).
 */
class SystemSyncModule(
    context: Context,
    private val router: DroidLinkTransportRouter
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val notificationManager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private val powerManager = appContext.getSystemService(Context.POWER_SERVICE) as PowerManager
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.BATTERY_STATUS,
        MessageTypes.DND_STATE,
        MessageTypes.DND_SET,
        MessageTypes.DND_SYNC_CONFIG,
        MessageTypes.STORAGE_STATUS_REQUEST
    )

    private val _macBattery = MutableStateFlow<BatteryStatusPayload?>(null)
    val macBattery: StateFlow<BatteryStatusPayload?> = _macBattery.asStateFlow()

    private val _phoneDnd = MutableStateFlow(readCurrentDndState())
    val phoneDnd: StateFlow<DndStatePayload> = _phoneDnd.asStateFlow()

    private val _dndSyncDirection = MutableStateFlow(
        DndSyncDirection.fromWire(prefs.getString(KEY_DND_DIRECTION, DndSyncDirection.BIDIRECTIONAL.wireValue))
    )
    val dndSyncDirection: StateFlow<DndSyncDirection> = _dndSyncDirection.asStateFlow()

    private val _lowBatteryThreshold = MutableStateFlow(prefs.getInt(KEY_LOW_BATTERY_THRESHOLD, 15).coerceIn(5, 50))
    val lowBatteryThreshold: StateFlow<Int> = _lowBatteryThreshold.asStateFlow()

    private val _storageStatus = MutableStateFlow<StorageStatusPayload?>(null)
    val storageStatus: StateFlow<StorageStatusPayload?> = _storageStatus.asStateFlow()

    val lowBatteryMonitor = LowBatteryCycleMonitor(_lowBatteryThreshold.value)
    val batteryDebouncer = BatteryChangeDebouncer()

    /** Optional hook forwarding debounced battery transitions (`[OPT-6]`) to `[FEAT-15]` Context Automation. */
    @Volatile
    var onBatteryObserved: ((levelPercent: Int, isCharging: Boolean, isPowerSave: Boolean) -> Unit)? = null

    private var systemReceiver: BroadcastReceiver? = null
    @Volatile
    private var lastRemoteDndAppliedAtMs: Long = 0L

    fun startMonitoring() {
        if (systemReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                when (intent?.action) {
                    Intent.ACTION_BATTERY_CHANGED, PowerManager.ACTION_POWER_SAVE_MODE_CHANGED -> {
                        pushBatteryStatus(intent)
                    }
                    NotificationManager.ACTION_INTERRUPTION_FILTER_CHANGED -> {
                        onLocalDndChanged()
                    }
                }
            }
        }
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_BATTERY_CHANGED)
            addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
            addAction(NotificationManager.ACTION_INTERRUPTION_FILTER_CHANGED)
        }
        val sticky = ContextCompat.registerReceiver(appContext, receiver, filter, ContextCompat.RECEIVER_EXPORTED)
        systemReceiver = receiver
        pushBatteryStatus(sticky)
        pushDndStateIfAllowed()
        refreshAndPushStorageStatus(includeMediaEstimate = true)
    }

    fun stopMonitoring() {
        systemReceiver?.let { runCatching { appContext.unregisterReceiver(it) } }
        systemReceiver = null
    }

    fun setDndSyncDirection(direction: DndSyncDirection, syncToPeer: Boolean = true) {
        _dndSyncDirection.value = direction
        prefs.edit().putString(KEY_DND_DIRECTION, direction.wireValue).apply()
        if (syncToPeer) {
            scope.launch {
                router.send(
                    type = MessageTypes.DND_SYNC_CONFIG,
                    payload = DndSyncConfigPayload(direction = direction.wireValue),
                    serializer = DndSyncConfigPayload.serializer()
                )
            }
        }
    }

    fun setLowBatteryThreshold(percent: Int) {
        val clamped = percent.coerceIn(5, 50)
        _lowBatteryThreshold.value = clamped
        lowBatteryMonitor.setThreshold(clamped)
        prefs.edit().putInt(KEY_LOW_BATTERY_THRESHOLD, clamped).apply()
    }

    fun setMacDnd(enabled: Boolean, mode: String = "priority") {
        if (_dndSyncDirection.value == DndSyncDirection.OFF || _dndSyncDirection.value == DndSyncDirection.MAC_TO_PHONE) {
            return
        }
        scope.launch {
            router.send(
                type = MessageTypes.DND_SET,
                payload = DndSetPayload(enabled = enabled, mode = if (enabled) mode else "off", durationMinutes = null),
                serializer = DndSetPayload.serializer()
            )
        }
    }

    fun refreshAndPushStorageStatus(includeMediaEstimate: Boolean = true, targetDeviceId: String? = null) {
        scope.launch {
            val status = collectStorageStatus(includeMediaEstimate)
            _storageStatus.value = status
            router.send(
                type = MessageTypes.STORAGE_STATUS_RESPONSE,
                payload = status,
                serializer = StorageStatusPayload.serializer(),
                targetDeviceId = targetDeviceId
            )
        }
    }

    /**
     * Immediately pushes current battery telemetry (bypassing transition debouncer) and DND state
     * so a newly connected Mac dashboard populates live system status without waiting for a delta.
     */
    fun pushCurrentBatteryAndDnd(targetDeviceId: String? = null) {
        val intent = appContext.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        if (level >= 0 && scale > 0) {
            val percent = ((level * 100f) / scale).toInt().coerceIn(0, 100)
            val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
            val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
            val tempTenths = intent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE) ?: Int.MIN_VALUE
            val tempC = if (tempTenths != Int.MIN_VALUE) tempTenths / 10.0 else null
            val isPowerSave = powerManager.isPowerSaveMode
            val payload = BatteryStatusPayload(
                levelPercent = percent,
                isCharging = isCharging,
                isPowerSave = isPowerSave,
                temperatureC = tempC,
                estimatedMinutesRemaining = null
            )
            scope.launch {
                router.send(
                    type = MessageTypes.BATTERY_STATUS,
                    payload = payload,
                    serializer = BatteryStatusPayload.serializer(),
                    targetDeviceId = targetDeviceId
                )
            }
        }
        if (canPushPhoneDndToMac()) {
            pushDndState(targetDeviceId = targetDeviceId)
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.BATTERY_STATUS -> {
                val bat = ProtocolCodec.decodePayload(envelope, BatteryStatusPayload.serializer())
                _macBattery.value = bat
            }

            MessageTypes.DND_SYNC_CONFIG -> {
                val cfg = ProtocolCodec.decodePayload(envelope, DndSyncConfigPayload.serializer())
                setDndSyncDirection(DndSyncDirection.fromWire(cfg.direction), syncToPeer = false)
            }

            MessageTypes.DND_SET -> {
                val req = ProtocolCodec.decodePayload(envelope, DndSetPayload.serializer())
                if (canApplyMacDndToPhone()) {
                    applyAndroidDnd(req)
                    pushDndState(targetDeviceId = envelope.deviceId)
                }
            }

            MessageTypes.DND_STATE -> {
                val macDnd = ProtocolCodec.decodePayload(envelope, DndStatePayload.serializer())
                if (canApplyMacDndToPhone() && notificationManager.isNotificationPolicyAccessGranted) {
                    applyAndroidDnd(DndSetPayload(enabled = macDnd.enabled, mode = macDnd.mode))
                }
            }

            MessageTypes.STORAGE_STATUS_REQUEST -> {
                val req = ProtocolCodec.decodePayload(envelope, StorageStatusRequestPayload.serializer())
                val status = collectStorageStatus(req.includeMediaEstimate)
                _storageStatus.value = status
                router.send(
                    type = MessageTypes.STORAGE_STATUS_RESPONSE,
                    payload = status,
                    serializer = StorageStatusPayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
            }
        }
    }

    fun canPushPhoneDndToMac(): Boolean =
        _dndSyncDirection.value == DndSyncDirection.BIDIRECTIONAL ||
            _dndSyncDirection.value == DndSyncDirection.PHONE_TO_MAC

    fun canApplyMacDndToPhone(): Boolean =
        _dndSyncDirection.value == DndSyncDirection.BIDIRECTIONAL ||
            _dndSyncDirection.value == DndSyncDirection.MAC_TO_PHONE

    private fun onLocalDndChanged() {
        val state = readCurrentDndState()
        _phoneDnd.value = state
        // Suppress echo bounce immediately after applying Mac DND
        if (System.currentTimeMillis() - lastRemoteDndAppliedAtMs < 2_500L) return
        pushDndStateIfAllowed()
    }

    private fun pushDndStateIfAllowed() {
        if (!canPushPhoneDndToMac()) return
        pushDndState()
    }

    private fun pushBatteryStatus(batteryIntent: Intent?) {
        val intent = batteryIntent ?: appContext.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        if (level < 0 || scale <= 0) return

        val percent = ((level * 100f) / scale).toInt().coerceIn(0, 100)
        val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
        val tempTenths = intent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE) ?: Int.MIN_VALUE
        val tempC = if (tempTenths != Int.MIN_VALUE) tempTenths / 10.0 else null
        val isPowerSave = powerManager.isPowerSaveMode

        // Phase 3 (#11): Evaluate low-battery critical alert once per discharge cycle
        val lowAlert = lowBatteryMonitor.evaluate(
            levelPercent = percent,
            isCharging = isCharging,
            temperatureC = tempC
        )
        if (lowAlert != null) {
            scope.launch {
                router.send(
                    type = MessageTypes.LOW_BATTERY_ALERT,
                    payload = lowAlert,
                    serializer = LowBatteryAlertPayload.serializer()
                )
            }
        }

        // [OPT-6] Debounce strictly to % / charging / power-save transitions (zero thermal spam)
        if (!batteryDebouncer.shouldEmit(percent, isCharging, isPowerSave)) return
        onBatteryObserved?.invoke(percent, isCharging, isPowerSave)

        val payload = BatteryStatusPayload(
            levelPercent = percent,
            isCharging = isCharging,
            isPowerSave = isPowerSave,
            temperatureC = tempC,
            estimatedMinutesRemaining = null
        )

        scope.launch {
            router.send(
                type = MessageTypes.BATTERY_STATUS,
                payload = payload,
                serializer = BatteryStatusPayload.serializer()
            )
        }
    }

    fun collectStorageStatus(includeMediaEstimate: Boolean = true): StorageStatusPayload {
        val dataStat = runCatching { StatFs(Environment.getDataDirectory().path) }.getOrNull()
        val internalTotal = dataStat?.totalBytes ?: 0L
        val internalFree = dataStat?.availableBytes ?: 0L
        val internalUsed = (internalTotal - internalFree).coerceAtLeast(0L)

        var extTotal = 0L
        var extFree = 0L
        runCatching {
            val externalDirs = appContext.getExternalFilesDirs(null)
            if (externalDirs.size > 1) {
                externalDirs[1]?.let { sdDir ->
                    val sdStat = StatFs(sdDir.path)
                    extTotal = sdStat.totalBytes
                    extFree = sdStat.availableBytes
                }
            }
        }
        val extUsed = (extTotal - extFree).coerceAtLeast(0L)

        val photosMediaBytes = if (includeMediaEstimate) estimateMediaBytes() else 0L

        val batteryIntent = appContext.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = batteryIntent?.getIntExtra(BatteryManager.EXTRA_LEVEL, 100) ?: 100
        val scale = batteryIntent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100)?.coerceAtLeast(1) ?: 100
        val percent = ((level * 100f) / scale).toInt().coerceIn(0, 100)
        val status = batteryIntent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
        val healthCode = batteryIntent?.getIntExtra(BatteryManager.EXTRA_HEALTH, BatteryManager.BATTERY_HEALTH_GOOD)
            ?: BatteryManager.BATTERY_HEALTH_GOOD
        val healthStr = mapBatteryHealth(healthCode)
        val tempTenths = batteryIntent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE) ?: Int.MIN_VALUE
        val tempC = if (tempTenths != Int.MIN_VALUE) tempTenths / 10.0 else null

        return StorageStatusPayload(
            internalTotalBytes = internalTotal,
            internalUsedBytes = internalUsed,
            internalFreeBytes = internalFree,
            externalTotalBytes = extTotal,
            externalUsedBytes = extUsed,
            externalFreeBytes = extFree,
            photosMediaBytes = photosMediaBytes,
            batteryLevelPercent = percent,
            isCharging = isCharging,
            batteryHealth = healthStr,
            temperatureC = tempC,
            lowBatteryThresholdPercent = _lowBatteryThreshold.value,
            sampledAtMs = System.currentTimeMillis()
        )
    }

    private fun estimateMediaBytes(): Long {
        val hasImages = ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.READ_MEDIA_IMAGES
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasImages) return 0L
        var total = 0L
        for (uri in listOf(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, MediaStore.Video.Media.EXTERNAL_CONTENT_URI)) {
            runCatching {
                appContext.contentResolver.query(
                    uri,
                    arrayOf(MediaStore.MediaColumns.SIZE),
                    null,
                    null,
                    null
                )?.use { cursor ->
                    val sizeCol = cursor.getColumnIndex(MediaStore.MediaColumns.SIZE)
                    if (sizeCol >= 0) {
                        while (cursor.moveToNext()) {
                            total += cursor.getLong(sizeCol).coerceAtLeast(0L)
                        }
                    }
                }
            }
        }
        return total
    }

    private fun pushDndState(targetDeviceId: String? = null) {
        val state = readCurrentDndState()
        _phoneDnd.value = state
        scope.launch {
            router.send(
                type = MessageTypes.DND_STATE,
                payload = state,
                serializer = DndStatePayload.serializer(),
                targetDeviceId = targetDeviceId
            )
        }
    }

    private fun readCurrentDndState(): DndStatePayload {
        val filter = notificationManager.currentInterruptionFilter
        val (enabled, mode) = when (filter) {
            NotificationManager.INTERRUPTION_FILTER_PRIORITY -> true to "priority"
            NotificationManager.INTERRUPTION_FILTER_ALARMS -> true to "alarms_only"
            NotificationManager.INTERRUPTION_FILTER_NONE -> true to "total_silence"
            else -> false to "off"
        }
        return DndStatePayload(enabled = enabled, mode = mode, untilTimestamp = null)
    }

    fun isLocalDndEnabled(): Boolean = readCurrentDndState().enabled

    fun applyExternalDnd(enabled: Boolean, mode: String = "priority"): Boolean {
        if (!notificationManager.isNotificationPolicyAccessGranted) return false
        applyAndroidDnd(DndSetPayload(enabled = enabled, mode = if (enabled) mode else "off"))
        return true
    }

    private fun applyAndroidDnd(req: DndSetPayload) {
        if (!notificationManager.isNotificationPolicyAccessGranted) return
        val targetFilter = if (!req.enabled || req.mode == "off") {
            NotificationManager.INTERRUPTION_FILTER_ALL
        } else {
            when (req.mode) {
                "alarms_only" -> NotificationManager.INTERRUPTION_FILTER_ALARMS
                "total_silence" -> NotificationManager.INTERRUPTION_FILTER_NONE
                else -> NotificationManager.INTERRUPTION_FILTER_PRIORITY
            }
        }
        lastRemoteDndAppliedAtMs = System.currentTimeMillis()
        runCatching { notificationManager.setInterruptionFilter(targetFilter) }
        _phoneDnd.value = readCurrentDndState()
    }

    companion object {
        private const val PREFS_NAME = "droidlink_system_sync_v3"
        private const val KEY_DND_DIRECTION = "dnd_sync_direction"
        private const val KEY_LOW_BATTERY_THRESHOLD = "low_battery_threshold"

        fun mapBatteryHealth(healthCode: Int): String = when (healthCode) {
            BatteryManager.BATTERY_HEALTH_GOOD -> "good"
            BatteryManager.BATTERY_HEALTH_OVERHEAT -> "overheat"
            BatteryManager.BATTERY_HEALTH_DEAD -> "dead"
            BatteryManager.BATTERY_HEALTH_OVER_VOLTAGE -> "over_voltage"
            BatteryManager.BATTERY_HEALTH_COLD -> "cold"
            else -> "unknown"
        }
    }
}
