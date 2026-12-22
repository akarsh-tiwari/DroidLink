package com.droidlink.app.mirror

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.PowerManager
import android.view.Display
import android.view.Surface
import android.view.WindowManager
import androidx.core.app.NotificationCompat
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

data class MirrorStreamUiState(
    val isActive: Boolean = false,
    val width: Int = 0,
    val height: Int = 0,
    val rotationDegrees: Int = 0,
    val fps: Double = 0.0,
    val targetHost: String? = null,
    val encryptedTls: Boolean = true,
    val lastError: String? = null
)

/**
 * Dedicated Android 14/15-compliant `mediaProjection` Foreground Service streaming
 * hardware-encoded H.264 video directly to macOS over mutual-TLS 1.3 (port 47925)
 * with zero ADB or Developer Options required.
 */
class ScreenMirrorService : Service() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var streamJob: Job? = null

    private var wakeLock: PowerManager.WakeLock? = null
    private var mediaProjection: MediaProjection? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var encoder: MediaCodec? = null
    private var inputSurface: Surface? = null
    private var activeSocket: SSLSocket? = null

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
                val fps = intent.getIntExtra(EXTRA_FPS, 60).coerceIn(15, 120)
                val bitrate = intent.getIntExtra(EXTRA_BITRATE_BPS, 8_000_000).coerceIn(1_500_000, 20_000_000)

                // CRITICAL for Android 14/15: promote foreground service with MEDIA_PROJECTION type
                // strictly BEFORE calling MediaProjectionManager.getMediaProjection().
                promoteMediaProjectionForeground()

                if (resultCode != Activity.RESULT_OK || resultData == null || hosts.isEmpty()) {
                    _state.value = MirrorStreamUiState(
                        isActive = false,
                        lastError = "Screen capture permission or Mac Wi-Fi host missing"
                    )
                    stopSelf()
                    return START_NOT_STICKY
                }

                startMirrorPipeline(resultCode, resultData, hosts, port, maxWidth, maxHeight, fps, bitrate)
            }
        }
        return START_STICKY
    }

    private fun promoteMediaProjectionForeground() {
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

        val notification: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle("DroidLink Zero-ADB Mirroring")
            .setContentText("Streaming hardware H.264 over mTLS 1.3 to Mac")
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
        bitrateBps: Int
    ) {
        stopMirroringInternal(null)
        acquireWakeLock()

        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val projection = try {
            mpm.getMediaProjection(resultCode, resultData)
        } catch (ex: Exception) {
            _state.value = MirrorStreamUiState(
                isActive = false,
                lastError = "MediaProjection start failed: ${ex.message}"
            )
            releaseWakeLock()
            stopSelf()
            return
        }
        if (projection == null) {
            _state.value = MirrorStreamUiState(isActive = false, lastError = "Screen capture permission denied")
            releaseWakeLock()
            stopSelf()
            return
        }
        projection.registerCallback(projectionCallback, null)
        mediaProjection = projection

        val (encW, encH, dpi) = computeEncoderGeometry(maxWidth, maxHeight)
        _state.value = MirrorStreamUiState(
            isActive = true,
            width = encW,
            height = encH,
            rotationDegrees = currentDisplayRotationDegrees(),
            targetHost = candidateHosts.firstOrNull(),
            encryptedTls = true,
            lastError = null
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
                            sendBufferSize = 512 * 1024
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

                val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, encW, encH).apply {
                    setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                    setInteger(MediaFormat.KEY_BIT_RATE, bitrateBps)
                    setInteger(MediaFormat.KEY_FRAME_RATE, targetFps)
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

                val out = DataOutputStream(BufferedOutputStream(tlsSocket.outputStream, 256 * 1024))
                val bufferInfo = MediaCodec.BufferInfo()
                var frameCount = 0
                var fpsWindowStartMs = System.currentTimeMillis()
                var lastStatusPublishMs = 0L

                while (isActive) {
                    val outIdx = codec.dequeueOutputBuffer(bufferInfo, 25_000L)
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

                                // 24-byte DLM3 binary frame header
                                out.writeInt(FRAME_MAGIC_DLM3)
                                out.writeShort(encW)
                                out.writeShort(encH)
                                out.writeByte(rotCode)
                                out.writeByte(flagsByte)
                                out.writeShort(0)
                                out.writeLong(bufferInfo.presentationTimeUs)
                                out.writeInt(bytes.size)
                                out.write(bytes)
                                out.flush()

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
                        lastError = ex.message ?: "Mirror stream interrupted"
                    )
                }
            } finally {
                cleanupPipelineResources()
                stopSelf()
            }
        }
    }

    fun requestKeyFrameNow() {
        runCatching {
            val params = Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) }
            encoder?.setParameters(params)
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
        val rawH = bounds.height().coerceAtLeast(640)
        val scale = minOf(
            maxWidth.toDouble() / rawW.toDouble(),
            maxHeight.toDouble() / rawH.toDouble(),
            1.0
        )
        // H.264 encoders require even dimensions (multiple of 16 preferred for HW alignment)
        val alignedW = (((rawW * scale).toInt() / 16) * 16).coerceAtLeast(368)
        val alignedH = (((rawH * scale).toInt() / 16) * 16).coerceAtLeast(640)
        val dpi = resources.displayMetrics.densityDpi.coerceIn(160, 560)
        return Triple(alignedW, alignedH, dpi)
    }

    private fun stopMirroringInternal(reason: String?) {
        streamJob?.cancel()
        streamJob = null
        cleanupPipelineResources()
        _state.value = MirrorStreamUiState(
            isActive = false,
            lastError = reason
        )
    }

    private fun cleanupPipelineResources() {
        runCatching { activeSocket?.close() }
        activeSocket = null
        runCatching { virtualDisplay?.release() }
        virtualDisplay = null
        runCatching { encoder?.stop() }
        runCatching { encoder?.release() }
        encoder = null
        runCatching { inputSurface?.release() }
        inputSurface = null
        runCatching { mediaProjection?.unregisterCallback(projectionCallback) }
        runCatching { mediaProjection?.stop() }
        mediaProjection = null
        releaseWakeLock()
    }

    override fun onDestroy() {
        stopMirroringInternal(null)
        if (activeInstance === this) activeInstance = null
        scope.cancel()
        super.onDestroy()
    }

    companion object {
        const val FRAME_MAGIC_DLM3: Int = 0x444C4D33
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

        private const val CHANNEL_ID = "droidlink_screen_mirror_v3"
        private const val NOTIFICATION_ID = 47925

        @Volatile
        private var activeInstance: ScreenMirrorService? = null

        private val _state = MutableStateFlow(MirrorStreamUiState())
        val state: StateFlow<MirrorStreamUiState> = _state.asStateFlow()

        fun startMirroring(
            context: Context,
            resultCode: Int,
            resultData: Intent,
            targetHosts: List<String>,
            port: Int = DroidLinkPorts.MIRROR_STREAM_PORT,
            maxWidth: Int = 1080,
            maxHeight: Int = 2400,
            fps: Int = 60,
            bitrateBps: Int = 8_000_000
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
    }
}
