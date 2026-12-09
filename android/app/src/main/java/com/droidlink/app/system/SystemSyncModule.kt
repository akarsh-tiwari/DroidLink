package com.droidlink.app.system

import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.PowerManager
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.BatteryStatusPayload
import com.droidlink.app.protocol.DndSetPayload
import com.droidlink.app.protocol.DndStatePayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Monitors Android Battery (%, charging, temperature °C, power-save mode) and
 * synchronizes Do Not Disturb (NotificationManager interruption filter) bidirectionally with Mac.
 */
class SystemSyncModule(
    context: Context,
    private val router: DroidLinkTransportRouter
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val notificationManager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
    private val powerManager = appContext.getSystemService(Context.POWER_SERVICE) as PowerManager

    override val handledTypes: Set<String> = setOf(
        MessageTypes.BATTERY_STATUS,
        MessageTypes.DND_STATE,
        MessageTypes.DND_SET
    )

    private val _macBattery = MutableStateFlow<BatteryStatusPayload?>(null)
    val macBattery: StateFlow<BatteryStatusPayload?> = _macBattery.asStateFlow()

    private val _phoneDnd = MutableStateFlow(readCurrentDndState())
    val phoneDnd: StateFlow<DndStatePayload> = _phoneDnd.asStateFlow()

    private var systemReceiver: BroadcastReceiver? = null
    private var lastBatterySignature: String? = null

    fun startMonitoring() {
        if (systemReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                when (intent?.action) {
                    Intent.ACTION_BATTERY_CHANGED, PowerManager.ACTION_POWER_SAVE_MODE_CHANGED -> {
                        pushBatteryStatus(intent)
                    }
                    NotificationManager.ACTION_INTERRUPTION_FILTER_CHANGED -> {
                        pushDndState()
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
        pushDndState()
    }

    fun stopMonitoring() {
        systemReceiver?.let { runCatching { appContext.unregisterReceiver(it) } }
        systemReceiver = null
    }

    fun setMacDnd(enabled: Boolean, mode: String = "priority") {
        scope.launch {
            router.send(
                type = MessageTypes.DND_SET,
                payload = DndSetPayload(enabled = enabled, mode = if (enabled) mode else "off", durationMinutes = null),
                serializer = DndSetPayload.serializer()
            )
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.BATTERY_STATUS -> {
                val bat = ProtocolCodec.decodePayload(envelope, BatteryStatusPayload.serializer())
                _macBattery.value = bat
            }

            MessageTypes.DND_SET -> {
                val req = ProtocolCodec.decodePayload(envelope, DndSetPayload.serializer())
                applyAndroidDnd(req)
                pushDndState(targetDeviceId = envelope.deviceId)
            }

            MessageTypes.DND_STATE -> {
                val macDnd = ProtocolCodec.decodePayload(envelope, DndStatePayload.serializer())
                if (notificationManager.isNotificationPolicyAccessGranted) {
                    applyAndroidDnd(DndSetPayload(enabled = macDnd.enabled, mode = macDnd.mode))
                }
            }
        }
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

        val sig = "$percent|$isCharging|$isPowerSave|${tempC?.toInt()}"
        if (sig == lastBatterySignature) return
        lastBatterySignature = sig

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
        runCatching { notificationManager.setInterruptionFilter(targetFilter) }
    }
}
