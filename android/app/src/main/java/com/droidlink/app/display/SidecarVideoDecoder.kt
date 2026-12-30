package com.droidlink.app.display

import android.content.Context
import android.content.Intent
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.SystemClock
import android.view.MotionEvent
import android.view.Surface
import androidx.annotation.Keep
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.ExtDisplayConfigPayload
import com.droidlink.app.protocol.ExtDisplayStatusPayload
import com.droidlink.app.protocol.ExtDisplayTouchPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.macconnect.app.security.IdentityStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.BufferedInputStream
import java.io.DataInputStream
import java.io.EOFException
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import kotlin.math.cos
import kotlin.math.sin

/**
 * 24-byte big-endian `DLE3` Extended Display binary video frame header shared with macOS & iOS.
 */
@Keep
data class SidecarFrameHeader(
    val width: Int,
    val height: Int,
    val codec: Int,
    val flags: Int,
    val fps: Int,
    val ptsUs: Long,
    val payloadLength: Int
) {
    val isHevc: Boolean get() = codec == SidecarFrameCodec.CODEC_HEVC
    val isCodecConfig: Boolean get() = (flags and SidecarFrameCodec.FLAG_CODEC_CONFIG) != 0
    val isKeyframe: Boolean get() = (flags and SidecarFrameCodec.FLAG_KEYFRAME) != 0
}

object SidecarFrameCodec {
    const val MAGIC: Int = 0x444C4533 // "DLE3"
    const val HEADER_BYTES: Int = 24
    const val CODEC_H264: Int = 0
    const val CODEC_HEVC: Int = 1
    const val FLAG_CODEC_CONFIG: Int = 1 shl 0
    const val FLAG_KEYFRAME: Int = 1 shl 1
    const val MAX_FRAME_BYTES: Int = 8 * 1024 * 1024

    fun encode(header: SidecarFrameHeader): ByteArray {
        val buf = ByteBuffer.allocate(HEADER_BYTES).order(ByteOrder.BIG_ENDIAN)
        buf.putInt(MAGIC)
        buf.putShort(header.width.coerceIn(0, 65535).toShort())
        buf.putShort(header.height.coerceIn(0, 65535).toShort())
        buf.put(header.codec.toByte())
        buf.put(header.flags.toByte())
        buf.putShort(header.fps.coerceIn(0, 65535).toShort())
        buf.putLong(header.ptsUs)
        buf.putInt(header.payloadLength)
        return buf.array()
    }

    fun decode(bytes: ByteArray): SidecarFrameHeader? {
        if (bytes.size < HEADER_BYTES) return null
        val buf = ByteBuffer.wrap(bytes, 0, HEADER_BYTES).order(ByteOrder.BIG_ENDIAN)
        val magic = buf.int
        if (magic != MAGIC) return null
        val width = buf.short.toInt() and 0xFFFF
        val height = buf.short.toInt() and 0xFFFF
        val codec = buf.get().toInt() and 0xFF
        if (codec != CODEC_H264 && codec != CODEC_HEVC) return null
        val flags = buf.get().toInt() and 0xFF
        val fps = buf.short.toInt() and 0xFFFF
        val ptsUs = buf.long
        val payloadLength = buf.int
        if (payloadLength < 0 || payloadLength > MAX_FRAME_BYTES) return null
        return SidecarFrameHeader(
            width = width,
            height = height,
            codec = codec,
            flags = flags,
            fps = fps,
            ptsUs = ptsUs,
            payloadLength = payloadLength
        )
    }

    fun mimeTypeFor(codec: Int): String =
        if (codec == CODEC_HEVC) MediaFormat.MIMETYPE_VIDEO_HEVC else MediaFormat.MIMETYPE_VIDEO_AVC
}

/**
 * Pure multi-touch & S-Pen/stylus pressure + tilt coordinate mapper for Sidecar Display.
 */
object SidecarTouchMapper {
    fun mapSample(
        sessionId: String,
        action: String,
        pointerId: Int,
        x: Float,
        y: Float,
        surfaceWidth: Int,
        surfaceHeight: Int,
        pressure: Float = 1.0f,
        tiltRadians: Float = 0.0f,
        orientationRadians: Float = 0.0f,
        isStylus: Boolean = false
    ): ExtDisplayTouchPayload {
        val w = surfaceWidth.coerceAtLeast(1).toDouble()
        val h = surfaceHeight.coerceAtLeast(1).toDouble()
        val normX = if (x.isFinite()) (x / w).coerceIn(0.0, 1.0) else 0.5
        val normY = if (y.isFinite()) (y / h).coerceIn(0.0, 1.0) else 0.5
        val clampedPressure = if (pressure.isFinite()) pressure.toDouble().coerceIn(0.0, 1.0) else 1.0

        val clampedTilt = if (tiltRadians.isFinite()) tiltRadians.toDouble().coerceIn(0.0, Math.PI / 2.0) else 0.0
        val sinTilt = sin(clampedTilt)
        val orientation = if (orientationRadians.isFinite()) orientationRadians.toDouble() else 0.0
        val tiltX = if (isStylus) (sinTilt * sin(orientation)).coerceIn(-1.0, 1.0) else 0.0
        val tiltY = if (isStylus) (sinTilt * -cos(orientation)).coerceIn(-1.0, 1.0) else 0.0

        return ExtDisplayTouchPayload(
            sessionId = sessionId,
            action = action,
            pointerId = pointerId,
            normX = normX,
            normY = normY,
            pressure = clampedPressure,
            tiltX = tiltX,
            tiltY = tiltY,
            toolType = if (isStylus) "stylus" else "finger"
        )
    }

    fun fromMotionEvent(
        sessionId: String,
        event: MotionEvent,
        pointerIndex: Int,
        surfaceWidth: Int,
        surfaceHeight: Int
    ): ExtDisplayTouchPayload? {
        val action = when (event.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> "down"
            MotionEvent.ACTION_MOVE -> "move"
            MotionEvent.ACTION_HOVER_MOVE -> "hover"
            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP -> "up"
            MotionEvent.ACTION_CANCEL -> "cancel"
            else -> return null
        }
        val toolType = event.getToolType(pointerIndex)
        val isStylus = toolType == MotionEvent.TOOL_TYPE_STYLUS || toolType == MotionEvent.TOOL_TYPE_ERASER
        val tilt = event.getAxisValue(MotionEvent.AXIS_TILT, pointerIndex)
        val orientation = event.getAxisValue(MotionEvent.AXIS_ORIENTATION, pointerIndex)
        return mapSample(
            sessionId = sessionId,
            action = action,
            pointerId = event.getPointerId(pointerIndex),
            x = event.getX(pointerIndex),
            y = event.getY(pointerIndex),
            surfaceWidth = surfaceWidth,
            surfaceHeight = surfaceHeight,
            pressure = event.getPressure(pointerIndex),
            tiltRadians = tilt,
            orientationRadians = orientation,
            isStylus = isStylus
        )
    }
}

@Keep
data class SidecarDisplayState(
    val active: Boolean = false,
    val sessionId: String? = null,
    val width: Int = 1920,
    val height: Int = 1080,
    val targetFps: Int = 60,
    val liveFps: Double = 0.0,
    val codec: String = "hevc",
    val streamPort: Int = DroidLinkPorts.EXTENDED_DISPLAY_STREAM_PORT,
    val statusMessage: String = "Ready for Mac Extended Display",
    val errorMessage: String? = null,
    val lastStylusPressure: Float? = null
)

/**
 * Hardware `MediaCodec` H.265/HEVC (with H.264 auto-fallback) decoder receiving `DLE3` frames
 * from macOS over pinned mTLS 1.3 (`:47927`) directly onto an Android `Surface`.
 */
class SidecarVideoDecoder(
    private val socketFactoryProvider: () -> SSLSocketFactory,
    private val macHostsProvider: () -> List<String>,
    private val onStatsUpdated: (liveFps: Double, codecName: String, width: Int, height: Int) -> Unit,
    private val onError: (String) -> Unit,
    private val streamLabel: String = "Mac Sidecar",
    private val maxConnectRetries: Int = 14,
    private val initialRetryDelayMs: Long = 140L
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var readerJob: Job? = null

    @Volatile var isConnectedOrConnecting: Boolean = false
        private set

    @Volatile private var activeSocket: SSLSocket? = null
    @Volatile private var codec: MediaCodec? = null
    @Volatile private var configuredMime: String? = null
    @Volatile private var configuredWidth: Int = 0
    @Volatile private var configuredHeight: Int = 0

    fun start(surface: Surface, port: Int = DroidLinkPorts.EXTENDED_DISPLAY_STREAM_PORT) {
        stop()
        isConnectedOrConnecting = true
        readerJob = scope.launch {
            try {
                val socket = connectPinnedSocket(port)
                if (socket == null) {
                    isConnectedOrConnecting = false
                    if (isActive) {
                        onError("Unable to reach $streamLabel mTLS stream on port $port.")
                    }
                    return@launch
                }
                activeSocket = socket
                val input = DataInputStream(BufferedInputStream(socket.inputStream, 128 * 1024))
                val headerBuf = ByteArray(SidecarFrameCodec.HEADER_BYTES)
                val bufferInfo = MediaCodec.BufferInfo()
                var framesInWindow = 0
                var windowStartMs = SystemClock.elapsedRealtime()

                while (isActive) {
                    input.readFully(headerBuf)
                    val header = SidecarFrameCodec.decode(headerBuf)
                        ?: throw IllegalStateException("Corrupt DLE3 $streamLabel video header")
                    val payload = ByteArray(header.payloadLength)
                    input.readFully(payload)

                    val decoder = ensureDecoder(surface, header)
                    if (decoder != null) {
                        val inIdx = decoder.dequeueInputBuffer(10_000L)
                        if (inIdx >= 0) {
                            val inBuf = decoder.getInputBuffer(inIdx)
                            inBuf?.clear()
                            inBuf?.put(payload)
                            var flags = 0
                            if (header.isCodecConfig) flags = flags or MediaCodec.BUFFER_FLAG_CODEC_CONFIG
                            if (header.isKeyframe) flags = flags or MediaCodec.BUFFER_FLAG_KEY_FRAME
                            decoder.queueInputBuffer(inIdx, 0, payload.size, header.ptsUs, flags)
                        }

                        var outIdx = decoder.dequeueOutputBuffer(bufferInfo, 0L)
                        while (outIdx >= 0) {
                            decoder.releaseOutputBuffer(outIdx, true)
                            framesInWindow++
                            outIdx = decoder.dequeueOutputBuffer(bufferInfo, 0L)
                        }
                    }

                    val now = SystemClock.elapsedRealtime()
                    val elapsedMs = now - windowStartMs
                    if (elapsedMs >= 1000L) {
                        val measuredFps = framesInWindow * 1000.0 / elapsedMs.toDouble()
                        framesInWindow = 0
                        windowStartMs = now
                        val codecName = if (header.isHevc) "HEVC" else "H.264"
                        onStatsUpdated(measuredFps, codecName, header.width, header.height)
                    }
                }
            } catch (_: EOFException) {
                isConnectedOrConnecting = false
                onError("Mac closed $streamLabel stream.")
            } catch (t: Throwable) {
                if (isActive) {
                    isConnectedOrConnecting = false
                    onError("$streamLabel stream interrupted: ${t.message ?: "connection reset"}")
                }
            } finally {
                isConnectedOrConnecting = false
                releaseResources()
            }
        }
    }

    fun stop() {
        isConnectedOrConnecting = false
        readerJob?.cancel()
        readerJob = null
        releaseResources()
    }

    private suspend fun connectPinnedSocket(port: Int): SSLSocket? {
        val totalAttempts = maxConnectRetries.coerceAtLeast(1)
        var retryDelayMs = initialRetryDelayMs.coerceAtLeast(10L)
        for (attempt in 0 until totalAttempts) {
            if (!currentCoroutineContext().isActive) return null
            val hosts = macHostsProvider().distinct().filter { it.isNotBlank() }
            val factory = runCatching { socketFactoryProvider() }.getOrNull() ?: return null
            for (host in hosts) {
                if (!currentCoroutineContext().isActive) return null
                var candidate: SSLSocket? = null
                val socket = runCatching {
                    val ssl = factory.createSocket() as SSLSocket
                    candidate = ssl
                    IdentityStore.configureTls13(ssl)
                    ssl.tcpNoDelay = true
                    ssl.soTimeout = 10_000
                    ssl.connect(InetSocketAddress(host, port), 4_000)
                    ssl.startHandshake()
                    ssl
                }.onFailure {
                    runCatching { candidate?.close() }
                }.getOrNull()
                if (socket != null) return socket
            }
            if (attempt + 1 < totalAttempts && currentCoroutineContext().isActive) {
                delay(retryDelayMs)
                retryDelayMs = if (retryDelayMs == 140L) {
                    250L
                } else {
                    ((retryDelayMs * 18L) / 10L).coerceAtMost(400L)
                }
            }
        }
        return null
    }

    private fun ensureDecoder(surface: Surface, header: SidecarFrameHeader): MediaCodec? {
        val desiredMime = SidecarFrameCodec.mimeTypeFor(header.codec)
        if (codec != null && configuredMime == desiredMime &&
            configuredWidth == header.width && configuredHeight == header.height
        ) {
            return codec
        }
        releaseCodecOnly()

        val format = MediaFormat.createVideoFormat(
            desiredMime,
            header.width.coerceAtLeast(320),
            header.height.coerceAtLeast(240)
        ).apply {
            setInteger(MediaFormat.KEY_FRAME_RATE, header.fps.coerceIn(30, 120))
            setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
        }

        val created = runCatching {
            MediaCodec.createDecoderByType(desiredMime).apply {
                configure(format, surface, null, 0)
                start()
            }
        }.getOrNull()

        if (created != null) {
            codec = created
            configuredMime = desiredMime
            configuredWidth = header.width
            configuredHeight = header.height
        }
        return created
    }

    private fun releaseCodecOnly() {
        val existing = codec
        codec = null
        configuredMime = null
        configuredWidth = 0
        configuredHeight = 0
        if (existing != null) {
            runCatching { existing.stop() }
            runCatching { existing.release() }
        }
    }

    private fun releaseResources() {
        val sock = activeSocket
        activeSocket = null
        if (sock != null) {
            runCatching { sock.close() }
        }
        releaseCodecOnly()
    }
}

/**
 * `[FEAT-5]` Android Sidecar Display coordinator module wired into `DroidLinkV2Bridge`.
 * Handles `ext_display_config` and `ext_display_status`, launches `SidecarDisplayActivity`,
 * and forwards multi-touch + stylus/S-Pen pressure & tilt back to macOS over mTLS.
 */
class SidecarDisplayModule(
    private val context: Context,
    private val router: DroidLinkTransportRouter,
    private val socketFactoryProvider: () -> SSLSocketFactory,
    private val macHostsProvider: () -> List<String>
) : DroidLinkFeatureModule {

    override val handledTypes: Set<String> = setOf(
        MessageTypes.EXT_DISPLAY_CONFIG,
        MessageTypes.EXT_DISPLAY_STATUS
    )

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val _state = MutableStateFlow(SidecarDisplayState())
    val state: StateFlow<SidecarDisplayState> = _state.asStateFlow()

    @Volatile private var activeMacDeviceId: String? = null
    @Volatile private var activeDecoder: SidecarVideoDecoder? = null
    @Volatile private var attachedSurface: Surface? = null

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.EXT_DISPLAY_CONFIG -> {
                val cfg = runCatching {
                    ProtocolCodec.decodePayload(envelope, ExtDisplayConfigPayload.serializer())
                }.getOrNull() ?: return
                activeMacDeviceId = envelope.deviceId
                if (cfg.enabled) {
                    _state.value = SidecarDisplayState(
                        active = true,
                        sessionId = cfg.sessionId,
                        width = cfg.width,
                        height = cfg.height,
                        targetFps = cfg.fps,
                        codec = cfg.codec,
                        streamPort = cfg.streamPort,
                        statusMessage = "Connected · ${cfg.width}×${cfg.height} @ ${cfg.fps}Hz",
                        errorMessage = null
                    )
                    launchDisplayActivity()
                } else {
                    stopSession(notifyMac = false)
                }
            }

            MessageTypes.EXT_DISPLAY_STATUS -> {
                val status = runCatching {
                    ProtocolCodec.decodePayload(envelope, ExtDisplayStatusPayload.serializer())
                }.getOrNull() ?: return
                if (!status.active) {
                    _state.value = _state.value.copy(
                        active = false,
                        statusMessage = status.message ?: "Extended display stopped",
                        errorMessage = status.message
                    )
                    activeDecoder?.stop()
                    activeDecoder = null
                } else {
                    val shouldRestartDecoder = attachedSurface != null &&
                        (activeDecoder == null || activeDecoder?.isConnectedOrConnecting != true)
                    _state.value = _state.value.copy(
                        active = true,
                        width = if (status.actualWidth > 0) status.actualWidth else _state.value.width,
                        height = if (status.actualHeight > 0) status.actualHeight else _state.value.height,
                        statusMessage = status.message ?: _state.value.statusMessage,
                        errorMessage = null
                    )
                    if (shouldRestartDecoder) {
                        attachedSurface?.let { attachSurfaceAndStartDecoder(it) }
                    }
                }
            }
        }
    }

    fun attachSurfaceAndStartDecoder(surface: Surface) {
        attachedSurface = surface
        activeDecoder?.stop()
        val current = _state.value
        val decoder = SidecarVideoDecoder(
            socketFactoryProvider = socketFactoryProvider,
            macHostsProvider = macHostsProvider,
            onStatsUpdated = { fps, codecName, w, h ->
                _state.value = _state.value.copy(
                    liveFps = fps,
                    codec = codecName.lowercase(),
                    width = w,
                    height = h,
                    statusMessage = "Live · ${w}×${h} · ${fps.toInt()} FPS · $codecName",
                    errorMessage = null
                )
            },
            onError = { err ->
                activeDecoder = null
                _state.value = _state.value.copy(
                    errorMessage = err,
                    statusMessage = err
                )
            },
            streamLabel = "Mac Sidecar"
        )
        activeDecoder = decoder
        decoder.start(surface = surface, port = current.streamPort)
    }

    fun detachSurface() {
        attachedSurface = null
        activeDecoder?.stop()
        activeDecoder = null
    }

    fun sendTouchEvent(payload: ExtDisplayTouchPayload) {
        if (payload.toolType == "stylus") {
            _state.value = _state.value.copy(lastStylusPressure = payload.pressure.toFloat())
        }
        val targetId = activeMacDeviceId
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.EXT_DISPLAY_TOUCH,
                    payload = payload,
                    serializer = ExtDisplayTouchPayload.serializer(),
                    targetDeviceId = targetId
                )
            }
        }
    }

    fun requestStartFromAndroid(width: Int = 1920, height: Int = 1080, fps: Int = 60, codec: String = "hevc") {
        val sessionId = java.util.UUID.randomUUID().toString()
        _state.value = SidecarDisplayState(
            active = true,
            sessionId = sessionId,
            width = width,
            height = height,
            targetFps = fps,
            codec = codec,
            streamPort = DroidLinkPorts.EXTENDED_DISPLAY_STREAM_PORT,
            statusMessage = "Requesting Mac Extended Display…"
        )
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.EXT_DISPLAY_CONFIG,
                    payload = ExtDisplayConfigPayload(
                        sessionId = sessionId,
                        enabled = true,
                        width = width,
                        height = height,
                        fps = fps,
                        codec = codec
                    ),
                    serializer = ExtDisplayConfigPayload.serializer(),
                    targetDeviceId = activeMacDeviceId
                )
            }
        }
        launchDisplayActivity()
    }

    fun stopSession(notifyMac: Boolean = true) {
        val prev = _state.value
        activeDecoder?.stop()
        activeDecoder = null
        _state.value = prev.copy(
            active = false,
            liveFps = 0.0,
            statusMessage = "Extended display disconnected"
        )
        if (notifyMac && prev.sessionId != null) {
            val targetId = activeMacDeviceId
            scope.launch {
                runCatching {
                    router.send(
                        type = MessageTypes.EXT_DISPLAY_STATUS,
                        payload = ExtDisplayStatusPayload(
                            sessionId = prev.sessionId,
                            active = false,
                            message = "Disconnected by Android"
                        ),
                        serializer = ExtDisplayStatusPayload.serializer(),
                        targetDeviceId = targetId
                    )
                }
            }
        }
    }

    fun launchDisplayActivity() {
        val intent = Intent(context, SidecarDisplayActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        runCatching { context.startActivity(intent) }
    }
}
