package com.droidlink.app.power

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.PowerManager
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.EcoPowerConfigPayload
import com.droidlink.app.protocol.EcoPowerStatusPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.proximity.BlePowerMode
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * `[FEAT-12]` Smart Eco Power States — exact Kotlin mirror of Batch 1 `EcoPowerState` on macOS.
 */
enum class EcoPowerState(val wireValue: String, val displayLabel: String) {
    ACTIVE_SESSION("ACTIVE_SESSION", "Active Session"),
    CONNECTED_IDLE("CONNECTED_IDLE", "Connected Idle"),
    SCREEN_OFF_STANDBY("SCREEN_OFF_STANDBY", "Screen-Off Standby"),
    AWAY_DEEP_SLEEP("AWAY_DEEP_SLEEP", "Away Deep Sleep");

    companion object {
        fun fromWire(value: String?): EcoPowerState =
            entries.firstOrNull { it.wireValue.equals(value, ignoreCase = true) } ?: CONNECTED_IDLE
    }
}

/**
 * `[FEAT-12]` User-selectable Eco Power profiles matching macOS `EcoPowerProfile`.
 */
enum class EcoPowerProfile(val wireValue: String, val displayLabel: String) {
    PERFORMANCE("PERFORMANCE", "Performance"),
    BALANCED_AUTO("BALANCED_AUTO", "Balanced Auto"),
    ULTRA_ECO("ULTRA_ECO", "Ultra Eco");

    companion object {
        fun fromWire(value: String?): EcoPowerProfile =
            entries.firstOrNull { it.wireValue.equals(value, ignoreCase = true) } ?: BALANCED_AUTO
    }
}

/**
 * Concrete subsystem tuning derived from ([EcoPowerState], [EcoPowerProfile]).
 */
data class EcoPowerPolicy(
    val state: EcoPowerState,
    val profile: EcoPowerProfile,
    val blePowerMode: BlePowerMode,
    val websocketPingIntervalMs: Long,
    val websocketPongTimeoutMs: Long,
    val discoveryActiveAllowed: Boolean,
    val backgroundObserversEnabled: Boolean,
    val clipboardBackgroundSyncEnabled: Boolean,
    val wakeLockEligible: Boolean
)

/**
 * Pure input snapshot evaluated by [EcoPowerStateMachine].
 */
data class EcoPowerInput(
    val profile: EcoPowerProfile = EcoPowerProfile.BALANCED_AUTO,
    val isConnected: Boolean = false,
    val isScreenOn: Boolean = true,
    val hasActiveStreamOrTransfer: Boolean = false,
    val isUserInteracting: Boolean = false,
    val isDeviceIdleDoze: Boolean = false,
    val lastActivityMs: Long = 0L,
    val lastConnectedMs: Long = 0L,
    val lastPeerBleRssiDbm: Int? = null,
    val lastPeerBleSeenMs: Long = 0L,
    val nowMs: Long = System.currentTimeMillis()
)

data class EcoPowerTransition(
    val previousState: EcoPowerState,
    val nextState: EcoPowerState,
    val policy: EcoPowerPolicy,
    val reason: String
)

/**
 * `[FEAT-12]` Pure, deterministic Smart Eco Power finite-state machine coordinating BLE,
 * discovery, WebSocket heartbeats, clipboard, and MediaStore/Media observers across:
 *   `ACTIVE_SESSION` → `CONNECTED_IDLE` → `SCREEN_OFF_STANDBY` → `AWAY_DEEP_SLEEP`
 */
class EcoPowerStateMachine(
    private val connectedIdleThresholdMs: Long = 45_000L,
    private val awayDeepSleepThresholdMs: Long = 300_000L,
    private val bleAwayRssiThresholdDbm: Int = -88,
    private val bleFreshWindowMs: Long = 60_000L
) {
    var currentState: EcoPowerState = EcoPowerState.CONNECTED_IDLE
        private set

    var currentProfile: EcoPowerProfile = EcoPowerProfile.BALANCED_AUTO
        private set

    fun evaluate(input: EcoPowerInput): EcoPowerTransition {
        val prev = currentState
        currentProfile = input.profile

        val next = computeNextState(input)
        currentState = next
        val reason = describeReason(prev, next, input)
        val policy = policyFor(next, input.profile)
        return EcoPowerTransition(
            previousState = prev,
            nextState = next,
            policy = policy,
            reason = reason
        )
    }

    private fun computeNextState(input: EcoPowerInput): EcoPowerState {
        // Active streams / transfers always demand ACTIVE_SESSION regardless of screen/profile
        if (input.hasActiveStreamOrTransfer) {
            return EcoPowerState.ACTIVE_SESSION
        }

        if (input.isConnected) {
            if (!input.isScreenOn) {
                return if (input.profile == EcoPowerProfile.PERFORMANCE) {
                    EcoPowerState.CONNECTED_IDLE
                } else {
                    EcoPowerState.SCREEN_OFF_STANDBY
                }
            }
            if (input.isUserInteracting) {
                return EcoPowerState.ACTIVE_SESSION
            }
            val idleMs = (input.nowMs - input.lastActivityMs).coerceAtLeast(0L)
            val effectiveIdleThreshold = when (input.profile) {
                EcoPowerProfile.PERFORMANCE -> connectedIdleThresholdMs * 3
                EcoPowerProfile.BALANCED_AUTO -> connectedIdleThresholdMs
                EcoPowerProfile.ULTRA_ECO -> connectedIdleThresholdMs / 2
            }
            return if (idleMs < effectiveIdleThreshold) {
                EcoPowerState.ACTIVE_SESSION
            } else {
                EcoPowerState.CONNECTED_IDLE
            }
        }

        // Disconnected branch
        if (input.isDeviceIdleDoze) {
            return EcoPowerState.AWAY_DEEP_SLEEP
        }

        val awayDurationMs = if (input.lastConnectedMs > 0L) {
            (input.nowMs - input.lastConnectedMs).coerceAtLeast(0L)
        } else {
            awayDeepSleepThresholdMs
        }
        val bleRecentlyNearby = input.lastPeerBleRssiDbm != null &&
            input.lastPeerBleRssiDbm > bleAwayRssiThresholdDbm &&
            (input.nowMs - input.lastPeerBleSeenMs) in 0..bleFreshWindowMs

        val effectiveAwayThreshold = when (input.profile) {
            EcoPowerProfile.PERFORMANCE -> awayDeepSleepThresholdMs * 2
            EcoPowerProfile.BALANCED_AUTO -> awayDeepSleepThresholdMs
            EcoPowerProfile.ULTRA_ECO -> awayDeepSleepThresholdMs / 3
        }

        if (!input.isScreenOn) {
            return if (!bleRecentlyNearby && awayDurationMs >= effectiveAwayThreshold) {
                EcoPowerState.AWAY_DEEP_SLEEP
            } else {
                EcoPowerState.SCREEN_OFF_STANDBY
            }
        }

        return if (!bleRecentlyNearby && awayDurationMs >= effectiveAwayThreshold && input.profile == EcoPowerProfile.ULTRA_ECO) {
            EcoPowerState.AWAY_DEEP_SLEEP
        } else {
            EcoPowerState.CONNECTED_IDLE
        }
    }

    private fun describeReason(prev: EcoPowerState, next: EcoPowerState, input: EcoPowerInput): String = when {
        input.hasActiveStreamOrTransfer -> "Active media/screen stream or file transfer"
        !input.isScreenOn && next == EcoPowerState.SCREEN_OFF_STANDBY -> "Screen off standby"
        next == EcoPowerState.AWAY_DEEP_SLEEP -> "Away from paired Mac / Doze deep sleep"
        input.isConnected && next == EcoPowerState.ACTIVE_SESSION -> "Interactive connected session"
        input.isConnected && next == EcoPowerState.CONNECTED_IDLE -> "Connected idle heartbeat backoff"
        prev != next -> "Transitioned ${prev.wireValue} -> ${next.wireValue}"
        else -> "Steady ${next.wireValue}"
    }

    companion object {
        const val ACTIVE_PING_INTERVAL_MS: Long = 10_000L
        const val ACTIVE_PONG_TIMEOUT_MS: Long = 28_000L
        const val IDLE_PING_INTERVAL_MS: Long = 40_000L
        const val IDLE_PONG_TIMEOUT_MS: Long = 100_000L

        fun policyFor(state: EcoPowerState, profile: EcoPowerProfile): EcoPowerPolicy {
            return when (state) {
                EcoPowerState.ACTIVE_SESSION -> EcoPowerPolicy(
                    state = state,
                    profile = profile,
                    blePowerMode = BlePowerMode.IDLE_BALANCED,
                    websocketPingIntervalMs = ACTIVE_PING_INTERVAL_MS,
                    websocketPongTimeoutMs = ACTIVE_PONG_TIMEOUT_MS,
                    discoveryActiveAllowed = true,
                    backgroundObserversEnabled = true,
                    clipboardBackgroundSyncEnabled = true,
                    wakeLockEligible = true
                )

                EcoPowerState.CONNECTED_IDLE -> EcoPowerPolicy(
                    state = state,
                    profile = profile,
                    blePowerMode = if (profile == EcoPowerProfile.ULTRA_ECO) {
                        BlePowerMode.SCREEN_OFF_LOW_POWER
                    } else {
                        BlePowerMode.IDLE_BALANCED
                    },
                    websocketPingIntervalMs = if (profile == EcoPowerProfile.PERFORMANCE) {
                        ACTIVE_PING_INTERVAL_MS
                    } else {
                        IDLE_PING_INTERVAL_MS
                    },
                    websocketPongTimeoutMs = if (profile == EcoPowerProfile.PERFORMANCE) {
                        ACTIVE_PONG_TIMEOUT_MS
                    } else {
                        IDLE_PONG_TIMEOUT_MS
                    },
                    discoveryActiveAllowed = false,
                    backgroundObserversEnabled = true,
                    clipboardBackgroundSyncEnabled = true,
                    wakeLockEligible = false
                )

                EcoPowerState.SCREEN_OFF_STANDBY -> EcoPowerPolicy(
                    state = state,
                    profile = profile,
                    blePowerMode = BlePowerMode.SCREEN_OFF_LOW_POWER,
                    websocketPingIntervalMs = IDLE_PING_INTERVAL_MS,
                    websocketPongTimeoutMs = IDLE_PONG_TIMEOUT_MS,
                    discoveryActiveAllowed = false,
                    backgroundObserversEnabled = false,
                    clipboardBackgroundSyncEnabled = false,
                    wakeLockEligible = false
                )

                EcoPowerState.AWAY_DEEP_SLEEP -> EcoPowerPolicy(
                    state = state,
                    profile = profile,
                    blePowerMode = BlePowerMode.DEEP_SLEEP_PAUSED,
                    websocketPingIntervalMs = IDLE_PING_INTERVAL_MS,
                    websocketPongTimeoutMs = IDLE_PONG_TIMEOUT_MS,
                    discoveryActiveAllowed = false,
                    backgroundObserversEnabled = false,
                    clipboardBackgroundSyncEnabled = false,
                    wakeLockEligible = false
                )
            }
        }
    }
}

/**
 * `[FEAT-12]` Live Android Smart Eco Power coordinator.
 * Bridges screen/doze broadcasts, connection/transfer events, and remote `ECO_POWER_CONFIG`
 * updates into concrete radio, heartbeat, discovery, and observer policy actions.
 */
class EcoPowerCoordinator(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val onPolicyApplied: (EcoPowerPolicy) -> Unit = {}
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val powerManager = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
    val stateMachine = EcoPowerStateMachine()

    override val handledTypes: Set<String> = setOf(
        MessageTypes.ECO_POWER_CONFIG,
        MessageTypes.ECO_POWER_STATUS
    )

    private val _profile = MutableStateFlow(
        EcoPowerProfile.fromWire(prefs.getString(KEY_PROFILE, EcoPowerProfile.BALANCED_AUTO.wireValue))
    )
    val profile: StateFlow<EcoPowerProfile> = _profile.asStateFlow()

    private val _policy = MutableStateFlow(
        EcoPowerStateMachine.policyFor(EcoPowerState.CONNECTED_IDLE, _profile.value)
    )
    val policy: StateFlow<EcoPowerPolicy> = _policy.asStateFlow()

    private val _lastReason = MutableStateFlow("Initialized")
    val lastReason: StateFlow<String> = _lastReason.asStateFlow()

    private var screenReceiver: BroadcastReceiver? = null
    @Volatile private var isConnected: Boolean = false
    @Volatile private var isScreenOn: Boolean = true
    @Volatile private var hasActiveStreamOrTransfer: Boolean = false
    @Volatile private var isUserInteracting: Boolean = false
    @Volatile private var isDeviceIdleDoze: Boolean = false
    @Volatile private var lastActivityMs: Long = System.currentTimeMillis()
    @Volatile private var lastConnectedMs: Long = 0L
    @Volatile private var lastPeerBleRssiDbm: Int? = null
    @Volatile private var lastPeerBleSeenMs: Long = 0L

    fun startMonitoring() {
        if (screenReceiver != null) return
        isScreenOn = runCatching { powerManager?.isInteractive ?: true }.getOrDefault(true)
        isDeviceIdleDoze = runCatching { powerManager?.isDeviceIdleMode ?: false }.getOrDefault(false)

        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                when (intent?.action) {
                    Intent.ACTION_SCREEN_OFF -> updateScreenState(false)
                    Intent.ACTION_SCREEN_ON, Intent.ACTION_USER_PRESENT -> updateScreenState(true)
                    PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED -> {
                        isDeviceIdleDoze = runCatching { powerManager?.isDeviceIdleMode ?: false }.getOrDefault(false)
                        recomputeAndApply()
                    }
                }
            }
        }
        screenReceiver = receiver
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
            addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
        }
        runCatching {
            ContextCompat.registerReceiver(appContext, receiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        }
        recomputeAndApply(forceNotify = true)
    }

    fun stopMonitoring() {
        screenReceiver?.let { runCatching { appContext.unregisterReceiver(it) } }
        screenReceiver = null
    }

    fun setProfile(newProfile: EcoPowerProfile, syncToPeer: Boolean = true) {
        _profile.value = newProfile
        prefs.edit().putString(KEY_PROFILE, newProfile.wireValue).apply()
        recomputeAndApply(forceNotify = true)
        if (syncToPeer) {
            scope.launch {
                router.send(
                    type = MessageTypes.ECO_POWER_CONFIG,
                    payload = EcoPowerConfigPayload(
                        profile = newProfile.wireValue,
                        autoSleepEnabled = true,
                        lowBatteryThresholdPercent = 15
                    ),
                    serializer = EcoPowerConfigPayload.serializer()
                )
            }
        }
    }

    fun updateConnectionState(connected: Boolean) {
        isConnected = connected
        val now = System.currentTimeMillis()
        if (connected) {
            lastConnectedMs = now
            lastActivityMs = now
        }
        recomputeAndApply(forceNotify = true)
    }

    fun updateScreenState(screenOn: Boolean) {
        isScreenOn = screenOn
        if (screenOn) {
            lastActivityMs = System.currentTimeMillis()
        } else {
            isUserInteracting = false
        }
        recomputeAndApply(forceNotify = true)
    }

    fun updateActiveStreamOrTransfer(active: Boolean) {
        hasActiveStreamOrTransfer = active
        if (active) {
            lastActivityMs = System.currentTimeMillis()
        }
        recomputeAndApply(forceNotify = true)
    }

    fun markUserActivity(interacting: Boolean = true) {
        isUserInteracting = interacting
        lastActivityMs = System.currentTimeMillis()
        recomputeAndApply()
    }

    fun onPeerBleRssiObserved(rssiDbm: Int, nowMs: Long = System.currentTimeMillis()) {
        lastPeerBleRssiDbm = rssiDbm
        lastPeerBleSeenMs = nowMs
        recomputeAndApply()
    }

    fun recomputeAndApply(nowMs: Long = System.currentTimeMillis(), forceNotify: Boolean = false): EcoPowerTransition {
        val transition = stateMachine.evaluate(
            EcoPowerInput(
                profile = _profile.value,
                isConnected = isConnected,
                isScreenOn = isScreenOn,
                hasActiveStreamOrTransfer = hasActiveStreamOrTransfer,
                isUserInteracting = isUserInteracting,
                isDeviceIdleDoze = isDeviceIdleDoze,
                lastActivityMs = lastActivityMs,
                lastConnectedMs = lastConnectedMs,
                lastPeerBleRssiDbm = lastPeerBleRssiDbm,
                lastPeerBleSeenMs = lastPeerBleSeenMs,
                nowMs = nowMs
            )
        )
        val changed = forceNotify || transition.policy != _policy.value
        _policy.value = transition.policy
        _lastReason.value = transition.reason
        if (changed) {
            onPolicyApplied(transition.policy)
            if (isConnected) {
                publishStatusToPeer(transition.policy)
            }
        }
        return transition
    }

    private fun publishStatusToPeer(activePolicy: EcoPowerPolicy) {
        scope.launch {
            val bleIntervalMs = when (activePolicy.blePowerMode) {
                BlePowerMode.BOOST_LOW_LATENCY -> 500
                BlePowerMode.IDLE_BALANCED -> 5_000
                BlePowerMode.SCREEN_OFF_LOW_POWER -> 15_000
                BlePowerMode.DEEP_SLEEP_PAUSED -> 0
            }
            router.send(
                type = MessageTypes.ECO_POWER_STATUS,
                payload = EcoPowerStatusPayload(
                    state = activePolicy.state.wireValue,
                    profile = activePolicy.profile.wireValue,
                    heartbeatIntervalMs = activePolicy.websocketPingIntervalMs.toInt(),
                    bleScanIntervalMs = bleIntervalMs,
                    reason = _lastReason.value
                ),
                serializer = EcoPowerStatusPayload.serializer()
            )
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.ECO_POWER_CONFIG -> {
                val cfg = ProtocolCodec.decodePayload(envelope, EcoPowerConfigPayload.serializer())
                setProfile(EcoPowerProfile.fromWire(cfg.profile), syncToPeer = false)
            }
            MessageTypes.ECO_POWER_STATUS -> {
                // Status mirror from Mac; acknowledged passively
            }
        }
    }

    companion object {
        private const val PREFS_NAME = "droidlink_eco_power_v3"
        private const val KEY_PROFILE = "eco_power_profile"
    }
}
