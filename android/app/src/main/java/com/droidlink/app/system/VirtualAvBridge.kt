package com.droidlink.app.system

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaRecorder
import android.os.Handler
import android.os.HandlerThread
import android.view.Surface
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.AvStreamConfigPayload
import com.droidlink.app.protocol.AvStreamSdpPayload
import com.droidlink.app.protocol.AvStreamStartPayload
import com.droidlink.app.protocol.AvStreamStopPayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.BufferedOutputStream
import java.io.DataOutputStream
import java.net.InetSocketAddress
import java.net.Socket

/**
 * Android low-latency Virtual Webcam (Camera2 -> Hardware H.264 MediaCodec Surface) +
 * Virtual Microphone (AudioRecord 48kHz 16-bit PCM) LAN streamer to Mac.
 * Framing: [kind:1 (1=H264, 2=PCM16)][ptsUs:8 BE][length:4 BE][payload]
 */
class VirtualAvBridge(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val macHostProvider: () -> String?
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val cameraManager = appContext.getSystemService(Context.CAMERA_SERVICE) as CameraManager
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.AV_STREAM_START,
        MessageTypes.AV_STREAM_STOP,
        MessageTypes.AV_STREAM_OFFER,
        MessageTypes.AV_STREAM_CONFIG
    )

    private val _isStreaming = MutableStateFlow(false)
    val isStreaming: StateFlow<Boolean> = _isStreaming.asStateFlow()

    private var pendingStartConfig: AvStreamStartPayload? = null
    private var activeSessionId: String? = null
    private var mediaSocket: Socket? = null
    private var dataOut: DataOutputStream? = null
    private val writeLock = Any()

    private var videoCodec: MediaCodec? = null
    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var captureRequestBuilder: CaptureRequest.Builder? = null
    private var cameraThread: HandlerThread? = null
    private var cameraHandler: Handler? = null

    private var videoDrainJob: Job? = null
    private var audioCaptureJob: Job? = null

    @Volatile
    private var micMuted: Boolean = false

    @Volatile
    private var torchEnabled: Boolean = false

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.AV_STREAM_START -> {
                pendingStartConfig = ProtocolCodec.decodePayload(envelope, AvStreamStartPayload.serializer())
            }

            MessageTypes.AV_STREAM_OFFER -> {
                val offer = ProtocolCodec.decodePayload(envelope, AvStreamSdpPayload.serializer())
                val cfg = pendingStartConfig ?: AvStreamStartPayload(
                    sessionId = offer.sessionId,
                    video = true,
                    audio = true,
                    cameraFacing = "back",
                    width = 1280,
                    height = 720,
                    fps = 30,
                    bitrateKbps = 4000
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
        }
    }

    private fun startStreaming(
        config: AvStreamStartPayload,
        host: String,
        port: Int,
        requesterDeviceId: String
    ) {
        stopStreaming(notifyMac = false)
        activeSessionId = config.sessionId

        scope.launch {
            runCatching {
                val socket = Socket()
                socket.tcpNoDelay = true
                socket.connect(InetSocketAddress(host, port), 4_000)
                mediaSocket = socket
                dataOut = DataOutputStream(BufferedOutputStream(socket.getOutputStream(), 65_536))
                _isStreaming.value = true

                if (config.video && hasPermission(Manifest.permission.CAMERA)) {
                    startHardwareH264Camera(config)
                }
                if (config.audio && hasPermission(Manifest.permission.RECORD_AUDIO)) {
                    startPcmAudioCapture()
                }

                router.send(
                    type = MessageTypes.AV_STREAM_ANSWER,
                    payload = AvStreamSdpPayload(sessionId = config.sessionId, sdp = "a=ready"),
                    serializer = AvStreamSdpPayload.serializer(),
                    targetDeviceId = requesterDeviceId
                )
            }.onFailure {
                stopStreaming(notifyMac = true)
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun startHardwareH264Camera(config: AvStreamStartPayload) {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, config.width, config.height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, config.bitrateKbps * 1000)
            setInteger(MediaFormat.KEY_FRAME_RATE, config.fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            setInteger(MediaFormat.KEY_LATENCY, 0)
        }

        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val inputSurface: Surface = codec.createInputSurface()
        codec.start()
        videoCodec = codec

        val thread = HandlerThread("DroidLinkAvCamera").apply { start() }
        cameraThread = thread
        cameraHandler = Handler(thread.looper)

        val camId = selectCameraId(config.cameraFacing) ?: return
        cameraManager.openCamera(camId, object : CameraDevice.StateCallback() {
            override fun onOpened(camera: CameraDevice) {
                cameraDevice = camera
                val builder = camera.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                    addTarget(inputSurface)
                    set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
                    if (torchEnabled) {
                        set(CaptureRequest.FLASH_MODE, CaptureRequest.FLASH_MODE_TORCH)
                    }
                }
                captureRequestBuilder = builder

                @Suppress("DEPRECATION")
                camera.createCaptureSession(
                    listOf(inputSurface),
                    object : CameraCaptureSession.StateCallback() {
                        override fun onConfigured(session: CameraCaptureSession) {
                            captureSession = session
                            runCatching { session.setRepeatingRequest(builder.build(), null, cameraHandler) }
                        }

                        override fun onConfigureFailed(session: CameraCaptureSession) {
                            stopStreaming(notifyMac = true)
                        }
                    },
                    cameraHandler
                )
            }

            override fun onDisconnected(camera: CameraDevice) {
                stopStreaming(notifyMac = true)
            }

            override fun onError(camera: CameraDevice, error: Int) {
                stopStreaming(notifyMac = true)
            }
        }, cameraHandler)

        videoDrainJob = scope.launch {
            val info = MediaCodec.BufferInfo()
            while (isActive && _isStreaming.value) {
                val idx = runCatching { codec.dequeueOutputBuffer(info, 10_000) }.getOrDefault(-1)
                if (idx >= 0) {
                    val outBuf = codec.getOutputBuffer(idx)
                    if (outBuf != null && info.size > 0) {
                        val bytes = ByteArray(info.size)
                        outBuf.position(info.offset)
                        outBuf.limit(info.offset + info.size)
                        outBuf.get(bytes)
                        sendPacket(kind = 1, ptsUs = info.presentationTimeUs, payload = bytes)
                    }
                    codec.releaseOutputBuffer(idx, false)
                }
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

        audioCaptureJob = scope.launch {
            val pcmBuf = ByteArray(1920) // 20ms @ 48kHz 16-bit mono
            runCatching {
                recorder.startRecording()
                while (isActive && _isStreaming.value) {
                    val n = recorder.read(pcmBuf, 0, pcmBuf.size)
                    if (n > 0) {
                        val outBytes = if (micMuted) ByteArray(n) else pcmBuf.copyOf(n)
                        sendPacket(kind = 2, ptsUs = System.nanoTime() / 1000L, payload = outBytes)
                    }
                }
            }
            runCatching {
                recorder.stop()
                recorder.release()
            }
        }
    }

    private fun applyRuntimeConfig(cfg: AvStreamConfigPayload) {
        cfg.micMuted?.let { micMuted = it }
        cfg.torchEnabled?.let { enabled ->
            torchEnabled = enabled
            captureRequestBuilder?.let { builder ->
                builder.set(
                    CaptureRequest.FLASH_MODE,
                    if (enabled) CaptureRequest.FLASH_MODE_TORCH else CaptureRequest.FLASH_MODE_OFF
                )
                runCatching { captureSession?.setRepeatingRequest(builder.build(), null, cameraHandler) }
            }
        }
        if (cfg.cameraFacing != null && pendingStartConfig != null && cfg.cameraFacing != pendingStartConfig!!.cameraFacing) {
            val updated = pendingStartConfig!!.copy(cameraFacing = cfg.cameraFacing)
            pendingStartConfig = updated
            // Re-open camera with requested facing on live stream
            releaseCameraOnly()
            if (_isStreaming.value && hasPermission(Manifest.permission.CAMERA)) {
                startHardwareH264Camera(updated)
            }
        }
    }

    fun stopStreaming(notifyMac: Boolean = true) {
        val sid = activeSessionId
        _isStreaming.value = false
        activeSessionId = null

        videoDrainJob?.cancel()
        videoDrainJob = null
        audioCaptureJob?.cancel()
        audioCaptureJob = null

        releaseCameraOnly()

        synchronized(writeLock) {
            runCatching { dataOut?.close() }
            runCatching { mediaSocket?.close() }
            dataOut = null
            mediaSocket = null
        }

        if (notifyMac && sid != null) {
            scope.launch {
                router.send(
                    type = MessageTypes.AV_STREAM_STOP,
                    payload = AvStreamStopPayload(sessionId = sid, reason = "Stopped on Android"),
                    serializer = AvStreamStopPayload.serializer()
                )
            }
        }
    }

    private fun releaseCameraOnly() {
        runCatching { captureSession?.close() }
        captureSession = null
        runCatching { cameraDevice?.close() }
        cameraDevice = null
        runCatching {
            videoCodec?.stop()
            videoCodec?.release()
        }
        videoCodec = null
        cameraThread?.quitSafely()
        cameraThread = null
        cameraHandler = null
    }

    private fun sendPacket(kind: Byte, ptsUs: Long, payload: ByteArray) {
        synchronized(writeLock) {
            val out = dataOut ?: return
            runCatching {
                out.writeByte(kind.toInt())
                out.writeLong(ptsUs)
                out.writeInt(payload.size)
                out.write(payload)
                out.flush()
            }.onFailure {
                stopStreaming(notifyMac = false)
            }
        }
    }

    private fun selectCameraId(facing: String): String? {
        val desired = if (facing == "front") {
            CameraCharacteristics.LENS_FACING_FRONT
        } else {
            CameraCharacteristics.LENS_FACING_BACK
        }
        return runCatching {
            cameraManager.cameraIdList.firstOrNull { id ->
                cameraManager.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING) == desired
            } ?: cameraManager.cameraIdList.firstOrNull()
        }.getOrNull()
    }

    private fun parseSdpEndpoint(sdp: String): Pair<String?, Int> {
        var host: String? = null
        var port = 47924
        for (line in sdp.lines()) {
            if (line.startsWith("c=IN IP4 ")) {
                host = line.removePrefix("c=IN IP4 ").trim()
            } else if (line.startsWith("m=video ")) {
                val parts = line.split(" ")
                if (parts.size >= 2) {
                    port = parts[1].toIntOrNull() ?: 47924
                }
            }
        }
        return host to port
    }

    private fun hasPermission(permission: String): Boolean =
        ContextCompat.checkSelfPermission(appContext, permission) == PackageManager.PERMISSION_GRANTED
}
