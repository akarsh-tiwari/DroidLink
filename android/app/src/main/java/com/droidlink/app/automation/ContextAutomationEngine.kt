// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.automation

import android.content.Context
import android.media.ToneGenerator
import android.media.AudioManager
import androidx.annotation.Keep
import com.droidlink.app.protocol.AutomationResultPayload
import com.droidlink.app.protocol.AutomationTriggerPayload
import com.droidlink.app.protocol.CallAudioRoutePayload
import com.droidlink.app.protocol.CallStatePayload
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

@Keep
enum class BatteryAutomationAlertKind(val wireEvent: String) {
    LOW_BATTERY("battery_low"),
    FULLY_CHARGED("battery_full")
}

@Keep
data class BatteryAutomationAlert(
    val kind: BatteryAutomationAlertKind,
    val levelPercent: Int,
    val isCharging: Boolean
)

/**
 * `[FEAT-15]` & `[OPT-6]` Pure, deterministic battery alert deduplicator for Android.
 *
 * - Emits `LOW_BATTERY` once when discharging and `< 20%` (resets when charging starts or recovers `>= 25%`).
 * - Emits `FULLY_CHARGED` once when charging and `100%` (resets when unplugged or drops `<= 95%`).
 * - Ignores duplicate `(levelPercent, isCharging, isPowerSave)` broadcasts so noisy thermal events never spam Mac.
 */
class BatteryAlertAutomationGuard(
    private val lowThresholdExclusive: Int = 20,
    private val lowResetThreshold: Int = 25,
    private val fullThreshold: Int = 100,
    private val fullResetThreshold: Int = 95
) {
    private var lastSignature: String? = null
    private var lowAlertSentInCycle: Boolean = false
    private var fullAlertSentInCycle: Boolean = false

    @Synchronized
    fun evaluate(
        levelPercent: Int,
        isCharging: Boolean,
        isPowerSave: Boolean = false
    ): BatteryAutomationAlert? {
        val clamped = levelPercent.coerceIn(0, 100)
        val sig = "$clamped|$isCharging|$isPowerSave"
        if (sig == lastSignature) return null
        lastSignature = sig

        if (isCharging || clamped >= lowResetThreshold) {
            lowAlertSentInCycle = false
        }
        if (!isCharging || clamped <= fullResetThreshold) {
            fullAlertSentInCycle = false
        }

        if (!isCharging && clamped in 1 until lowThresholdExclusive && !lowAlertSentInCycle) {
            lowAlertSentInCycle = true
            return BatteryAutomationAlert(
                kind = BatteryAutomationAlertKind.LOW_BATTERY,
                levelPercent = clamped,
                isCharging = false
            )
        }

        if (isCharging && clamped >= fullThreshold && !fullAlertSentInCycle) {
            fullAlertSentInCycle = true
            return BatteryAutomationAlert(
                kind = BatteryAutomationAlertKind.FULLY_CHARGED,
                levelPercent = clamped,
                isCharging = true
            )
        }

        return null
    }

    @Synchronized
    fun reset() {
        lastSignature = null
        lowAlertSentInCycle = false
        fullAlertSentInCycle = false
    }
}

@Keep
enum class ConferenceDndAction {
    ENABLE_DND,
    RESTORE_NORMAL,
    NO_OP
}

/**
 * `[FEAT-15]` Pure state machine ensuring Mac conference-call DND automation
 * restores Android Normal/Ringer mode on conference end **only if DroidLink enabled DND**.
 */
class ConferenceDndAutomationStateMachine {
    @Volatile
    var dndEnabledByDroidLink: Boolean = false
        private set

    @Synchronized
    fun onConferenceStarted(androidDndAlreadyActive: Boolean): ConferenceDndAction {
        if (androidDndAlreadyActive) {
            return ConferenceDndAction.NO_OP
        }
        if (dndEnabledByDroidLink) {
            return ConferenceDndAction.NO_OP
        }
        dndEnabledByDroidLink = true
        return ConferenceDndAction.ENABLE_DND
    }

    @Synchronized
    fun onConferenceEnded(): ConferenceDndAction {
        if (!dndEnabledByDroidLink) {
            return ConferenceDndAction.NO_OP
        }
        dndEnabledByDroidLink = false
        return ConferenceDndAction.RESTORE_NORMAL
    }

    @Synchronized
    fun onUserManuallyChangedDnd(isNowEnabled: Boolean) {
        if (!isNowEnabled) {
            dndEnabledByDroidLink = false
        }
    }
}

@Keep
data class ContextAutomationState(
    val conferenceDndEnabled: Boolean = true,
    val callMediaAutoPauseEnabled: Boolean = true,
    val batterySmartAlertsEnabled: Boolean = true,
    val conferenceDndCurrentlyActive: Boolean = false,
    val activeCallAudioRoute: String = "phone_earpiece",
    val lastRuleMessage: String? = null
)

/**
 * `[FEAT-15]` Android Context-Aware Automation Engine (0% idle CPU, strictly event-driven).
 *
 * - Emits `phone_call_active` / `phone_call_ended` triggers to Mac on `RINGING` / `OFFHOOK` / `IDLE`.
 * - Receives Mac active camera/mic conference-call triggers (`mac_conference_dnd`) and toggles Android Silent/DND
 *   while preserving manual user DND state.
 * - Emits deduplicated `< 20%` low-battery and `100%` fully-charged automation alerts to Mac.
 * - Handles Mac Active Call HUD DTMF tone & Call Audio Route commands cleanly.
 */
class ContextAutomationEngine(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val isAndroidDndActiveProvider: () -> Boolean,
    private val onApplyDnd: (enabled: Boolean, mode: String) -> Boolean
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.AUTOMATION_TRIGGER,
        MessageTypes.AUTOMATION_RESULT,
        MessageTypes.CALL_AUDIO_ROUTE
    )

    val batteryAlertGuard = BatteryAlertAutomationGuard()
    val conferenceDndStateMachine = ConferenceDndAutomationStateMachine()

    private val _state = MutableStateFlow(ContextAutomationState())
    val state: StateFlow<ContextAutomationState> = _state.asStateFlow()

    @Volatile
    private var lastObservedCallActive: Boolean = false

    fun setRulesEnabled(
        conferenceDnd: Boolean = _state.value.conferenceDndEnabled,
        callMediaAutoPause: Boolean = _state.value.callMediaAutoPauseEnabled,
        batterySmartAlerts: Boolean = _state.value.batterySmartAlertsEnabled
    ) {
        _state.value = _state.value.copy(
            conferenceDndEnabled = conferenceDnd,
            callMediaAutoPauseEnabled = callMediaAutoPause,
            batterySmartAlertsEnabled = batterySmartAlerts
        )
    }

    /**
     * Hook invoked by `SmsAndCallModule` whenever telephony state changes.
     */
    fun onCallStateObserved(call: CallStatePayload) {
        if (!_state.value.callMediaAutoPauseEnabled) return
        val isActive = call.state == "ringing" || call.state == "offhook"
        if (isActive == lastObservedCallActive && call.state != "ringing") return
        lastObservedCallActive = isActive

        val trigger = AutomationTriggerPayload(
            ruleId = RULE_CALL_MEDIA_DUCKING,
            eventKind = if (isActive) EVENT_PHONE_CALL_ACTIVE else EVENT_PHONE_CALL_ENDED,
            parameters = mapOf(
                "callId" to call.callId,
                "callState" to call.state,
                "phoneNumber" to call.phoneNumber
            )
        )
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.AUTOMATION_TRIGGER,
                    payload = trigger,
                    serializer = AutomationTriggerPayload.serializer()
                )
            }
        }
    }

    /**
     * Hook invoked by `SystemSyncModule` on debounced battery changes (`[OPT-6]`).
     */
    fun onBatteryObserved(levelPercent: Int, isCharging: Boolean, isPowerSave: Boolean) {
        if (!_state.value.batterySmartAlertsEnabled) return
        val alert = batteryAlertGuard.evaluate(
            levelPercent = levelPercent,
            isCharging = isCharging,
            isPowerSave = isPowerSave
        ) ?: return

        val trigger = AutomationTriggerPayload(
            ruleId = RULE_BATTERY_SMART_ALERT,
            eventKind = alert.kind.wireEvent,
            parameters = mapOf(
                "levelPercent" to alert.levelPercent.toString(),
                "isCharging" to alert.isCharging.toString()
            )
        )
        _state.value = _state.value.copy(
            lastRuleMessage = if (alert.kind == BatteryAutomationAlertKind.LOW_BATTERY) {
                "Sent low-battery alert (${alert.levelPercent}%) to Mac"
            } else {
                "Sent 100% charged alert to Mac"
            }
        )
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.AUTOMATION_TRIGGER,
                    payload = trigger,
                    serializer = AutomationTriggerPayload.serializer()
                )
            }
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.AUTOMATION_TRIGGER -> {
                val trigger = ProtocolCodec.decodePayload(envelope, AutomationTriggerPayload.serializer())
                val result = handleAutomationTrigger(trigger)
                runCatching {
                    router.send(
                        type = MessageTypes.AUTOMATION_RESULT,
                        payload = result,
                        serializer = AutomationResultPayload.serializer(),
                        targetDeviceId = envelope.deviceId
                    )
                }
            }

            MessageTypes.AUTOMATION_RESULT -> {
                val res = ProtocolCodec.decodePayload(envelope, AutomationResultPayload.serializer())
                if (!res.message.isNullOrBlank()) {
                    _state.value = _state.value.copy(lastRuleMessage = res.message)
                }
            }

            MessageTypes.CALL_AUDIO_ROUTE -> {
                val route = ProtocolCodec.decodePayload(envelope, CallAudioRoutePayload.serializer())
                applyAndroidCallAudioRoute(route)
            }
        }
    }

    fun handleAutomationTrigger(trigger: AutomationTriggerPayload): AutomationResultPayload {
        return when (trigger.ruleId) {
            RULE_MAC_CONFERENCE_DND -> {
                if (!_state.value.conferenceDndEnabled) {
                    return AutomationResultPayload(
                        triggerId = trigger.triggerId,
                        ruleId = trigger.ruleId,
                        executed = false,
                        message = "Conference DND automation disabled on Android"
                    )
                }
                when (trigger.eventKind) {
                    EVENT_CONFERENCE_STARTED -> {
                        val action = conferenceDndStateMachine.onConferenceStarted(isAndroidDndActiveProvider())
                        if (action == ConferenceDndAction.ENABLE_DND) {
                            val mode = trigger.parameters["mode"] ?: "priority"
                            val ok = onApplyDnd(true, mode)
                            _state.value = _state.value.copy(
                                conferenceDndCurrentlyActive = ok,
                                lastRuleMessage = if (ok) {
                                    "Enabled Android Silent/DND for Mac conference (${trigger.parameters["appName"] ?: "Call"})"
                                } else {
                                    "Grant Do Not Disturb access for Conference Auto-Silent"
                                }
                            )
                            AutomationResultPayload(
                                triggerId = trigger.triggerId,
                                ruleId = trigger.ruleId,
                                executed = ok,
                                message = _state.value.lastRuleMessage
                            )
                        } else {
                            AutomationResultPayload(
                                triggerId = trigger.triggerId,
                                ruleId = trigger.ruleId,
                                executed = false,
                                message = "Android DND already active — preserved manual state"
                            )
                        }
                    }

                    EVENT_CONFERENCE_ENDED -> {
                        val action = conferenceDndStateMachine.onConferenceEnded()
                        if (action == ConferenceDndAction.RESTORE_NORMAL) {
                            val ok = onApplyDnd(false, "off")
                            _state.value = _state.value.copy(
                                conferenceDndCurrentlyActive = false,
                                lastRuleMessage = "Restored Android ringer after Mac conference ended"
                            )
                            AutomationResultPayload(
                                triggerId = trigger.triggerId,
                                ruleId = trigger.ruleId,
                                executed = ok,
                                message = _state.value.lastRuleMessage
                            )
                        } else {
                            AutomationResultPayload(
                                triggerId = trigger.triggerId,
                                ruleId = trigger.ruleId,
                                executed = false,
                                message = "Skipped restoring DND (was not enabled by DroidLink)"
                            )
                        }
                    }

                    else -> AutomationResultPayload(
                        triggerId = trigger.triggerId,
                        ruleId = trigger.ruleId,
                        executed = false,
                        message = "Unknown conference event: ${trigger.eventKind}"
                    )
                }
            }

            RULE_CALL_DTMF -> {
                val digit = trigger.parameters["digit"].orEmpty().firstOrNull()
                val played = digit != null && playLocalDtmfTone(digit)
                AutomationResultPayload(
                    triggerId = trigger.triggerId,
                    ruleId = trigger.ruleId,
                    executed = played,
                    message = if (played) "DTMF $digit sent" else "Invalid DTMF digit"
                )
            }

            else -> AutomationResultPayload(
                triggerId = trigger.triggerId,
                ruleId = trigger.ruleId,
                executed = false,
                message = "Unhandled automation rule: ${trigger.ruleId}"
            )
        }
    }

    private fun applyAndroidCallAudioRoute(route: CallAudioRoutePayload) {
        val audioManager = appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        runCatching {
            if (audioManager != null) {
                @Suppress("DEPRECATION")
                when (route.route.lowercase()) {
                    "phone_speaker", "speaker" -> audioManager.isSpeakerphoneOn = route.isActive
                    "phone_earpiece" -> audioManager.isSpeakerphoneOn = false
                    else -> Unit
                }
            }
        }
        _state.value = _state.value.copy(
            activeCallAudioRoute = if (route.isActive) route.route else "phone_earpiece",
            lastRuleMessage = "Call audio route: ${route.route}"
        )
    }

    private fun playLocalDtmfTone(digit: Char): Boolean {
        val tone = when (digit) {
            '0' -> ToneGenerator.TONE_DTMF_0
            '1' -> ToneGenerator.TONE_DTMF_1
            '2' -> ToneGenerator.TONE_DTMF_2
            '3' -> ToneGenerator.TONE_DTMF_3
            '4' -> ToneGenerator.TONE_DTMF_4
            '5' -> ToneGenerator.TONE_DTMF_5
            '6' -> ToneGenerator.TONE_DTMF_6
            '7' -> ToneGenerator.TONE_DTMF_7
            '8' -> ToneGenerator.TONE_DTMF_8
            '9' -> ToneGenerator.TONE_DTMF_9
            '*' -> ToneGenerator.TONE_DTMF_S
            '#' -> ToneGenerator.TONE_DTMF_P
            else -> return false
        }
        return runCatching {
            val gen = ToneGenerator(AudioManager.STREAM_DTMF, 70)
            gen.startTone(tone, 140)
            true
        }.getOrDefault(false)
    }

    companion object {
        const val RULE_CALL_MEDIA_DUCKING = "call_media_ducking"
        const val RULE_MAC_CONFERENCE_DND = "mac_conference_dnd"
        const val RULE_BATTERY_SMART_ALERT = "battery_smart_alert"
        const val RULE_CALL_DTMF = "call_dtmf"

        const val EVENT_PHONE_CALL_ACTIVE = "phone_call_active"
        const val EVENT_PHONE_CALL_ENDED = "phone_call_ended"
        const val EVENT_CONFERENCE_STARTED = "conference_started"
        const val EVENT_CONFERENCE_ENDED = "conference_ended"
    }
}
