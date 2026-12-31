package com.droidlink.app.mirror

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.view.Display
import android.view.Surface
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.DroidLinkPorts
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.ui.MainActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.BufferedOutputStream
import java.io.DataOutputStream
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import javax.net.ssl.SSLSocket
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.tanh

data class MirrorStreamUiState(
    val isActive: Boolean = false,
    val width: Int = 0,
    val height: Int = 0,
    val rotationDegrees: Int = 0,
    val fps: Double = 0.0,
    val targetFps: Int = 60,
    val maxSupportedFps: Int = 60,
    val bitrateBps: Int = 8_000_000,
    val audioActive: Boolean = false,
    val targetHost: String? = null,
    val encryptedTls: Boolean = true,
    val lastError: String? = null
)

/**
 * Dedicated Android 14/15-compliant `mediaProjection` Foreground Service streaming
 * hardware-encoded H.264 video (up to 60/120 FPS, adaptive up to 24 Mbps, live rotation tracking)
 * AND optional Android 10+ internal app/media audio (`AudioPlaybackCaptureConfiguration`,
 * 48 kHz stereo 16-bit PCM with unity-gain staging & tanh soft-limiter) directly to macOS
 * over a single pinned mutual-TLS 1.3 socket (port 47925) with zero ADB required.
 */
class ScreenMirrorService : Service() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var streamJob: Job? = null
    private var audioJob: Job? = null

    private var wakeLock: PowerManager.WakeLock? = null
    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var encoder: MediaCodec? = null
    private var inputSurface: Surface? = null
    private var activeSocket: SSLSocket? = null
    private var activeDataOut: DataOutputStream? = null
    private val socketWriteLock = Any()

    @Volatile
    private var desiredMaxWidth: Int = 1080
    @Volatile
    private var desiredMaxHeight: Int = 2400
    @Volatile
    private var desiredFps: Int = 60
    @Volatile
    private var desiredBitrateBps: Int = 8_000_000
    @Volatile
    private var desiredIncludeAudio: Boolean = false
    @Volatile
    private var lastRotationDegrees: Int = 0
    @Volatile
    private var pendingEncoderReconfigure: Boolean = false
    @Volatile
    private var audioStreamingNow: Boolean = false

    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = Unit
        override fun onDisplayRemoved(displayId: Int) = Unit
        override fun onDisplayChanged(displayId: Int) {
            if (displayId == Display.DEFAULT_DISPLAY) {
                val rot = currentDisplayRotationDegrees()
                if (rot != lastRotationDegrees && mediaProjection != null) {
                    lastRotationDegrees = rot
                    pendingEncoderReconfigure = true
                }
            }
        }
    }

    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() {
            stopMirroringInternal("Screen capture stopped by system")
            stopSelf()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        val dm = getSystemService(DisplayManager::class.java)
        dm?.registerDisplayListener(displayListener, Handler(Looper.getMainLooper()))
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopMirroringInternal(null)
                stopSelf()
                return START_NOT_STICKY
            }

            ACTION_REQUEST_KEYFRAME -> {
                requestKeyFrameNow()
                return START_STICKY
            }

            ACTION_START -> {
                val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, Activity.RESULT_CANCELED)
                val resultData = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(EXTRA_RESULT_DATA)
                }
                val hosts = intent.getStringArrayListExtra(EXTRA_TARGET_HOSTS)?.toList().orEmpty()
                val port = intent.getIntExtra(EXTRA_TARGET_PORT, DroidLinkPorts.MIRROR_STREAM_PORT)
                val maxWidth = intent.getIntExtra(EXTRA_MAX_WIDTH, 1080)
                val maxHeight = intent.getIntExtra(EXTRA_MAX_HEIGHT, 2400)
                val maxDisplayFps = detectMaxDisplayRefreshRate()
                val fps = intent.getIntExtra(EXTRA_FPS, 60).coerceIn(15, maxDisplayFps.coerceAtLeast(60))
                val defaultBitrate = if (fps >= 90) 16_000_000 else 8_000_000
                val bitrate = intent.getIntExtra(EXTRA_BITRATE_BPS, defaultBitrate).coerceIn(1_500_000, 24_000_000)
                val includeAudio = intent.getBooleanExtra(EXTRA_INCLUDE_AUDIO, false)

                // CRITICAL for Android 14/15: promote foreground service with MEDIA_PROJECTION type
                // strictly BEFORE calling MediaProjectionManager.getMediaProjection().
                promoteMediaProjectionForeground(fps, includeAudio)

                if (resultCode != Activity.RESULT_OK || resultData == null || hosts.isEmpty()) {
                    _state.value = MirrorStreamUiState(
                        isActive = false,
                        maxSupportedFps = maxDisplayFps,
                        lastError = "Screen capture permission or Mac Wi-Fi host missing"
                    )
                    stopSelf()
                    return START_NOT_STICKY
                }

                startMirrorPipeline(
                    resultCode = resultCode,
                    resultData = resultData,
                    candidateHosts = hosts,
                    targetPort = port,
                    maxWidth = maxWidth,
                    maxHeight = maxHeight,
                    targetFps = fps,
                    bitrateBps = bitrate,
                    includeAudio = includeAudio
                )
            }
        }
        return START_STICKY
    }

    private fun promoteMediaProjectionForeground(fps: Int, includeAudio: Boolean) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(
            CHANNEL_ID,
            "DroidLink Screen Mirroring",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Encrypted zero-ADB screen mirroring stream to Mac"
            setShowBadge(false)
        }
        nm.createNotificationChannel(channel)

        val openIntent = PendingIntent.getActivity(
            this,
            301,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val stopIntent = PendingIntent.getService(
            this,
            302,
            Intent(this, ScreenMirrorService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

        val subtitle = buildString {
            append("Streaming ${fps} FPS H.264")
            if (includeAudio) append(" + internal audio")
            append(" over mTLS 1.3")
        }

        val notification: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle("DroidLink Zero-ADB Pro Mirror")
            .setContentText(subtitle)
            .setOngoing(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setContentIntent(openIntent)
            .addAction(android.R.drawable.ic_media_pause, "Stop Mirror", stopIntent)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun acquireWakeLock() {
        releaseWakeLock()
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "DroidLink:ScreenMirrorWakeLock").apply {
            setReferenceCounted(false)
            acquire(4L * 60L * 60L * 1000L) // 4h ceiling; always released in stopMirroringInternal
        }
    }

    private fun releaseWakeLock() {
        runCatching {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        }
        wakeLock = null
    }

    private fun startMirrorPipeline(
        resultCode: Int,
        resultData: Intent,
        candidateHosts: List<String>,
        targetPort: Int,
        maxWidth: Int,
        maxHeight: Int,
        targetFps: Int,
        bitrateBps: Int,
        includeAudio: Boolean
    ) {
        stopMirroringInternal(null)
        acquireWakeLock()

        val maxSupportedFps = detectMaxDisplayRefreshRate()
        desiredMaxWidth = maxWidth
        desiredMaxHeight = maxHeight
        desiredFps = targetFps.coerceIn(15, maxSupportedFps.coerceAtLeast(60))
        desiredBitrateBps = bitrateBps.coerceIn(1_500_000, 24_000_000)
        desiredIncludeAudio = includeAudio
        pendingEncoderReconfigure = false

        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val projection = try {
            mpm.getMediaProjection(resultCode, resultData)
        } catch (ex: Exception) {
            _state.value = MirrorStreamUiState(
                isActive = false,
                maxSupportedFps = maxSupportedFps,
                lastError = "MediaProjection start failed: ${ex.message}"
            )
            releaseWakeLock()
            stopSelf()
            return
        }
        if (projection == null) {
            _state.value = MirrorStreamUiState(
                isActive = false,
                maxSupportedFps = maxSupportedFps,
                lastError = "Screen capture permission denied"
            )
            releaseWakeLock()
            stopSelf()
            return
        }
        projection.registerCallback(projectionCallback, Handler(Looper.getMainLooper()))
        mediaProjection = projection

        val rotDegInit = currentDisplayRotationDegrees()
        lastRotationDegrees = rotDegInit
        val (initW, initH, _) = computeEncoderGeometry(desiredMaxWidth, desiredMaxHeight)
        _state.value = MirrorStreamUiState(
            isActive = false,
            width = initW,
            height = initH,
            rotationDegrees = rotDegInit,
            targetFps = desiredFps,
            maxSupportedFps = maxSupportedFps,
            bitrateBps = desiredBitrateBps,
            audioActive = false,
            targetHost = candidateHosts.firstOrNull(),
            encryptedTls = true,
            lastError = "Connecting to Mac mirror receiver…"
        )

        streamJob = scope.launch {
            var connectedHost: String? = null
            try {
                val identityStore = IdentityStore.fromAndroidKeystore(applicationContext)
                val (sslCtx, _) = identityStore.createSslContext(requireAlreadyTrusted = true)

                var socket: SSLSocket? = null
                var lastErr: Exception? = null
                for (host in candidateHosts) {
                    val timeoutMs = if (host == "127.0.0.1" && candidateHosts.size > 1) 2_500 else 10_000
                    var attempt: SSLSocket? = null
                    try {
                        attempt = (sslCtx.socketFactory.createSocket() as SSLSocket).apply {
                            IdentityStore.configureTls13(this)
                            tcpNoDelay = true
                            sendBufferSize = 1024 * 1024
                            soTimeout = 10_000
                            connect(InetSocketAddress(host, targetPort), timeoutMs)
                            startHandshake()
                        }
                        socket = attempt
                        connectedHost = host
                        break
                    } catch (ex: Exception) {
                        runCatching { attempt?.close() }
                        lastErr = ex
                    }
                }
                val tlsSocket = socket ?: throw IllegalStateException(
                    "Could not connect to Mac mirror receiver (${candidateHosts.joinToString()}): ${lastErr?.message ?: "10s timeout"}"
                )
                activeSocket = tlsSocket

                val out = DataOutputStream(BufferedOutputStream(tlsSocket.outputStream, 512 * 1024))
                activeDataOut = out

                if (desiredIncludeAudio) {
                    startInternalAudioCapture(projection, out)
                }

                var activeGeometry = configureEncoderAndDisplay(projection)
                _state.value = MirrorStreamUiState(
                    isActive = true,
                    width = activeGeometry.first,
                    height = activeGeometry.second,
                    rotationDegrees = rotDegInit,
                    targetFps = desiredFps,
                    maxSupportedFps = maxSupportedFps,
                    bitrateBps = desiredBitrateBps,
                    audioActive = audioStreamingNow,
                    targetHost = connectedHost,
                    encryptedTls = true,
                    lastError = null
                )
                val bufferInfo = MediaCodec.BufferInfo()
                var frameCount = 0
                var fpsWindowStartMs = System.currentTimeMillis()
                var lastStatusPublishMs = 0L

                while (isActive) {
                    if (pendingEncoderReconfigure) {
                        pendingEncoderReconfigure = false
                        activeGeometry = configureEncoderAndDisplay(projection)
                        frameCount = 0
                        fpsWindowStartMs = System.currentTimeMillis()
                    }
                    val codec = encoder ?: break
                    val (encW, encH) = activeGeometry

                    val outIdx = codec.dequeueOutputBuffer(bufferInfo, 16_000L)
                    if (outIdx >= 0) {
                        try {
                            val encodedBuf: ByteBuffer? = codec.getOutputBuffer(outIdx)
                            if (encodedBuf != null && bufferInfo.size > 0) {
                                encodedBuf.position(bufferInfo.offset)
                                encodedBuf.limit(bufferInfo.offset + bufferInfo.size)
                                val bytes = ByteArray(bufferInfo.size)
                                encodedBuf.get(bytes)

                                val isConfig = (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                                val isKeyFrame = (bufferInfo.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
                                val rotDeg = currentDisplayRotationDegrees()
                                val rotCode = ((rotDeg / 90) and 0x03)
                                val flagsByte = (if (isConfig) 1 else 0) or (if (isKeyFrame) 2 else 0)

                                synchronized(socketWriteLock) {
                                    // 24-byte DLM3 binary video frame header
                                    out.writeInt(FRAME_MAGIC_DLM3)
                                    out.writeShort(encW)
                                    out.writeShort(encH)
                                    out.writeByte(rotCode)
                                    out.writeByte(flagsByte)
                                    out.writeShort(desiredFps)
                                    out.writeLong(bufferInfo.presentationTimeUs)
                                    out.writeInt(bytes.size)
                                    out.write(bytes)
                                    out.flush()
                                }

                                if (!isConfig) {
                                    frameCount++
                                    val now = System.currentTimeMillis()
                                    if (now - fpsWindowStartMs >= 1000L) {
                                        val measuredFps = frameCount * 1000.0 / (now - fpsWindowStartMs).coerceAtLeast(1L)
                                        frameCount = 0
                                        fpsWindowStartMs = now
                                        if (now - lastStatusPublishMs >= 900L) {
                                            lastStatusPublishMs = now
                                            _state.value = MirrorStreamUiState(
                                                isActive = true,
                                                width = encW,
                                                height = encH,
                                                rotationDegrees = rotDeg,
                                                fps = measuredFps,
                                                targetFps = desiredFps,
                                                maxSupportedFps = maxSupportedFps,
                                                bitrateBps = desiredBitrateBps,
                                                audioActive = audioStreamingNow,
                                                targetHost = connectedHost,
                                                encryptedTls = true,
                                                lastError = null
                                            )
                                        }
                                    }
                                }
                            }
                        } finally {
                            codec.releaseOutputBuffer(outIdx, false)
                        }
                    }
                }
            } catch (ex: Exception) {
                if (isActive) {
                    _state.value = MirrorStreamUiState(
                        isActive = false,
                        maxSupportedFps = maxSupportedFps,
                        lastError = ex.message ?: "Mirror stream interrupted"
                    )
                }
            } finally {
                cleanupPipelineResources()
                stopSelf()
            }
        }
    }

    private fun configureEncoderAndDisplay(projection: MediaProjection): Pair<Int, Int> {
        releaseEncoderAndDisplayOnly()
        val (encW, encH, dpi) = computeEncoderGeometry(desiredMaxWidth, desiredMaxHeight)
        val fps = desiredFps.coerceIn(15, 120)
        val bitrate = desiredBitrateBps.coerceIn(1_500_000, 24_000_000)

        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, encW, encH).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_OPERATING_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
            }
            setInteger(MediaFormat.KEY_PRIORITY, 0)
        }

        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val surface = codec.createInputSurface()
        codec.start()

        encoder = codec
        inputSurface = surface
        virtualDisplay = projection.createVirtualDisplay(
            "DroidLinkMirror",
            encW,
            encH,
            dpi,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            surface,
            null,
            null
        )
        return encW to encH
    }

    /**
     * Captures Android internal app/media audio via `AudioPlaybackCaptureConfiguration` (API 29+)
     * at 48 kHz stereo 16-bit PCM with unity-gain staging and `tanh` soft-limiter protection,
     * framing packets as `"DLA3"` over the shared pinned mTLS 1.3 socket.
     */
    @SuppressLint("MissingPermission")
    private fun startInternalAudioCapture(projection: MediaProjection, out: DataOutputStream) {
        stopInternalAudioCapture()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            audioStreamingNow = false
            return
        }
        val hasAudioPerm = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasAudioPerm) {
            audioStreamingNow = false
            return
        }

        audioJob = scope.launch {
            var recorder: AudioRecord? = null
            try {
                val playbackConfig = AudioPlaybackCaptureConfiguration.Builder(projection)
                    .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                    .addMatchingUsage(AudioAttributes.USAGE_GAME)
                    .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                    .build()

                val audioFormat = AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(AUDIO_SAMPLE_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
                    .build()

                val minBuf = AudioRecord.getMinBufferSize(
                    AUDIO_SAMPLE_RATE,
                    AudioFormat.CHANNEL_IN_STEREO,
                    AudioFormat.ENCODING_PCM_16BIT
                ).coerceAtLeast(AUDIO_FRAME_BYTES * 2)

                recorder = AudioRecord.Builder()
                    .setAudioFormat(audioFormat)
                    .setBufferSizeInBytes(minBuf * 2)
                    .setAudioPlaybackCaptureConfig(playbackConfig)
                    .build()

                if (recorder.state != AudioRecord.STATE_INITIALIZED) {
                    audioStreamingNow = false
                    return@launch
                }

                recorder.startRecording()
                audioStreamingNow = true
                val pcmChunk = ByteArray(AUDIO_FRAME_BYTES)

                while (isActive && desiredIncludeAudio) {
                    val read = recorder.read(pcmChunk, 0, pcmChunk.size, AudioRecord.READ_BLOCKING)
                    if (read <= 0) continue

                    // Apply clean unity-gain staging + soft-limiter protection to prevent clipping
                    softLimitPcm16InPlace(pcmChunk, read, gain = 1.0f)
                    val ptsUs = System.nanoTime() / 1_000L

                    synchronized(socketWriteLock) {
                        // 24-byte DLA3 binary audio frame header
                        out.writeInt(FRAME_MAGIC_DLA3)
                        out.writeInt(AUDIO_SAMPLE_RATE)
                        out.writeShort(AUDIO_CHANNELS)
                        out.writeShort(AUDIO_FLAG_PCM16_LE)
                        out.writeLong(ptsUs)
                        out.writeInt(read)
                        out.write(pcmChunk, 0, read)
                        out.flush()
                    }
                }
            } catch (_: Exception) {
                // Gracefully degrade to video-only if audio capture is revoked by OEM/DRM
            } finally {
                audioStreamingNow = false
                runCatching { recorder?.stop() }
                runCatching { recorder?.release() }
            }
        }
    }

    private fun stopInternalAudioCapture() {
        audioJob?.cancel()
        audioJob = null
        audioStreamingNow = false
    }

    fun applyRuntimeConfig(
        fps: Int? = null,
        bitrateBps: Int? = null,
        includeAudio: Boolean? = null,
        requestKeyFrame: Boolean = false
    ) {
        val maxFps = detectMaxDisplayRefreshRate().coerceAtLeast(60)
        var needsReconfigure = false

        if (bitrateBps != null) {
            val clamped = bitrateBps.coerceIn(1_500_000, 24_000_000)
            if (clamped != desiredBitrateBps) {
                desiredBitrateBps = clamped
                runCatching {
                    val params = Bundle().apply {
                        putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, clamped)
                    }
                    encoder?.setParameters(params)
                }
            }
        }

        if (fps != null) {
            val clampedFps = fps.coerceIn(15, maxFps)
            if (clampedFps != desiredFps) {
                desiredFps = clampedFps
                if (bitrateBps == null) {
                    desiredBitrateBps = if (clampedFps >= 90) {
                        desiredBitrateBps.coerceAtLeast(16_000_000)
                    } else {
                        desiredBitrateBps.coerceAtMost(12_000_000)
                    }
                }
                needsReconfigure = true
            }
        }

        if (includeAudio != null && includeAudio != desiredIncludeAudio) {
            desiredIncludeAudio = includeAudio
            val proj = mediaProjection
            val out = activeDataOut
            if (includeAudio && proj != null && out != null) {
                startInternalAudioCapture(proj, out)
            } else {
                stopInternalAudioCapture()
            }
        }

        if (needsReconfigure) {
            pendingEncoderReconfigure = true
        } else if (requestKeyFrame) {
            requestKeyFrameNow()
        }
    }

    fun requestKeyFrameNow() {
        runCatching {
            val params = Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) }
            encoder?.setParameters(params)
        }
    }

    private fun detectMaxDisplayRefreshRate(): Int {
        val dm = getSystemService(DisplayManager::class.java)
        val display = dm?.getDisplay(Display.DEFAULT_DISPLAY)
        val rate = display?.refreshRate ?: 60f
        return when {
            rate >= 110f -> 120
            rate >= 85f -> 90
            else -> 60
        }
    }

    private fun currentDisplayRotationDegrees(): Int {
        val dm = getSystemService(DisplayManager::class.java)
        val rot = dm?.getDisplay(Display.DEFAULT_DISPLAY)?.rotation ?: Surface.ROTATION_0
        return when (rot) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
    }

    private fun computeEncoderGeometry(maxWidth: Int, maxHeight: Int): Triple<Int, Int, Int> {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val bounds = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            wm.currentWindowMetrics.bounds
        } else {
            val dm = resources.displayMetrics
            android.graphics.Rect(0, 0, dm.widthPixels, dm.heightPixels)
        }
        val rawW = bounds.width().coerceAtLeast(360)
        val rawH = bounds.height().coerceAtLeast(360)
        // Swap target bounding box automatically when the device is rotated to landscape
        val isLandscape = rawW > rawH
        val limitW = if (isLandscape) maxOf(maxWidth, maxHeight) else minOf(maxWidth, maxHeight)
        val limitH = if (isLandscape) minOf(maxWidth, maxHeight) else maxOf(maxWidth, maxHeight)

        val scale = minOf(
            limitW.toDouble() / rawW.toDouble(),
            limitH.toDouble() / rawH.toDouble(),
            1.0
        )
        // H.264 encoders require even dimensions (multiple of 16 preferred for HW alignment)
        val alignedW = (((rawW * scale).toInt() / 16) * 16).coerceAtLeast(368)
        val alignedH = (((rawH * scale).toInt() / 16) * 16).coerceAtLeast(368)
        val dpi = resources.displayMetrics.densityDpi.coerceIn(160, 560)
        return Triple(alignedW, alignedH, dpi)
    }

    private fun releaseEncoderAndDisplayOnly() {
        runCatching { virtualDisplay?.release() }
        virtualDisplay = null
        runCatching { encoder?.stop() }
        runCatching { encoder?.release() }
        encoder = null
        runCatching { inputSurface?.release() }
        inputSurface = null
    }

    private fun stopMirroringInternal(reason: String?) {
        stopInternalAudioCapture()
        streamJob?.cancel()
        streamJob = null
        cleanupPipelineResources()
        _state.value = MirrorStreamUiState(
            isActive = false,
            maxSupportedFps = detectMaxDisplayRefreshRate(),
            lastError = reason
        )
    }

    private fun cleanupPipelineResources() {
        stopInternalAudioCapture()
        activeDataOut = null
        runCatching { activeSocket?.close() }
        activeSocket = null
        releaseEncoderAndDisplayOnly()
        runCatching { mediaProjection?.unregisterCallback(projectionCallback) }
        runCatching { mediaProjection?.stop() }
        mediaProjection = null
        releaseWakeLock()
    }

    override fun onDestroy() {
        runCatching {
            val dm = getSystemService(DisplayManager::class.java)
            dm?.unregisterDisplayListener(displayListener)
        }
        stopMirroringInternal(null)
        if (activeInstance === this) activeInstance = null
        scope.cancel()
        super.onDestroy()
    }

    companion object {
        const val FRAME_MAGIC_DLM3: Int = 0x444C4D33 // "DLM3" H.264 video frame
        const val FRAME_MAGIC_DLA3: Int = 0x444C4133 // "DLA3" 48kHz stereo PCM16 internal audio frame
        const val FRAME_HEADER_BYTES: Int = 24

        const val AUDIO_SAMPLE_RATE: Int = 48_000
        const val AUDIO_CHANNELS: Int = 2
        const val AUDIO_FLAG_PCM16_LE: Int = 1
        // 10ms stereo 16-bit PCM frame at 48 kHz = 480 frames * 2 channels * 2 bytes = 1920 bytes
        const val AUDIO_FRAME_BYTES: Int = 1_920

        /** Encodes the 24-byte big-endian DLM3 video header matching macOS ZeroAdbMirrorReceiver byte-for-byte. */
        fun encodeVideoFrameHeader(
            width: Int,
            height: Int,
            rotationDegrees: Int,
            isConfig: Boolean,
            isKeyFrame: Boolean,
            targetFps: Int,
            ptsUs: Long,
            payloadLength: Int
        ): ByteArray {
            val rotCode = ((rotationDegrees / 90) and 0x03)
            val flagsByte = (if (isConfig) 1 else 0) or (if (isKeyFrame) 2 else 0)
            return ByteBuffer.allocate(FRAME_HEADER_BYTES).apply {
                putInt(FRAME_MAGIC_DLM3)
                putShort(width.toShort())
                putShort(height.toShort())
                put(rotCode.toByte())
                put(flagsByte.toByte())
                putShort(targetFps.toShort())
                putLong(ptsUs)
                putInt(payloadLength)
            }.array()
        }

        /** Encodes the 24-byte big-endian DLA3 audio header matching macOS ZeroAdbMirrorReceiver byte-for-byte. */
        fun encodeAudioFrameHeader(
            sampleRate: Int = AUDIO_SAMPLE_RATE,
            channels: Int = AUDIO_CHANNELS,
            flags: Int = AUDIO_FLAG_PCM16_LE,
            ptsUs: Long,
            payloadLength: Int
        ): ByteArray {
            return ByteBuffer.allocate(FRAME_HEADER_BYTES).apply {
                putInt(FRAME_MAGIC_DLA3)
                putInt(sampleRate)
                putShort(channels.toShort())
                putShort(flags.toShort())
                putLong(ptsUs)
                putInt(payloadLength)
            }.array()
        }

        const val ACTION_START = "com.droidlink.app.mirror.ACTION_START"
        const val ACTION_STOP = "com.droidlink.app.mirror.ACTION_STOP"
        const val ACTION_REQUEST_KEYFRAME = "com.droidlink.app.mirror.ACTION_REQUEST_KEYFRAME"

        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_RESULT_DATA = "result_data"
        const val EXTRA_TARGET_HOSTS = "target_hosts"
        const val EXTRA_TARGET_PORT = "target_port"
        const val EXTRA_MAX_WIDTH = "max_width"
        const val EXTRA_MAX_HEIGHT = "max_height"
        const val EXTRA_FPS = "fps"
        const val EXTRA_BITRATE_BPS = "bitrate_bps"
        const val EXTRA_INCLUDE_AUDIO = "include_audio"

        private const val CHANNEL_ID = "droidlink_screen_mirror_v3"
        private const val NOTIFICATION_ID = 47925

        @Volatile
        private var activeInstance: ScreenMirrorService? = null

        private val _state = MutableStateFlow(MirrorStreamUiState())
        val state: StateFlow<MirrorStreamUiState> = _state.asStateFlow()

        /**
         * Unity-gain staging + smooth hyperbolic tangent (`tanh`) soft-limiter for 16-bit LE PCM.
         * Leaves signals up to -1.4 dBFS (0.85) completely transparent (linear unity gain),
         * then smoothly compresses peaks toward 0.985 so audio never clips or aliases.
         */
        fun softLimitPcm16InPlace(pcmBytes: ByteArray, length: Int = pcmBytes.size, gain: Float = 1.0f) {
            val safeLen = (length.coerceAtMost(pcmBytes.size)) and 0x7FFFFFFE
            val knee = 0.85
            val headroom = 0.135 // 0.85 + 0.135 = 0.985 ceiling
            var i = 0
            while (i < safeLen) {
                val lo = pcmBytes[i].toInt() and 0xFF
                val hi = pcmBytes[i + 1].toInt()
                val rawSample = (hi shl 8) or lo
                val norm = (rawSample / 32768.0) * gain.toDouble()
                val absNorm = abs(norm)
                val limited = if (absNorm <= knee) {
                    norm
                } else {
                    val sign = if (norm >= 0.0) 1.0 else -1.0
                    val excess = (absNorm - knee) / headroom
                    sign * (knee + headroom * tanh(excess))
                }
                val outInt = (limited * 32767.0).roundToInt().coerceIn(-32768, 32767)
                pcmBytes[i] = (outInt and 0xFF).toByte()
                pcmBytes[i + 1] = ((outInt ushr 8) and 0xFF).toByte()
                i += 2
            }
        }

        fun startMirroring(
            context: Context,
            resultCode: Int,
            resultData: Intent,
            targetHosts: List<String>,
            port: Int = DroidLinkPorts.MIRROR_STREAM_PORT,
            maxWidth: Int = 1080,
            maxHeight: Int = 2400,
            fps: Int = 60,
            bitrateBps: Int = 8_000_000,
            includeAudio: Boolean = false
        ) {
            val intent = Intent(context.applicationContext, ScreenMirrorService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_RESULT_CODE, resultCode)
                putExtra(EXTRA_RESULT_DATA, resultData)
                putStringArrayListExtra(EXTRA_TARGET_HOSTS, ArrayList(targetHosts))
                putExtra(EXTRA_TARGET_PORT, port)
                putExtra(EXTRA_MAX_WIDTH, maxWidth)
                putExtra(EXTRA_MAX_HEIGHT, maxHeight)
                putExtra(EXTRA_FPS, fps)
                putExtra(EXTRA_BITRATE_BPS, bitrateBps)
                putExtra(EXTRA_INCLUDE_AUDIO, includeAudio)
            }
            context.applicationContext.startForegroundService(intent)
        }

        fun stopMirroring(context: Context) {
            val intent = Intent(context.applicationContext, ScreenMirrorService::class.java).apply {
                action = ACTION_STOP
            }
            runCatching { context.applicationContext.startService(intent) }
        }

        fun requestKeyFrame() {
            activeInstance?.requestKeyFrameNow()
        }

        fun updateConfig(
            fps: Int? = null,
            bitrateBps: Int? = null,
            includeAudio: Boolean? = null,
            requestKeyFrame: Boolean = false
        ) {
            activeInstance?.applyRuntimeConfig(
                fps = fps,
                bitrateBps = bitrateBps,
                includeAudio = includeAudio,
                requestKeyFrame = requestKeyFrame
            )
        }
    }
}
