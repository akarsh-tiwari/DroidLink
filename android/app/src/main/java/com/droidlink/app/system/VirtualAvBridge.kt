package com.droidlink.app.system

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.AvStreamConfigPayload
import com.droidlink.app.protocol.AvStreamSdpPayload
import com.droidlink.app.protocol.AvStreamStartPayload
import com.droidlink.app.protocol.AvStreamStopPayload
import com.droidlink.app.protocol.AvStreamTelemetryPayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.VirtualMicStatusPayload
import kotlin.math.sqrt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import com.macconnect.app.security.IdentityStore
import java.io.BufferedOutputStream
import java.io.DataOutputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

data class WebcamStreamUiState(
    val isStreaming: Boolean = false,
    val isAudioOnly: Boolean = false,
    val sessionId: String? = null,
    val cameraFacing: String = "back",
    val resolutionPreset: WebcamResolutionPreset = WebcamResolutionPreset.HD_720P,
    val orientationDegrees: Int = 0,
    val micMuted: Boolean = false,
    val torchEnabled: Boolean = false,
    val zoomRatio: Float = 1.0f,
    val exposureCompensation: Int = 0,
    val orientationLocked: Boolean = false,
    val targetFps: Int = 30,
    val fps: Double = 0.0,
    val bitrateKbps: Int = 0,
    val pixelFormat: String = "h264",
    val micLevel: Float = 0f,
    val aecActive: Boolean = false,
    val nsActive: Boolean = false,
    val macVirtualMicInstalled: Boolean = false,
    val macVirtualMicRegistered: Boolean = false,
    val encryptedTls: Boolean = true,
    val lastError: String? = null
)

/**
 * Android low-latency Virtual Webcam (CameraX -> Hardware H.264 MediaCodec / NV12) +
 * Native Virtual Microphone (AudioRecord VOICE_COMMUNICATION + hardware AEC/NS/AGC, 48kHz 16-bit PCM)
 * LAN streamer feeding macOS CoreMediaIO Camera Extension and native CoreAudio HAL DroidLinkAudio.driver
 * over mutual-TLS 1.3 (port 47924).
 */
class VirtualAvBridge(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val macHostProvider: () -> String?,
    private val sslSocketFactoryProvider: (() -> SSLSocketFactory)? = null,
    private val fallbackHostsProvider: () -> List<String> = { emptyList() }
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.AV_STREAM_START,
        MessageTypes.AV_STREAM_STOP,
        MessageTypes.AV_STREAM_OFFER,
        MessageTypes.AV_STREAM_CONFIG,
        MessageTypes.VIRTUAL_MIC_STATUS
    )

    private val _isStreaming = MutableStateFlow(false)
    val isStreaming: StateFlow<Boolean> = _isStreaming.asStateFlow()

    private val _uiState = MutableStateFlow(WebcamStreamUiState())
    val uiState: StateFlow<WebcamStreamUiState> = _uiState.asStateFlow()

    private var pendingStartConfig: AvStreamStartPayload? = null
    private var activeSessionId: String? = null
    private var activeRequesterId: String? = null
    private var framingVersion: Int = 2
    private var mediaSocket: Socket? = null
    private var dataOut: DataOutputStream? = null
    private val writeLock = Any()

    private var audioCaptureJob: Job? = null
    private var telemetryJob: Job? = null
    private val framesSentCounter = AtomicLong(0L)
    private val bytesSentCounter = AtomicLong(0L)

    @Volatile
    private var micMuted: Boolean = false

    @Volatile
    private var torchEnabled: Boolean = false

    private val cameraStreamer = CameraXWebcamStreamer(
        context = appContext,
        onEncodedPacket = { packet ->
            framesSentCounter.incrementAndGet()
            bytesSentCounter.addAndGet(packet.payload.size.toLong())
            sendPacket(packet)
        },
        onOrientationChanged = { degrees ->
            _uiState.update { it.copy(orientationDegrees = degrees) }
            val sid = activeSessionId
            if (_isStreaming.value && sid != null) {
                scope.launch {
                    runCatching {
                        router.send(
                            type = MessageTypes.AV_STREAM_CONFIG,
                            payload = AvStreamConfigPayload(
                                sessionId = sid,
                                orientationDegrees = degrees
                            ),
                            serializer = AvStreamConfigPayload.serializer(),
                            targetDeviceId = activeRequesterId
                        )
                    }
                }
            }
        },
        onError = { err ->
            _uiState.update { it.copy(lastError = err.message ?: "Camera stream error") }
            stopStreaming(notifyMac = true)
        }
    )

    fun getCameraStreamer(): CameraXWebcamStreamer = cameraStreamer

    fun syncLiveControlUiState(lensWire: String, zoomRatio: Float, torchEnabled: Boolean) {
        this.torchEnabled = torchEnabled
        _uiState.update {
            it.copy(
                cameraFacing = lensWire,
                zoomRatio = zoomRatio,
                torchEnabled = torchEnabled
            )
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.AV_STREAM_START -> {
                val cfg = ProtocolCodec.decodePayload(envelope, AvStreamStartPayload.serializer())
                pendingStartConfig = cfg
                framingVersion = cfg.framingVersion
                _uiState.update {
                    it.copy(
                        cameraFacing = cfg.cameraFacing,
                        resolutionPreset = WebcamResolutionPreset.fromDimensions(cfg.width, cfg.height),
                        orientationDegrees = cfg.orientationDegrees,
                        pixelFormat = cfg.pixelFormat,
                        lastError = null
                    )
                }
            }

            MessageTypes.AV_STREAM_OFFER -> {
                val offer = ProtocolCodec.decodePayload(envelope, AvStreamSdpPayload.serializer())
                val cfg = pendingStartConfig ?: AvStreamStartPayload(
                    sessionId = offer.sessionId,
                    video = true,
                    audio = true,
                    cameraFacing = _uiState.value.cameraFacing,
                    width = _uiState.value.resolutionPreset.width,
                    height = _uiState.value.resolutionPreset.height,
                    fps = 30,
                    bitrateKbps = _uiState.value.resolutionPreset.defaultBitrateKbps,
                    pixelFormat = "h264",
                    orientationDegrees = cameraStreamer.orientationDegrees,
                    framingVersion = 2
                )
                val (host, port) = parseSdpEndpoint(offer.sdp)
                startStreaming(
                    config = cfg,
                    host = host ?: macHostProvider() ?: "127.0.0.1",
                    port = port,
                    requesterDeviceId = envelope.deviceId
                )
            }

            MessageTypes.AV_STREAM_CONFIG -> {
                val cfg = ProtocolCodec.decodePayload(envelope, AvStreamConfigPayload.serializer())
                applyRuntimeConfig(cfg)
            }

            MessageTypes.AV_STREAM_STOP -> {
                stopStreaming(notifyMac = false)
            }

            MessageTypes.VIRTUAL_MIC_STATUS -> {
                val status = ProtocolCodec.decodePayload(envelope, VirtualMicStatusPayload.serializer())
                _uiState.update {
                    it.copy(
                        macVirtualMicInstalled = status.driverInstalled,
                        macVirtualMicRegistered = status.coreAudioRegistered
                    )
                }
            }
        }
    }

    /**
     * Starts an audio-only Virtual Microphone stream directly to macOS DroidLinkAudio.driver
     * without turning on the phone camera.
     */
    fun startVirtualMicOnly(macPort: Int = DEFAULT_AV_MEDIA_PORT) {
        val host = macHostProvider()
        if (host.isNullOrBlank()) {
            _uiState.update { it.copy(lastError = "Connect to a Mac before starting Virtual Microphone") }
            return
        }
        val sessionId = UUID.randomUUID().toString()
        val cfg = AvStreamStartPayload(
            sessionId = sessionId,
            video = false,
            audio = true,
            cameraFacing = _uiState.value.cameraFacing,
            width = 1280,
            height = 720,
            fps = 0,
            bitrateKbps = 768,
            pixelFormat = "pcm16",
            orientationDegrees = 0,
            framingVersion = 2
        )
        pendingStartConfig = cfg
        framingVersion = 2
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.AV_STREAM_START,
                    payload = cfg,
                    serializer = AvStreamStartPayload.serializer()
                )
            }
        }
        startStreaming(cfg, host, macPort, requesterDeviceId = null)
    }

    /**
     * Initiates a virtual webcam stream directly from Android UI towards the connected Mac's AV port.
     */
    fun startFromAndroidUi(
        cameraFacing: String = _uiState.value.cameraFacing,
        preset: WebcamResolutionPreset = _uiState.value.resolutionPreset,
        includeAudio: Boolean = true,
        macPort: Int = DEFAULT_AV_MEDIA_PORT
    ) {
        val host = macHostProvider()
        if (host.isNullOrBlank()) {
            _uiState.update { it.copy(lastError = "Connect to a Mac before starting Virtual Webcam") }
            return
        }
        val sessionId = UUID.randomUUID().toString()
        val cfg = AvStreamStartPayload(
            sessionId = sessionId,
            video = true,
            audio = includeAudio,
            cameraFacing = cameraFacing,
            width = preset.width,
            height = preset.height,
            fps = 30,
            bitrateKbps = preset.defaultBitrateKbps,
            pixelFormat = "h264",
            orientationDegrees = cameraStreamer.orientationDegrees,
            framingVersion = 2
        )
        pendingStartConfig = cfg
        framingVersion = 2
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.AV_STREAM_START,
                    payload = cfg,
                    serializer = AvStreamStartPayload.serializer()
                )
            }
        }
        startStreaming(cfg, host, macPort, requesterDeviceId = null)
    }

    fun toggleCameraFacing() {
        val nextFacing = if (_uiState.value.cameraFacing == "front") "back" else "front"
        _uiState.update { it.copy(cameraFacing = nextFacing) }
        val sid = activeSessionId
        if (_isStreaming.value && sid != null) {
            applyRuntimeConfig(AvStreamConfigPayload(sessionId = sid, cameraFacing = nextFacing))
            scope.launch {
                runCatching {
                    router.send(
                        type = MessageTypes.AV_STREAM_CONFIG,
                        payload = AvStreamConfigPayload(sessionId = sid, cameraFacing = nextFacing),
                        serializer = AvStreamConfigPayload.serializer(),
                        targetDeviceId = activeRequesterId
                    )
                }
            }
        }
    }

    fun setResolutionPreset(preset: WebcamResolutionPreset) {
        _uiState.update { it.copy(resolutionPreset = preset) }
        val sid = activeSessionId
        if (_isStreaming.value && sid != null) {
            applyRuntimeConfig(AvStreamConfigPayload(sessionId = sid, resolutionPreset = preset.id))
            scope.launch {
                runCatching {
                    router.send(
                        type = MessageTypes.AV_STREAM_CONFIG,
                        payload = AvStreamConfigPayload(sessionId = sid, resolutionPreset = preset.id),
                        serializer = AvStreamConfigPayload.serializer(),
                        targetDeviceId = activeRequesterId
                    )
                }
            }
        }
    }

    fun setMicMuted(muted: Boolean) {
        micMuted = muted
        _uiState.update { it.copy(micMuted = muted) }
    }

    fun setTorchEnabled(enabled: Boolean) {
        torchEnabled = enabled
        _uiState.update { it.copy(torchEnabled = enabled) }
        cameraStreamer.reconfigure(torch = enabled)
    }

    fun setZoomRatio(zoom: Float) {
        val clamped = zoom.coerceIn(1.0f, 8.0f)
        _uiState.update { it.copy(zoomRatio = clamped) }
        cameraStreamer.reconfigure(zoom = clamped.toDouble())
    }

    fun setExposureCompensation(index: Int) {
        val clamped = index.coerceIn(-12, 12)
        _uiState.update { it.copy(exposureCompensation = clamped) }
        cameraStreamer.reconfigure(exposureCompensation = clamped)
    }

    fun triggerFocusAt(normX: Float, normY: Float) {
        cameraStreamer.reconfigure(
            focusNormX = normX.coerceIn(0f, 1f).toDouble(),
            focusNormY = normY.coerceIn(0f, 1f).toDouble()
        )
    }

    fun setOrientationLocked(locked: Boolean) {
        _uiState.update { it.copy(orientationLocked = locked) }
        cameraStreamer.reconfigure(orientationLock = locked)
    }

    fun setTargetFps(fps: Int) {
        val clamped = fps.coerceIn(15, 60)
        _uiState.update { it.copy(targetFps = clamped) }
        cameraStreamer.reconfigure(fps = clamped)
    }

    private fun startStreaming(
        config: AvStreamStartPayload,
        host: String,
        port: Int,
        requesterDeviceId: String?
    ) {
        stopStreaming(notifyMac = false)
        activeSessionId = config.sessionId
        activeRequesterId = requesterDeviceId
        framingVersion = config.framingVersion
        val preset = WebcamResolutionPreset.fromDimensions(config.width, config.height)
        framesSentCounter.set(0L)
        bytesSentCounter.set(0L)

        scope.launch {
            runCatching {
                val factory = sslSocketFactoryProvider?.invoke()
                    ?: throw IOException("mTLS 1.3 credentials unavailable for encrypted webcam port $port")
                val socket = connectEncryptedAvSocket(factory, host, port)
                mediaSocket = socket
                dataOut = DataOutputStream(BufferedOutputStream(socket.getOutputStream(), 65_536))
                _isStreaming.value = true
                _uiState.update {
                    it.copy(
                        isStreaming = true,
                        isAudioOnly = !config.video && config.audio,
                        sessionId = config.sessionId,
                        cameraFacing = config.cameraFacing,
                        resolutionPreset = preset,
                        pixelFormat = config.pixelFormat,
                        encryptedTls = true,
                        lastError = null
                    )
                }

                if (config.video && hasPermission(Manifest.permission.CAMERA)) {
                    cameraStreamer.start(
                        cameraFacing = config.cameraFacing,
                        preset = preset,
                        fps = config.fps,
                        bitrateKbps = config.bitrateKbps,
                        pixelFormat = config.pixelFormat,
                        initialTorch = torchEnabled
                    )
                }
                if (config.audio && hasPermission(Manifest.permission.RECORD_AUDIO)) {
                    startPcmAudioCapture()
                }
                startTelemetryLoop(config.sessionId)

                router.send(
                    type = MessageTypes.AV_STREAM_ANSWER,
                    payload = AvStreamSdpPayload(sessionId = config.sessionId, sdp = "a=ready"),
                    serializer = AvStreamSdpPayload.serializer(),
                    targetDeviceId = requesterDeviceId
                )
            }.onFailure { err ->
                _uiState.update { it.copy(lastError = err.message ?: "Failed to connect AV stream") }
                stopStreaming(notifyMac = true)
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun startPcmAudioCapture() {
        val sampleRate = 48_000
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        ).coerceAtLeast(3840)

        val recorder = AudioRecord(
            MediaRecorder.AudioSource.VOICE_COMMUNICATION,
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            minBuf * 2
        )

        val sessionId = recorder.audioSessionId
        val aec = if (AcousticEchoCanceler.isAvailable()) {
            runCatching { AcousticEchoCanceler.create(sessionId)?.apply { enabled = true } }.getOrNull()
        } else null
        val ns = if (NoiseSuppressor.isAvailable()) {
            runCatching { NoiseSuppressor.create(sessionId)?.apply { enabled = true } }.getOrNull()
        } else null
        val agc = if (AutomaticGainControl.isAvailable()) {
            runCatching { AutomaticGainControl.create(sessionId)?.apply { enabled = true } }.getOrNull()
        } else null

        _uiState.update {
            it.copy(
                aecActive = aec?.enabled == true,
                nsActive = ns?.enabled == true
            )
        }

        audioCaptureJob = scope.launch {
            val pcmBuf = ByteArray(1920) // 20ms @ 48kHz 16-bit mono
            runCatching {
                recorder.startRecording()
                while (isActive && _isStreaming.value) {
                    val n = recorder.read(pcmBuf, 0, pcmBuf.size)
                    if (n > 0) {
                        val outBytes = if (micMuted) {
                            ByteArray(n)
                        } else {
                            pcmBuf.copyOf(n).also {
                                com.droidlink.app.mirror.ScreenMirrorService.softLimitPcm16InPlace(it, n)
                            }
                        }
                        val level = if (micMuted) 0f else computeNormalizedRms(outBytes, n)
                        _uiState.update { it.copy(micLevel = level) }
                        bytesSentCounter.addAndGet(n.toLong())
                        sendPacket(
                            WebcamFramePacket(
                                kind = WebcamFrameCodec.KIND_PCM16,
                                flags = 0,
                                orientationDegrees = 0,
                                ptsUs = System.nanoTime() / 1000L,
                                payload = outBytes
                            )
                        )
                    }
                }
            }
            runCatching { aec?.release() }
            runCatching { ns?.release() }
            runCatching { agc?.release() }
            runCatching {
                recorder.stop()
                recorder.release()
            }
            _uiState.update { it.copy(micLevel = 0f, aecActive = false, nsActive = false) }
        }
    }

    private fun computeNormalizedRms(pcm16Le: ByteArray, length: Int): Float {
        val sampleCount = length / 2
        if (sampleCount <= 0) return 0f
        var sumSq = 0.0
        var i = 0
        while (i + 1 < length) {
            val lo = pcm16Le[i].toInt() and 0xFF
            val hi = pcm16Le[i + 1].toInt()
            val sample = (hi shl 8) or lo
            val norm = sample / 32768.0
            sumSq += norm * norm
            i += 2
        }
        val rms = sqrt(sumSq / sampleCount)
        return (rms * 3.2).toFloat().coerceIn(0f, 1f)
    }

    private fun startTelemetryLoop(sessionId: String) {
        telemetryJob?.cancel()
        telemetryJob = scope.launch {
            var prevFrames = 0L
            var prevBytes = 0L
            while (isActive && _isStreaming.value) {
                delay(1_000L)
                val curFrames = framesSentCounter.get()
                val curBytes = bytesSentCounter.get()
                val fps = (curFrames - prevFrames).toDouble()
                val kbps = (((curBytes - prevBytes) * 8L) / 1000L).toInt()
                prevFrames = curFrames
                prevBytes = curBytes

                val st = _uiState.value
                _uiState.update { it.copy(fps = fps, bitrateKbps = kbps) }
                runCatching {
                    router.send(
                        type = MessageTypes.AV_STREAM_TELEMETRY,
                        payload = AvStreamTelemetryPayload(
                            sessionId = sessionId,
                            width = st.resolutionPreset.width,
                            height = st.resolutionPreset.height,
                            fps = fps,
                            bitrateKbps = kbps,
                            orientationDegrees = st.orientationDegrees,
                            cameraFacing = st.cameraFacing,
                            codecName = if (st.pixelFormat == "nv12") "NV12" else "H.264"
                        ),
                        serializer = AvStreamTelemetryPayload.serializer(),
                        targetDeviceId = activeRequesterId
                    )
                }
            }
        }
    }

    private fun applyRuntimeConfig(cfg: AvStreamConfigPayload) {
        cfg.micMuted?.let { muted ->
            micMuted = muted
            _uiState.update { it.copy(micMuted = muted) }
        }
        cfg.torchEnabled?.let { enabled ->
            torchEnabled = enabled
            _uiState.update { it.copy(torchEnabled = enabled) }
        }
        cfg.zoomRatio?.let { z ->
            _uiState.update { it.copy(zoomRatio = z.toFloat().coerceIn(1.0f, 8.0f)) }
        }
        cfg.exposureCompensation?.let { exp ->
            _uiState.update { it.copy(exposureCompensation = exp.coerceIn(-12, 12)) }
        }
        cfg.orientationLocked?.let { locked ->
            _uiState.update { it.copy(orientationLocked = locked) }
        }
        cfg.fps?.let { f ->
            _uiState.update { it.copy(targetFps = f.coerceIn(15, 60)) }
        }
        val nextPreset = cfg.resolutionPreset?.let { WebcamResolutionPreset.fromId(it) }
        if (nextPreset != null) {
            _uiState.update { it.copy(resolutionPreset = nextPreset, targetFps = cfg.fps ?: nextPreset.defaultFps) }
            pendingStartConfig = pendingStartConfig?.copy(
                width = nextPreset.width,
                height = nextPreset.height,
                fps = cfg.fps ?: nextPreset.defaultFps,
                bitrateKbps = nextPreset.defaultBitrateKbps
            )
        }
        if (cfg.cameraFacing != null) {
            _uiState.update { it.copy(cameraFacing = cfg.cameraFacing) }
            pendingStartConfig = pendingStartConfig?.copy(cameraFacing = cfg.cameraFacing)
        }
        cameraStreamer.reconfigure(
            cameraFacing = cfg.cameraFacing,
            preset = nextPreset,
            torch = cfg.torchEnabled,
            zoom = cfg.zoomRatio,
            explicitOrientationDeg = cfg.orientationDegrees,
            fps = cfg.fps,
            exposureCompensation = cfg.exposureCompensation,
            focusNormX = cfg.focusNormX,
            focusNormY = cfg.focusNormY,
            orientationLock = cfg.orientationLocked
        )
    }

    fun stopStreaming(notifyMac: Boolean = true) {
        val sid = activeSessionId
        val requester = activeRequesterId
        _isStreaming.value = false
        activeSessionId = null
        activeRequesterId = null

        telemetryJob?.cancel()
        telemetryJob = null
        audioCaptureJob?.cancel()
        audioCaptureJob = null
        cameraStreamer.stop()

        synchronized(writeLock) {
            runCatching { dataOut?.close() }
            runCatching { mediaSocket?.close() }
            dataOut = null
            mediaSocket = null
        }

        _uiState.update {
            it.copy(
                isStreaming = false,
                isAudioOnly = false,
                sessionId = null,
                fps = 0.0,
                bitrateKbps = 0,
                micLevel = 0f,
                aecActive = false,
                nsActive = false
            )
        }

        if (notifyMac && sid != null) {
            scope.launch {
                runCatching {
                    router.send(
                        type = MessageTypes.AV_STREAM_STOP,
                        payload = AvStreamStopPayload(sessionId = sid, reason = "Stopped on Android"),
                        serializer = AvStreamStopPayload.serializer(),
                        targetDeviceId = requester
                    )
                }
            }
        }
    }

    private fun sendPacket(packet: WebcamFramePacket) {
        synchronized(writeLock) {
            val out = dataOut ?: return
            runCatching {
                WebcamFrameCodec.writePacket(out, packet, framingVersion)
                out.flush()
            }.onFailure {
                stopStreaming(notifyMac = false)
            }
        }
    }

    private fun parseSdpEndpoint(sdp: String): Pair<String?, Int> {
        var host: String? = null
        var port = DEFAULT_AV_MEDIA_PORT
        for (line in sdp.lines()) {
            if (line.startsWith("c=IN IP4 ")) {
                host = line.removePrefix("c=IN IP4 ").trim()
            } else if (line.startsWith("m=video ")) {
                val parts = line.split(" ")
                if (parts.size >= 2) {
                    port = parts[1].toIntOrNull() ?: DEFAULT_AV_MEDIA_PORT
                }
            }
        }
        return host to port
    }

    private fun connectEncryptedAvSocket(
        factory: SSLSocketFactory,
        primaryHost: String,
        port: Int
    ): SSLSocket {
        val candidates = linkedSetOf<String>()
        if (primaryHost.isNotBlank()) candidates.add(primaryHost.trim())
        macHostProvider()?.trim()?.takeIf { it.isNotBlank() }?.let { candidates.add(it) }
        fallbackHostsProvider().forEach { h ->
            val clean = h.trim()
            if (clean.isNotBlank()) candidates.add(clean)
        }
        val ordered = candidates.sortedBy { if (it == "127.0.0.1" || it == "localhost") 1 else 0 }
        var lastError: Exception? = null
        for (candidateHost in ordered) {
            val sslSocket = (factory.createSocket() as? SSLSocket)
                ?: throw IOException("Failed to create mTLS socket for webcam stream")
            try {
                IdentityStore.configureTls13(sslSocket)
                sslSocket.tcpNoDelay = true
                sslSocket.sendBufferSize = 256 * 1024
                val timeoutMs = if (candidateHost == "127.0.0.1" || candidateHost == "localhost") 2_500 else 10_000
                sslSocket.soTimeout = 10_000
                sslSocket.connect(InetSocketAddress(candidateHost, port), timeoutMs)
                sslSocket.startHandshake()
                return sslSocket
            } catch (err: Exception) {
                lastError = err
                runCatching { sslSocket.close() }
            }
        }
        throw lastError ?: IOException("Could not establish mTLS 1.3 webcam stream to Mac on port $port")
    }

    private fun hasPermission(permission: String): Boolean =
        ContextCompat.checkSelfPermission(appContext, permission) == PackageManager.PERMISSION_GRANTED

    companion object {
        const val DEFAULT_AV_MEDIA_PORT = 47924
    }
}
