package com.droidlink.app.control

import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.FindMacAckPayload
import com.droidlink.app.protocol.FindMacRingPayload
import com.droidlink.app.protocol.FindMacStopPayload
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

data class FindMacState(
    val isRinging: Boolean = false,
    val statusText: String = "Idle",
    val previousVolumePercent: Int? = null,
    val wasMuted: Boolean? = null,
    val lastUpdatedMs: Long = 0L
)

/**
 * Phase 3 (#13): Find My Mac controller on Android.
 * Triggers loud chime + full-screen "Found It / Stop" overlay on the paired Mac over mTLS,
 * overriding mute/low volume temporarily and restoring it upon dismissal.
 */
class FindMyMacModule(
    private val router: DroidLinkTransportRouter
) : DroidLinkFeatureModule {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.FIND_MAC_ACK,
        MessageTypes.FIND_MAC_STOP
    )

    private val _state = MutableStateFlow(FindMacState())
    val state: StateFlow<FindMacState> = _state.asStateFlow()

    init {
        FindMyMacBridge.attach(this)
    }

    fun ringMac(
        durationSeconds: Int = 45,
        overrideMute: Boolean = true,
        message: String = "Find My Mac triggered from Android",
        targetDeviceId: String? = null
    ) {
        _state.value = _state.value.copy(
            isRinging = true,
            statusText = "Ringing Mac…",
            lastUpdatedMs = System.currentTimeMillis()
        )
        scope.launch {
            router.send(
                type = MessageTypes.FIND_MAC_RING,
                payload = FindMacRingPayload(
                    durationSeconds = durationSeconds.coerceIn(5, 180),
                    overrideMute = overrideMute,
                    message = message
                ),
                serializer = FindMacRingPayload.serializer(),
                targetDeviceId = targetDeviceId
            )
        }
    }

    fun stopRingingMac(reason: String = "stopped_from_android", targetDeviceId: String? = null) {
        _state.value = _state.value.copy(
            isRinging = false,
            statusText = "Stopped",
            lastUpdatedMs = System.currentTimeMillis()
        )
        scope.launch {
            router.send(
                type = MessageTypes.FIND_MAC_STOP,
                payload = FindMacStopPayload(reason = reason),
                serializer = FindMacStopPayload.serializer(),
                targetDeviceId = targetDeviceId
            )
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.FIND_MAC_ACK -> {
                val ack = ProtocolCodec.decodePayload(envelope, FindMacAckPayload.serializer())
                _state.value = FindMacState(
                    isRinging = ack.ringing,
                    statusText = if (ack.ringing) "Mac is ringing loudly" else "Found & stopped on Mac",
                    previousVolumePercent = ack.previousVolumePercent,
                    wasMuted = ack.wasMuted,
                    lastUpdatedMs = System.currentTimeMillis()
                )
            }
            MessageTypes.FIND_MAC_STOP -> {
                val stop = ProtocolCodec.decodePayload(envelope, FindMacStopPayload.serializer())
                _state.value = _state.value.copy(
                    isRinging = false,
                    statusText = stop.reason ?: "Found & dismissed on Mac",
                    lastUpdatedMs = System.currentTimeMillis()
                )
            }
        }
    }
}

object FindMyMacBridge {
    @Volatile
    private var module: FindMyMacModule? = null

    fun attach(m: FindMyMacModule) {
        module = m
    }

    fun ringFromWidget(): Boolean {
        val m = module ?: return false
        m.ringMac(message = "Find My Mac triggered from Home Widget")
        return true
    }
}
