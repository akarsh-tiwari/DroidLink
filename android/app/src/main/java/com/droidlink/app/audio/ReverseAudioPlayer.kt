package com.droidlink.app.audio

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.ReverseAudioConfigPayload
import com.droidlink.app.protocol.ReverseAudioStartPayload
import com.droidlink.app.protocol.ReverseAudioStopPayload
import com.droidlink.app.protocol.ReverseAudioTelemetryPayload
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.UUID

enum class AudioOutputRoute(val displayLabel: String) {
    AUTO("Auto"),
    SPEAKER("Speaker"),
    BLUETOOTH("Bluetooth"),
    WIRED_HEADSET("Wired")
}

data class ReverseAudioUiState(
    val isStreaming: Boolean = false,
    val sessionId: String? = null,
    val activeCodec: String = "opus",
    val sampleRateHz: Int = 48_000,
    val channels: Int = 2,
    val volume: Float = 1.0f,
    val isMuted: Boolean = false,
    val selectedRoute: AudioOutputRoute = AudioOutputRoute.AUTO,
    val availableRoutes: List<AudioOutputRoute> = listOf(AudioOutputRoute.AUTO, AudioOutputRoute.SPEAKER),
    val activeDeviceName: String = "System Default",
    val jitterMs: Double = 0.0,
    val bufferedPackets: Int = 0,
    val droppedPackets: Int = 0,
    val jitterTargetMs: Int = 30,
    val screenCaptureGranted: Boolean = true,
    val lastError: String? = null
)

/**
 * Low-latency Mac -> Android reverse audio player (#9).
 *
 * Receives UDP audio frames on [DroidLinkPorts.REVERSE_AUDIO_PORT] (47929),
 * orders packets through [AudioJitterBuffer], decodes Opus via hardware/platform [MediaCodec]
 * (or passes 48kHz stereo PCM16 directly), and plays through [AudioTrack] configured with
 * [AudioTrack.PERFORMANCE_MODE_LOW_LATENCY] + live volume/mute/output routing.
 */
class ReverseAudioPlayer(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val localIpProvider: () -> String? = { discoverLocalWifiIpv4() }
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val audioManager = appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.REVERSE_AUDIO_START,
        MessageTypes.REVERSE_AUDIO_STOP,
        MessageTypes.REVERSE_AUDIO_CONFIG,
        MessageTypes.REVERSE_AUDIO_TELEMETRY
    )

    private val _uiState = MutableStateFlow(ReverseAudioUiState())
    val uiState: StateFlow<ReverseAudioUiState> = _uiState.asStateFlow()

    private val jitterBuffer = AudioJitterBuffer(targetDepthPackets = 3, maxDepthPackets = 18)
    private val playoutSignal = EventDrivenPlayoutSignal()

    private var udpSocket: DatagramSocket? = null
    private var receiveJob: Job? = null
    private var playoutJob: Job? = null
    private var telemetryJob: Job? = null

    private var audioTrack: AudioTrack? = null
    private var opusDecoder: OpusFrameDecoder? = null
    private val trackLock = Any()

    @Volatile
    private var running: Boolean = false

    private val deviceCallback = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
            refreshAvailableOutputRoutes()
            applyPreferredRouting()
        }

        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
            refreshAvailableOutputRoutes()
            applyPreferredRouting()
        }
    }

    init {
        refreshAvailableOutputRoutes()
        runCatching { audioManager.registerAudioDeviceCallback(deviceCallback, null) }
    }

    fun startStreaming(
        preferredCodec: String = "opus",
        jitterTargetMs: Int = _uiState.value.jitterTargetMs
    ) {
        val localIp = localIpProvider()
        if (localIp.isNullOrBlank()) {
            _uiState.update { it.copy(lastError = "No local Wi-Fi IPv4 address available for audio stream") }
            return
        }
        val sessionId = UUID.randomUUID().toString()
        val depthPackets = (jitterTargetMs / 10).coerceIn(1, 10)
        jitterBuffer.reset()
        jitterBuffer.setTargetDepthPackets(depthPackets)

        startLocalReceiver(sessionId = sessionId, sampleRateHz = 48_000, channels = 2, codecName = preferredCodec)

        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.REVERSE_AUDIO_START,
                    payload = ReverseAudioStartPayload(
                        sessionId = sessionId,
                        targetHost = localIp,
                        targetUdpPort = DroidLinkPorts.REVERSE_AUDIO_PORT,
                        preferredCodec = preferredCodec,
                        sampleRateHz = 48_000,
                        channels = 2,
                        frameDurationMs = 10,
                        jitterTargetMs = jitterTargetMs
                    ),
                    serializer = ReverseAudioStartPayload.serializer()
                )
            }.onFailure { err ->
                _uiState.update { it.copy(lastError = err.message ?: "Failed to request Mac audio stream") }
            }
        }
    }

    fun stopStreaming(notifyMac: Boolean = true) {
        val sid = _uiState.value.sessionId
        running = false
        receiveJob?.cancel()
        receiveJob = null
        playoutJob?.cancel()
        playoutJob = null
        telemetryJob?.cancel()
        telemetryJob = null

        runCatching { udpSocket?.close() }
        udpSocket = null

        synchronized(trackLock) {
            runCatching {
                audioTrack?.pause()
                audioTrack?.flush()
                audioTrack?.stop()
                audioTrack?.release()
            }
            audioTrack = null
            runCatching { opusDecoder?.release() }
            opusDecoder = null
        }
        playoutSignal.drainPending()
        jitterBuffer.reset()

        _uiState.update {
            it.copy(
                isStreaming = false,
                sessionId = null,
                bufferedPackets = 0,
                jitterMs = 0.0
            )
        }

        if (notifyMac && sid != null) {
            scope.launch {
                runCatching {
                    router.send(
                        type = MessageTypes.REVERSE_AUDIO_STOP,
                        payload = ReverseAudioStopPayload(sessionId = sid, reason = "Stopped on Android"),
                        serializer = ReverseAudioStopPayload.serializer()
                    )
                }
            }
        }
    }

    fun setVolume(volume: Float) {
        val clamped = volume.coerceIn(0f, 1f)
        _uiState.update { it.copy(volume = clamped) }
        applyTrackGain()
    }

    fun setMuted(muted: Boolean) {
        _uiState.update { it.copy(isMuted = muted) }
        applyTrackGain()
    }

    fun setJitterTargetMs(targetMs: Int) {
        val clamped = targetMs.coerceIn(10, 100)
        jitterBuffer.setTargetDepthPackets((clamped / 10).coerceIn(1, 10))
        _uiState.update { it.copy(jitterTargetMs = clamped) }
        val sid = _uiState.value.sessionId ?: return
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.REVERSE_AUDIO_CONFIG,
                    payload = ReverseAudioConfigPayload(sessionId = sid, jitterTargetMs = clamped),
                    serializer = ReverseAudioConfigPayload.serializer()
                )
            }
        }
    }

    fun selectOutputRoute(route: AudioOutputRoute) {
        _uiState.update { it.copy(selectedRoute = route) }
        applyPreferredRouting()
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.REVERSE_AUDIO_START -> {
                val payload = ProtocolCodec.decodePayload(envelope, ReverseAudioStartPayload.serializer())
                jitterBuffer.reset()
                jitterBuffer.setTargetDepthPackets((payload.jitterTargetMs / 10).coerceIn(1, 10))
                startLocalReceiver(
                    sessionId = payload.sessionId,
                    sampleRateHz = payload.sampleRateHz,
                    channels = payload.channels,
                    codecName = payload.preferredCodec
                )
            }

            MessageTypes.REVERSE_AUDIO_STOP -> {
                stopStreaming(notifyMac = false)
            }

            MessageTypes.REVERSE_AUDIO_CONFIG -> {
                val cfg = ProtocolCodec.decodePayload(envelope, ReverseAudioConfigPayload.serializer())
                cfg.volume?.let { setVolume(it.toFloat()) }
                cfg.muted?.let { setMuted(it) }
                cfg.jitterTargetMs?.let { setJitterTargetMs(it) }
            }

            MessageTypes.REVERSE_AUDIO_TELEMETRY -> {
                val tel = ProtocolCodec.decodePayload(envelope, ReverseAudioTelemetryPayload.serializer())
                _uiState.update {
                    it.copy(
                        activeCodec = tel.codec,
                        sampleRateHz = tel.sampleRateHz,
                        channels = tel.channels,
                        screenCaptureGranted = tel.screenCaptureGranted,
                        lastError = if (!tel.screenCaptureGranted) {
                            "Grant Screen & System Audio Recording permission to DroidLink on your Mac."
                        } else {
                            null
                        }
                    )
                }
            }
        }
    }

    fun release() {
        stopStreaming(notifyMac = false)
        runCatching { audioManager.unregisterAudioDeviceCallback(deviceCallback) }
    }

    private fun startLocalReceiver(
        sessionId: String,
        sampleRateHz: Int,
        channels: Int,
        codecName: String
    ) {
        stopStreaming(notifyMac = false)

        val socket = runCatching {
            DatagramSocket(null).apply {
                reuseAddress = true
                receiveBufferSize = 256 * 1024
                soTimeout = 200
                bind(InetSocketAddress(DroidLinkPorts.REVERSE_AUDIO_PORT))
            }
        }.getOrElse { err ->
            _uiState.update { it.copy(lastError = "Audio UDP bind failed: ${err.message}") }
            return
        }

        val track = createLowLatencyAudioTrack(sampleRateHz, channels)
        if (track == null) {
            runCatching { socket.close() }
            _uiState.update { it.copy(lastError = "Unable to initialize low-latency AudioTrack") }
            return
        }

        synchronized(trackLock) {
            audioTrack = track
            opusDecoder = runCatching { OpusFrameDecoder(sampleRateHz, channels) }.getOrNull()
        }
        udpSocket = socket
        running = true

        applyTrackGain()
        applyPreferredRouting()
        track.play()

        _uiState.update {
            it.copy(
                isStreaming = true,
                sessionId = sessionId,
                activeCodec = codecName,
                sampleRateHz = sampleRateHz,
                channels = channels,
                lastError = null
            )
        }

        playoutSignal.drainPending()

        receiveJob = scope.launch {
            val rxBuf = ByteArray(ReverseAudioPacketCodec.HEADER_SIZE_BYTES + ReverseAudioPacketCodec.MAX_PAYLOAD_BYTES)
            val dp = DatagramPacket(rxBuf, rxBuf.size)
            while (isActive && running) {
                try {
                    socket.receive(dp)
                    val packet = ReverseAudioPacketCodec.decode(dp.data, dp.length) ?: continue
                    jitterBuffer.push(packet, System.currentTimeMillis())
                    // [OPT-7] Wake playoutJob strictly on packet arrival (zero busy-poll spin).
                    playoutSignal.notifyPacketAvailable()
                } catch (_: java.net.SocketTimeoutException) {
                    // Normal socket read timeout so cancellation checks run cleanly
                } catch (_: Exception) {
                    if (!running) break
                }
            }
        }

        playoutJob = scope.launch {
            while (isActive && running) {
                var packet = jitterBuffer.pop()
                while (packet != null && isActive && running) {
                    renderPacket(packet)
                    packet = jitterBuffer.pop()
                }
                if (!isActive || !running) break
                // [OPT-7] Suspend until receiveJob signals a newly arrived packet (eliminates 250 Hz delay(4L) loop).
                playoutSignal.awaitPacketAvailable()
            }
        }

        telemetryJob = scope.launch {
            while (isActive && running) {
                delay(1_000L)
                val stats = jitterBuffer.stats()
                val totalDropped = stats.droppedLatePackets + stats.overflowDrops + stats.packetLossCount
                _uiState.update {
                    it.copy(
                        jitterMs = stats.jitterMs,
                        bufferedPackets = stats.bufferedPackets,
                        droppedPackets = totalDropped
                    )
                }
                val cur = _uiState.value
                val sid = cur.sessionId ?: continue
                runCatching {
                    router.send(
                        type = MessageTypes.REVERSE_AUDIO_TELEMETRY,
                        payload = ReverseAudioTelemetryPayload(
                            sessionId = sid,
                            codec = cur.activeCodec,
                            sampleRateHz = cur.sampleRateHz,
                            channels = cur.channels,
                            jitterMs = stats.jitterMs,
                            droppedPackets = totalDropped,
                            screenCaptureGranted = cur.screenCaptureGranted
                        ),
                        serializer = ReverseAudioTelemetryPayload.serializer()
                    )
                }
            }
        }
    }

    private fun renderPacket(packet: ReverseAudioPacket) {
        val pcmBytes = when (packet.codec) {
            ReverseAudioCodec.PCM16 -> packet.payload
            ReverseAudioCodec.OPUS -> {
                synchronized(trackLock) {
                    opusDecoder?.decode(packet.payload, packet.ptsUs)
                }
            }
        }
        if (pcmBytes != null && pcmBytes.isNotEmpty()) {
            synchronized(trackLock) {
                val activeTrack = audioTrack
                if (activeTrack != null && activeTrack.playState == AudioTrack.PLAYSTATE_PLAYING) {
                    activeTrack.write(pcmBytes, 0, pcmBytes.size, AudioTrack.WRITE_BLOCKING)
                }
            }
        }
        if (_uiState.value.activeCodec != packet.codec.wireName) {
            _uiState.update { it.copy(activeCodec = packet.codec.wireName) }
        }
    }

    private fun createLowLatencyAudioTrack(sampleRateHz: Int, channels: Int): AudioTrack? {
        val channelMask = if (channels == 1) AudioFormat.CHANNEL_OUT_MONO else AudioFormat.CHANNEL_OUT_STEREO
        val minBuf = AudioTrack.getMinBufferSize(
            sampleRateHz,
            channelMask,
            AudioFormat.ENCODING_PCM_16BIT
        ).coerceAtLeast(3840)

        return runCatching {
            AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setSampleRate(sampleRateHz)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setChannelMask(channelMask)
                        .build()
                )
                .setBufferSizeInBytes(minBuf)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
                .build()
        }.getOrNull()
    }

    private fun applyTrackGain() {
        val state = _uiState.value
        val gain = if (state.isMuted) 0f else state.volume
        synchronized(trackLock) {
            audioTrack?.setVolume(gain)
        }
    }

    private fun refreshAvailableOutputRoutes() {
        val outputs = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        val routes = linkedSetOf(AudioOutputRoute.AUTO, AudioOutputRoute.SPEAKER)
        for (dev in outputs) {
            when (dev.type) {
                AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
                AudioDeviceInfo.TYPE_BLE_HEADSET,
                AudioDeviceInfo.TYPE_BLE_SPEAKER -> routes.add(AudioOutputRoute.BLUETOOTH)

                AudioDeviceInfo.TYPE_WIRED_HEADSET,
                AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                AudioDeviceInfo.TYPE_USB_HEADSET,
                AudioDeviceInfo.TYPE_USB_DEVICE -> routes.add(AudioOutputRoute.WIRED_HEADSET)
            }
        }
        _uiState.update { it.copy(availableRoutes = routes.toList()) }
    }

    private fun applyPreferredRouting() {
        val selected = _uiState.value.selectedRoute
        val outputs = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        val targetDevice: AudioDeviceInfo? = when (selected) {
            AudioOutputRoute.AUTO -> null
            AudioOutputRoute.SPEAKER -> outputs.firstOrNull {
                it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
            }
            AudioOutputRoute.BLUETOOTH -> outputs.firstOrNull {
                it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                    it.type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                    it.type == AudioDeviceInfo.TYPE_BLE_SPEAKER ||
                    it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO
            }
            AudioOutputRoute.WIRED_HEADSET -> outputs.firstOrNull {
                it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                    it.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                    it.type == AudioDeviceInfo.TYPE_USB_HEADSET ||
                    it.type == AudioDeviceInfo.TYPE_USB_DEVICE
            }
        }

        synchronized(trackLock) {
            audioTrack?.preferredDevice = targetDevice
        }
        val label = targetDevice?.productName?.toString()?.takeIf { it.isNotBlank() }
            ?: when (selected) {
                AudioOutputRoute.AUTO -> "System Default"
                AudioOutputRoute.SPEAKER -> "Phone Speaker"
                AudioOutputRoute.BLUETOOTH -> "Bluetooth Audio"
                AudioOutputRoute.WIRED_HEADSET -> "Wired Headset"
            }
        _uiState.update { it.copy(activeDeviceName = label) }
    }

    companion object {
        fun discoverLocalWifiIpv4(): String? {
            return runCatching {
                NetworkInterface.getNetworkInterfaces()?.toList()
                    ?.filter { it.isUp && !it.isLoopback && !it.isVirtual }
                    ?.flatMap { it.inetAddresses.toList() }
                    ?.filterIsInstance<Inet4Address>()
                    ?.firstOrNull { !it.isLoopbackAddress && !it.isLinkLocalAddress }
                    ?.hostAddress
            }.getOrNull()
        }
    }
}

/**
 * `[OPT-7]` Conflated event-driven signal connecting `receiveJob` to `playoutJob`
 * so audio playout suspends with zero CPU wakeups when the jitter buffer is empty.
 */
class EventDrivenPlayoutSignal {
    private val channel = Channel<Unit>(Channel.CONFLATED)

    fun notifyPacketAvailable() {
        channel.trySend(Unit)
    }

    suspend fun awaitPacketAvailable() {
        channel.receive()
    }

    fun drainPending() {
        channel.tryReceive()
    }
}

/**
 * Platform Android [MediaCodec] Opus frame decoder producing 16-bit signed PCM frames.
 * Configures RFC 7845 OpusHead + pre-skip + seek-preroll CSD buffers required by Android MediaCodec.
 */
private class OpusFrameDecoder(
    sampleRateHz: Int,
    channels: Int
) {
    private val codec: MediaCodec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
    private val bufferInfo = MediaCodec.BufferInfo()

    init {
        val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, sampleRateHz, channels).apply {
            setByteBuffer("csd-0", buildOpusHead(sampleRateHz, channels))
            setByteBuffer("csd-1", longLeBuffer(0L)) // Pre-skip in ns
            setByteBuffer("csd-2", longLeBuffer(80_000_000L)) // Seek pre-roll 80ms in ns
        }
        codec.configure(format, null, null, 0)
        codec.start()
    }

    fun decode(encodedFrame: ByteArray, ptsUs: Long): ByteArray? {
        val inIndex = codec.dequeueInputBuffer(5_000L)
        if (inIndex >= 0) {
            val inBuf = codec.getInputBuffer(inIndex) ?: return null
            inBuf.clear()
            inBuf.put(encodedFrame)
            codec.queueInputBuffer(inIndex, 0, encodedFrame.size, ptsUs, 0)
        }

        val outIndex = codec.dequeueOutputBuffer(bufferInfo, 5_000L)
        if (outIndex >= 0) {
            val outBuf = codec.getOutputBuffer(outIndex)
            val pcm = if (outBuf != null && bufferInfo.size > 0) {
                outBuf.position(bufferInfo.offset)
                outBuf.limit(bufferInfo.offset + bufferInfo.size)
                ByteArray(bufferInfo.size).also { outBuf.get(it) }
            } else {
                null
            }
            codec.releaseOutputBuffer(outIndex, false)
            return pcm
        }
        return null
    }

    fun release() {
        runCatching { codec.stop() }
        runCatching { codec.release() }
    }

    private fun buildOpusHead(sampleRateHz: Int, channels: Int): ByteBuffer {
        val bb = ByteBuffer.allocate(19).order(ByteOrder.LITTLE_ENDIAN)
        bb.put("OpusHead".toByteArray(Charsets.US_ASCII))
        bb.put(1.toByte()) // Version
        bb.put(channels.toByte())
        bb.putShort(0) // Pre-skip
        bb.putInt(sampleRateHz)
        bb.putShort(0) // Output gain
        bb.put(0.toByte()) // Channel mapping family 0
        bb.flip()
        return bb
    }

    private fun longLeBuffer(value: Long): ByteBuffer =
        ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(value).apply { flip() }
}
