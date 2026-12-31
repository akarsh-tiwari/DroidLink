package com.droidlink.app.input

import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.TrackpadPacketFallbackPayload
import com.droidlink.app.protocol.TrackpadStartPayload
import com.droidlink.app.protocol.TrackpadStatusPayload
import com.droidlink.app.protocol.TrackpadStopPayload
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.util.Base64
import java.util.concurrent.atomic.AtomicInteger

data class TrackpadUiState(
    val isActive: Boolean = false,
    val isDragLocked: Boolean = false,
    val accessibilityGranted: Boolean = true,
    val accessibilityGuidance: String? = null,
    val errorMessage: String? = null,
    val sensitivity: Float = 1.35f,
    val naturalScroll: Boolean = true,
    val transportMode: String = "UDP",
    val rttMs: Int? = null,
    val packetsSent: Long = 0L
)

/**
 * Low-latency Wireless Trackpad & Keyboard sender over UDP (port 47928) with automatic
 * WebSocket binary-envelope fallback when UDP is blocked, unverified, or over USB loopback.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class WirelessTrackpadClient(
    private val router: DroidLinkTransportRouter,
    private val macHostProvider: () -> String?,
    private val heartbeatIntervalMs: Long = 2_000L
) : DroidLinkFeatureModule {

    override val handledTypes: Set<String> = setOf(
        MessageTypes.TRACKPAD_STATUS
    )

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    // Single-threaded IO lane preserves strict packet ordering (e.g., LeftDown before Move/LeftUp).
    private val sendScope = CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(1))
    private val seqCounter = AtomicInteger(0)

    val accelerationCurve = PointerAccelerationCurve()
    val gestureInterpreter = TrackpadGestureInterpreter(curve = accelerationCurve)

    private val _uiState = MutableStateFlow(TrackpadUiState())
    val uiState: StateFlow<TrackpadUiState> = _uiState.asStateFlow()

    @Volatile private var udpSocket: DatagramSocket? = null
    @Volatile private var targetAddress: InetAddress? = null
    @Volatile private var targetPort: Int = DroidLinkPorts.TRACKPAD_UDP_PORT
    @Volatile private var useWebsocketFallback: Boolean = false
    @Volatile private var isUsbLoopbackSession: Boolean = false
    @Volatile private var udpVerified: Boolean = false
    @Volatile private var udpMissedPongs: Int = 0

    private var heartbeatJob: Job? = null
    private var receiveJob: Job? = null

    fun startSession() {
        val host = macHostProvider()?.trim()
        if (host.isNullOrEmpty()) {
            _uiState.update {
                it.copy(
                    isActive = false,
                    errorMessage = "Connect to a paired Mac first"
                )
            }
            return
        }
        val st = _uiState.value
        val isUsbLoopback = host == "127.0.0.1" || host == "::1"
        isUsbLoopbackSession = isUsbLoopback
        udpVerified = false
        udpMissedPongs = 0

        if (isUsbLoopback) {
            // USB TCP-only port forwarding cannot carry raw UDP datagrams — route via WebSocket fallback.
            runCatching { udpSocket?.close() }
            udpSocket = null
            targetAddress = null
            useWebsocketFallback = true
            _uiState.update {
                it.copy(
                    isActive = true,
                    transportMode = "USB/WS",
                    errorMessage = null
                )
            }
        } else {
            // Route initial packets over mTLS WebSocket until UDP HeartbeatPong verifies port 47928
            // is reachable through macOS firewall/LAN — prevents silent UDP blackholes on frame 1.
            useWebsocketFallback = true
            _uiState.update {
                it.copy(
                    isActive = true,
                    transportMode = "WebSocket",
                    errorMessage = null
                )
            }
        }

        scope.launch {
            if (!isUsbLoopback) {
                runCatching {
                    targetAddress = InetAddress.getByName(host)
                    val sock = DatagramSocket().apply {
                        soTimeout = 1_500
                        trafficClass = 0x10 // IPTOS_LOWDELAY
                    }
                    udpSocket?.close()
                    udpSocket = sock
                }.onFailure {
                    useWebsocketFallback = true
                    _uiState.update { it.copy(transportMode = "WebSocket") }
                }
            }

            runCatching {
                router.send(
                    type = MessageTypes.TRACKPAD_START,
                    payload = TrackpadStartPayload(
                        udpPort = targetPort,
                        sensitivity = st.sensitivity.toDouble(),
                        naturalScroll = st.naturalScroll
                    ),
                    serializer = TrackpadStartPayload.serializer()
                )
            }

            startHeartbeatAndPongListener()
        }
    }

    fun stopSession(notifyMac: Boolean = true) {
        heartbeatJob?.cancel()
        heartbeatJob = null
        receiveJob?.cancel()
        receiveJob = null
        runCatching { udpSocket?.close() }
        udpSocket = null
        targetAddress = null
        udpVerified = false
        udpMissedPongs = 0
        gestureInterpreter.reset()
        _uiState.update { it.copy(isActive = false, isDragLocked = false, rttMs = null) }

        if (notifyMac) {
            scope.launch {
                runCatching {
                    router.send(
                        type = MessageTypes.TRACKPAD_STOP,
                        payload = TrackpadStopPayload(reason = "Closed trackpad"),
                        serializer = TrackpadStopPayload.serializer()
                    )
                }
            }
        }
    }

    fun setSensitivity(value: Float) {
        val clamped = value.coerceIn(0.5f, 2.8f)
        accelerationCurve.sensitivity = clamped
        _uiState.update { it.copy(sensitivity = clamped) }
    }

    fun setNaturalScroll(enabled: Boolean) {
        gestureInterpreter.naturalScroll = enabled
        _uiState.update { it.copy(naturalScroll = enabled) }
    }

    fun toggleDragLock() {
        val next = !_uiState.value.isDragLocked
        _uiState.update { it.copy(isDragLocked = next) }
        if (next) {
            sendPacket(TrackpadPacket.LeftDown(nextSeq()))
        } else {
            sendPacket(TrackpadPacket.LeftUp(nextSeq()))
        }
    }

    fun dispatchGestureActions(actions: List<TrackpadGestureInterpreter.GestureAction>) {
        for (action in actions) {
            when (action) {
                is TrackpadGestureInterpreter.GestureAction.Move ->
                    sendPacket(TrackpadPacket.Move(nextSeq(), action.dx, action.dy))
                is TrackpadGestureInterpreter.GestureAction.LeftClick ->
                    sendPacket(TrackpadPacket.LeftClick(nextSeq(), action.count))
                TrackpadGestureInterpreter.GestureAction.RightClick ->
                    sendPacket(TrackpadPacket.RightClick(nextSeq(), 1))
                TrackpadGestureInterpreter.GestureAction.DragStart -> {
                    _uiState.update { it.copy(isDragLocked = true) }
                    sendPacket(TrackpadPacket.LeftDown(nextSeq()))
                }
                TrackpadGestureInterpreter.GestureAction.DragEnd -> {
                    _uiState.update { it.copy(isDragLocked = false) }
                    sendPacket(TrackpadPacket.LeftUp(nextSeq()))
                }
                is TrackpadGestureInterpreter.GestureAction.Scroll ->
                    sendPacket(TrackpadPacket.Scroll(nextSeq(), action.dx, action.dy))
                is TrackpadGestureInterpreter.GestureAction.Pinch ->
                    sendPacket(TrackpadPacket.PinchZoom(nextSeq(), action.scaleDelta))
            }
        }
    }

    fun sendLeftClick(count: Int = 1) {
        sendPacket(TrackpadPacket.LeftClick(nextSeq(), count))
    }

    fun sendRightClick() {
        sendPacket(TrackpadPacket.RightClick(nextSeq(), 1))
    }

    fun sendKeyCombo(macKeyCode: Int, modifiersMask: Int = MacKeyModifiers.NONE) {
        sendPacket(TrackpadPacket.KeyEvent(nextSeq(), macKeyCode, modifiersMask, isDown = true))
        sendPacket(TrackpadPacket.KeyEvent(nextSeq(), macKeyCode, modifiersMask, isDown = false))
    }

    fun sendUnicodeText(text: String) {
        if (text.isEmpty()) return
        sendPacket(TrackpadPacket.UnicodeText(nextSeq(), text))
    }

    fun sendMediaKey(nxKeyType: Int) {
        sendPacket(TrackpadPacket.MediaKey(nextSeq(), nxKeyType))
    }

    fun sendPacket(packet: TrackpadPacket) {
        val raw = TrackpadBinaryCodec.encode(packet)
        _uiState.update { it.copy(packetsSent = it.packetsSent + 1) }

        sendScope.launch {
            val sock = udpSocket
            val addr = targetAddress
            if (!useWebsocketFallback && udpVerified && sock != null && !sock.isClosed && addr != null) {
                val udpOk = runCatching {
                    sock.send(DatagramPacket(raw, raw.size, addr, targetPort))
                }.isSuccess
                if (udpOk) return@launch
                udpVerified = false
                useWebsocketFallback = true
                _uiState.update {
                    it.copy(transportMode = if (isUsbLoopbackSession) "USB/WS" else "WebSocket")
                }
            }

            // WebSocket mTLS fallback (used on USB, before UDP pong verification, or if UDP is blocked).
            val b64 = Base64.getEncoder().encodeToString(raw)
            runCatching {
                router.send(
                    type = MessageTypes.TRACKPAD_PACKET,
                    payload = TrackpadPacketFallbackPayload(binaryBase64 = b64, seq = packet.seq),
                    serializer = TrackpadPacketFallbackPayload.serializer()
                )
            }
        }
    }

    private fun startHeartbeatAndPongListener() {
        receiveJob?.cancel()
        receiveJob = scope.launch {
            val buf = ByteArray(64)
            while (isActive && _uiState.value.isActive) {
                val sock = udpSocket ?: break
                if (sock.isClosed) break
                runCatching {
                    val dgram = DatagramPacket(buf, buf.size)
                    sock.receive(dgram)
                    val decoded = TrackpadBinaryCodec.decode(buf.copyOf(dgram.length))
                    if (decoded is TrackpadPacket.HeartbeatPong) {
                        val rtt = (System.currentTimeMillis() - decoded.echoTimestampMs).coerceIn(1L, 999L).toInt()
                        udpVerified = true
                        udpMissedPongs = 0
                        if (!isUsbLoopbackSession) {
                            useWebsocketFallback = false
                        }
                        _uiState.update {
                            it.copy(
                                rttMs = rtt,
                                transportMode = if (isUsbLoopbackSession) "USB/WS" else "UDP"
                            )
                        }
                    }
                }
            }
        }

        heartbeatJob?.cancel()
        heartbeatJob = scope.launch {
            while (isActive && _uiState.value.isActive) {
                val ping = TrackpadPacket.HeartbeatPing(nextSeq(), System.currentTimeMillis())
                val sock = udpSocket
                val addr = targetAddress
                if (!isUsbLoopbackSession && sock != null && !sock.isClosed && addr != null) {
                    val raw = TrackpadBinaryCodec.encode(ping)
                    val sent = runCatching {
                        sock.send(DatagramPacket(raw, raw.size, addr, targetPort))
                    }.isSuccess
                    if (!sent) {
                        udpVerified = false
                        useWebsocketFallback = true
                        _uiState.update { it.copy(transportMode = "WebSocket") }
                    } else if (udpVerified) {
                        udpMissedPongs += 1
                        if (udpMissedPongs >= 2) {
                            // Two consecutive probes without UDP pong: drop back to WebSocket cleanly.
                            udpVerified = false
                            useWebsocketFallback = true
                            _uiState.update { it.copy(transportMode = "WebSocket") }
                        }
                    }
                } else {
                    sendPacket(ping)
                }
                delay(heartbeatIntervalMs)
            }
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        if (envelope.type == MessageTypes.TRACKPAD_STATUS) {
            val status = ProtocolCodec.decodePayload(envelope, TrackpadStatusPayload.serializer())
            if (status.udpPort in 1..65535) {
                targetPort = status.udpPort
            }
            if (!status.active || status.udpPort !in 1..65535) {
                udpVerified = false
                useWebsocketFallback = true
            }
            _uiState.update {
                it.copy(
                    accessibilityGranted = status.accessibilityGranted,
                    accessibilityGuidance = status.guidanceMessage,
                    rttMs = status.lastRttMs ?: it.rttMs,
                    transportMode = when {
                        isUsbLoopbackSession -> "USB/WS"
                        useWebsocketFallback -> "WebSocket"
                        else -> it.transportMode
                    }
                )
            }
        }
    }

    private fun nextSeq(): Int = seqCounter.incrementAndGet()
}
