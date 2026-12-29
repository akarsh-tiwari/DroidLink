package com.droidlink.app.system

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Handler
import android.os.Looper
import android.util.Size
import android.view.OrientationEventListener
import android.view.Surface
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.SurfaceOrientedMeteringPointFactory
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

enum class WebcamResolutionPreset(
    val id: String,
    val width: Int,
    val height: Int,
    val defaultBitrateKbps: Int,
    val defaultFps: Int = 30
) {
    HD_720P("720p", 1280, 720, 3_500, 30),
    FHD_1080P("1080p", 1920, 1080, 6_500, 30),
    FHD_1080P_60("1080p60", 1920, 1080, 9_500, 60);

    companion object {
        fun fromId(id: String?): WebcamResolutionPreset = when (id?.lowercase()) {
            "1080p60", "fhd60" -> FHD_1080P_60
            "1080p", "fhd" -> FHD_1080P
            else -> HD_720P
        }

        fun fromDimensions(width: Int, height: Int, fps: Int = 30): WebcamResolutionPreset = when {
            (width >= 1920 || height >= 1080) && fps >= 50 -> FHD_1080P_60
            width >= 1920 || height >= 1080 -> FHD_1080P
            else -> HD_720P
        }
    }
}

data class WebcamFramePacket(
    val kind: Byte,
    val flags: Int,
    val orientationDegrees: Int,
    val ptsUs: Long,
    val payload: ByteArray
) {
    val isKeyframe: Boolean get() = (flags and WebcamFrameCodec.FLAG_KEYFRAME) != 0
    val isCodecConfig: Boolean get() = (flags and WebcamFrameCodec.FLAG_CODEC_CONFIG) != 0
    val isMirrored: Boolean get() = (flags and WebcamFrameCodec.FLAG_FRONT_MIRROR) != 0
}

/**
 * Binary framing codec for low-latency DroidLink Virtual Webcam & Mic streams.
 *
 * V2 header (17 bytes):
 *   [magic:1 (0xD2)][kind:1 (1=H264, 2=PCM16, 3=NV12)][flags:1][orientationDeg:2 BE][ptsUs:8 BE][length:4 BE][payload]
 * V1 header (13 bytes, backwards-compatible):
 *   [kind:1][ptsUs:8 BE][length:4 BE][payload]
 */
object WebcamFrameCodec {
    const val V2_MAGIC: Byte = 0xD2.toByte()
    const val KIND_H264: Byte = 1
    const val KIND_PCM16: Byte = 2
    const val KIND_NV12: Byte = 3

    const val FLAG_KEYFRAME: Int = 1 shl 0
    const val FLAG_CODEC_CONFIG: Int = 1 shl 1
    const val FLAG_FRONT_MIRROR: Int = 1 shl 2

    const val MAX_PACKET_BYTES: Int = 8 * 1024 * 1024

    fun quantizeOrientation(degrees: Int): Int {
        if (degrees == OrientationEventListener.ORIENTATION_UNKNOWN) return 0
        val normalized = ((degrees % 360) + 360) % 360
        return when {
            normalized < 45 || normalized >= 315 -> 0
            normalized < 135 -> 90
            normalized < 225 -> 180
            else -> 270
        }
    }

    fun writePacket(out: DataOutputStream, packet: WebcamFramePacket, framingVersion: Int = 2) {
        if (framingVersion >= 2) {
            out.writeByte(V2_MAGIC.toInt())
            out.writeByte(packet.kind.toInt())
            out.writeByte(packet.flags and 0xFF)
            out.writeShort(packet.orientationDegrees and 0xFFFF)
            out.writeLong(packet.ptsUs)
            out.writeInt(packet.payload.size)
            out.write(packet.payload)
        } else {
            out.writeByte(packet.kind.toInt())
            out.writeLong(packet.ptsUs)
            out.writeInt(packet.payload.size)
            out.write(packet.payload)
        }
    }

    fun encodePacketBytes(packet: WebcamFramePacket, framingVersion: Int = 2): ByteArray {
        val baos = ByteArrayOutputStream(packet.payload.size + 17)
        DataOutputStream(baos).use { writePacket(it, packet, framingVersion) }
        return baos.toByteArray()
    }

    fun readPacket(input: DataInputStream): WebcamFramePacket {
        val firstByte = input.readByte()
        return if (firstByte == V2_MAGIC) {
            val kind = input.readByte()
            val flags = input.readUnsignedByte()
            val orientationDeg = input.readUnsignedShort()
            val ptsUs = input.readLong()
            val len = input.readInt()
            require(len in 0..MAX_PACKET_BYTES) { "Invalid v2 webcam packet length: $len" }
            val payload = ByteArray(len)
            input.readFully(payload)
            WebcamFramePacket(kind, flags, orientationDeg, ptsUs, payload)
        } else {
            val ptsUs = input.readLong()
            val len = input.readInt()
            require(len in 0..MAX_PACKET_BYTES) { "Invalid v1 webcam packet length: $len" }
            val payload = ByteArray(len)
            input.readFully(payload)
            WebcamFramePacket(firstByte, 0, 0, ptsUs, payload)
        }
    }

    /**
     * Converts Android YUV_420_888 planes into tightly packed NV12 (Y plane followed by interleaved UV plane).
     */
    fun convertYuv420888ToNv12(
        yBytes: ByteArray,
        uBytes: ByteArray,
        vBytes: ByteArray,
        width: Int,
        height: Int,
        yRowStride: Int,
        uvRowStride: Int,
        uvPixelStride: Int
    ): ByteArray {
        val ySize = width * height
        val nv12 = ByteArray(ySize + (ySize / 2))

        // Copy Y plane
        var dstPos = 0
        for (row in 0 until height) {
            val srcOffset = row * yRowStride
            System.arraycopy(yBytes, srcOffset, nv12, dstPos, width)
            dstPos += width
        }

        // Interleave U and V into NV12 UV plane (U0, V0, U1, V1, ...)
        val chromaHeight = height / 2
        val chromaWidth = width / 2
        for (row in 0 until chromaHeight) {
            val rowOffset = row * uvRowStride
            for (col in 0 until chromaWidth) {
                val idx = rowOffset + col * uvPixelStride
                nv12[dstPos++] = uBytes[idx]
                nv12[dstPos++] = vBytes[idx]
            }
        }
        return nv12
    }
}

/**
 * Headless LifecycleOwner that lets CameraX run reliably inside a foreground Service or background bridge.
 */
private class HeadlessCameraLifecycleOwner : LifecycleOwner {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val registry = LifecycleRegistry(this)

    override val lifecycle: Lifecycle
        get() = registry

    fun moveToResumed() {
        runOnMain {
            if (registry.currentState == Lifecycle.State.DESTROYED) return@runOnMain
            registry.currentState = Lifecycle.State.CREATED
            registry.currentState = Lifecycle.State.STARTED
            registry.currentState = Lifecycle.State.RESUMED
        }
    }

    fun moveToStopped() {
        runOnMain {
            if (registry.currentState.isAtLeast(Lifecycle.State.STARTED)) {
                registry.currentState = Lifecycle.State.CREATED
            }
        }
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }
}

/**
 * CameraX + Hardware MediaCodec H.264 / NV12 low-latency video streamer.
 * Supports front/back camera switching, 720p/1080p presets, torch, zoom, and live orientation sync.
 */
class CameraXWebcamStreamer(
    private val context: Context,
    private val onEncodedPacket: (WebcamFramePacket) -> Unit,
    private val onOrientationChanged: (Int) -> Unit,
    private val onError: (Throwable) -> Unit
) {
    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lifecycleOwner = HeadlessCameraLifecycleOwner()

    private val running = AtomicBoolean(false)
    private val currentOrientationDeg = AtomicInteger(0)

    @Volatile private var currentFacing: String = "back"
    @Volatile private var currentLensWire: String = "wide"
    @Volatile private var currentPreset: WebcamResolutionPreset = WebcamResolutionPreset.HD_720P
    @Volatile private var currentFps: Int = 30
    @Volatile private var currentBitrateKbps: Int = WebcamResolutionPreset.HD_720P.defaultBitrateKbps
    @Volatile private var currentPixelFormat: String = "h264"
    @Volatile private var torchEnabled: Boolean = false
    @Volatile private var zoomRatio: Float = 1.0f
    @Volatile private var backgroundBlurEnabled: Boolean = false
    @Volatile private var exposureIndex: Int = 0
    @Volatile private var orientationLocked: Boolean = false

    data class LiveControlSnapshot(
        val activeLensWire: String,
        val supportedLensWires: List<String>,
        val zoomRatio: Float,
        val minZoomRatio: Float,
        val maxZoomRatio: Float,
        val torchEnabled: Boolean,
        val backgroundBlurEnabled: Boolean
    )

    private var cameraProvider: ProcessCameraProvider? = null
    private var boundCamera: Camera? = null
    private var mediaCodec: MediaCodec? = null
    private var codecInputSurface: Surface? = null
    private var drainJob: Job? = null
    private var analysisExecutor: ExecutorService? = null
    private var orientationListener: OrientationEventListener? = null

    val orientationDegrees: Int get() = currentOrientationDeg.get()
    val isRunning: Boolean get() = running.get()

    @SuppressLint("MissingPermission")
    fun start(
        cameraFacing: String,
        preset: WebcamResolutionPreset,
        fps: Int = 30,
        bitrateKbps: Int = preset.defaultBitrateKbps,
        pixelFormat: String = "h264",
        initialTorch: Boolean = false
    ) {
        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            onError(SecurityException("CAMERA permission not granted"))
            return
        }
        currentFacing = if (cameraFacing.equals("front", ignoreCase = true)) "front" else "back"
        currentPreset = preset
        currentFps = fps.coerceIn(15, 60)
        currentBitrateKbps = bitrateKbps.coerceIn(1_000, 12_000)
        currentPixelFormat = if (pixelFormat.equals("nv12", ignoreCase = true)) "nv12" else "h264"
        torchEnabled = initialTorch

        stopInternal()
        running.set(true)
        startOrientationTracking()
        bindCameraPipeline()
    }

    fun reconfigure(
        cameraFacing: String? = null,
        preset: WebcamResolutionPreset? = null,
        torch: Boolean? = null,
        zoom: Double? = null,
        explicitOrientationDeg: Int? = null,
        fps: Int? = null,
        exposureCompensation: Int? = null,
        focusNormX: Double? = null,
        focusNormY: Double? = null,
        orientationLock: Boolean? = null
    ) {
        var needsRebind = false
        if (cameraFacing != null) {
            val normalized = if (cameraFacing.equals("front", ignoreCase = true)) "front" else "back"
            if (normalized != currentFacing) {
                currentFacing = normalized
                needsRebind = true
            }
        }
        if (preset != null && preset != currentPreset) {
            currentPreset = preset
            currentBitrateKbps = preset.defaultBitrateKbps
            currentFps = preset.defaultFps
            needsRebind = true
        }
        if (fps != null) {
            val clampedFps = fps.coerceIn(15, 60)
            if (clampedFps != currentFps) {
                currentFps = clampedFps
                needsRebind = true
            }
        }
        if (orientationLock != null) {
            orientationLocked = orientationLock
        }
        if (explicitOrientationDeg != null) {
            val q = WebcamFrameCodec.quantizeOrientation(explicitOrientationDeg)
            if (currentOrientationDeg.getAndSet(q) != q) {
                onOrientationChanged(q)
            }
        }
        if (torch != null) {
            torchEnabled = torch
            boundCamera?.cameraControl?.enableTorch(torch && currentFacing == "back")
        }
        if (zoom != null) {
            zoomRatio = zoom.toFloat().coerceIn(1.0f, 8.0f)
            boundCamera?.cameraControl?.setZoomRatio(zoomRatio)
        }
        if (exposureCompensation != null) {
            exposureIndex = exposureCompensation
            applyExposureLocked()
        }
        if (focusNormX != null && focusNormY != null) {
            triggerAutoFocus(focusNormX.toFloat(), focusNormY.toFloat())
        }
        if (needsRebind && running.get()) {
            bindCameraPipeline()
        }
    }

    /**
     * `[FEAT-20]` Returns live lens capabilities, zoom bounds, torch, and blur state.
     */
    fun getLiveControlSnapshot(): LiveControlSnapshot {
        val zoomState = runCatching { boundCamera?.cameraInfo?.zoomState?.value }.getOrNull()
        val hwMin = zoomState?.minZoomRatio ?: 1.0f
        val hwMax = (zoomState?.maxZoomRatio ?: 4.0f).coerceIn(1.0f, 4.0f)
        val lenses = buildList {
            add("wide")
            if (hwMin < 0.85f || currentLensWire == "ultrawide") {
                add("ultrawide")
            }
            add("front")
        }
        return LiveControlSnapshot(
            activeLensWire = currentLensWire,
            supportedLensWires = lenses,
            zoomRatio = zoomRatio.coerceIn(1.0f, hwMax),
            minZoomRatio = 1.0f,
            maxZoomRatio = hwMax,
            torchEnabled = torchEnabled && currentFacing != "front",
            backgroundBlurEnabled = backgroundBlurEnabled
        )
    }

    /**
     * `[FEAT-20]` Applies Mac-side live webcam controls (Wide/Ultrawide/Front, clamped 1.0x–4.0x zoom,
     * rear-only torch, and lightweight software background blur) without dropping the active mTLS stream.
     */
    fun applyLiveWebcamControl(
        lensWire: String? = null,
        zoomRatio: Float? = null,
        torchEnabled: Boolean? = null,
        backgroundBlurEnabled: Boolean? = null
    ): LiveControlSnapshot {
        var needsRebind = false
        val zoomState = runCatching { boundCamera?.cameraInfo?.zoomState?.value }.getOrNull()
        val hwMin = zoomState?.minZoomRatio ?: 1.0f
        val hwMax = (zoomState?.maxZoomRatio ?: 4.0f).coerceIn(1.0f, 4.0f)

        if (lensWire != null) {
            val normalizedLens = when (lensWire.lowercase()) {
                "ultrawide", "ultra_wide", "ultra-wide" -> "ultrawide"
                "front" -> "front"
                else -> "wide"
            }
            val nextFacing = if (normalizedLens == "front") "front" else "back"
            if (nextFacing != currentFacing) {
                currentFacing = nextFacing
                needsRebind = true
            }
            currentLensWire = normalizedLens
            if (normalizedLens == "front") {
                this.torchEnabled = false
                boundCamera?.cameraControl?.enableTorch(false)
            } else if (normalizedLens == "ultrawide" && !needsRebind && hwMin < 0.85f) {
                // Seamless logical ultrawide switch via CameraX fused lens zoom without dropping stream.
                runCatching { boundCamera?.cameraControl?.setZoomRatio(hwMin) }
            } else if (normalizedLens == "wide" && !needsRebind && zoomRatio == null) {
                this.zoomRatio = 1.0f
                runCatching { boundCamera?.cameraControl?.setZoomRatio(1.0f) }
            }
        }

        if (zoomRatio != null) {
            val clamped = zoomRatio.coerceIn(1.0f, hwMax)
            this.zoomRatio = clamped
            if (currentLensWire != "ultrawide" || clamped > 1.0f) {
                runCatching { boundCamera?.cameraControl?.setZoomRatio(clamped) }
            }
        }

        if (torchEnabled != null) {
            val effectiveTorch = torchEnabled && currentFacing != "front"
            this.torchEnabled = effectiveTorch
            runCatching { boundCamera?.cameraControl?.enableTorch(effectiveTorch) }
        }

        if (backgroundBlurEnabled != null) {
            this.backgroundBlurEnabled = backgroundBlurEnabled
        }

        if (needsRebind && running.get()) {
            bindCameraPipeline()
        }
        return getLiveControlSnapshot()
    }

    private fun applyExposureLocked() {
        val cam = boundCamera ?: return
        runCatching {
            val range = cam.cameraInfo.exposureState.exposureCompensationRange
            val clamped = exposureIndex.coerceIn(range.lower, range.upper)
            cam.cameraControl.setExposureCompensationIndex(clamped)
        }
    }

    private fun triggerAutoFocus(normX: Float, normY: Float) {
        val cam = boundCamera ?: return
        runCatching {
            val factory = SurfaceOrientedMeteringPointFactory(1.0f, 1.0f)
            val point = factory.createPoint(normX.coerceIn(0f, 1f), normY.coerceIn(0f, 1f))
            val action = FocusMeteringAction.Builder(point, FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE)
                .setAutoCancelDuration(4, java.util.concurrent.TimeUnit.SECONDS)
                .build()
            cam.cameraControl.startFocusAndMetering(action)
        }
    }

    fun stop() {
        running.set(false)
        stopOrientationTracking()
        stopInternal()
    }

    private fun startOrientationTracking() {
        mainHandler.post {
            orientationListener?.disable()
            val listener = object : OrientationEventListener(appContext) {
                override fun onOrientationChanged(orientation: Int) {
                    if (orientation == ORIENTATION_UNKNOWN || orientationLocked) return
                    val quantized = WebcamFrameCodec.quantizeOrientation(orientation)
                    if (currentOrientationDeg.getAndSet(quantized) != quantized) {
                        onOrientationChanged(quantized)
                    }
                }
            }
            if (listener.canDetectOrientation()) {
                listener.enable()
                orientationListener = listener
            }
        }
    }

    private fun stopOrientationTracking() {
        mainHandler.post {
            runCatching { orientationListener?.disable() }
            orientationListener = null
        }
    }

    private fun bindCameraPipeline() {
        val future = ProcessCameraProvider.getInstance(appContext)
        future.addListener({
            if (!running.get()) return@addListener
            runCatching {
                val provider = future.get()
                cameraProvider = provider
                releaseCodecOnly()
                provider.unbindAll()
                lifecycleOwner.moveToResumed()

                val selector = if (currentFacing == "front") {
                    CameraSelector.DEFAULT_FRONT_CAMERA
                } else {
                    CameraSelector.DEFAULT_BACK_CAMERA
                }
                val targetSize = Size(currentPreset.width, currentPreset.height)
                val resolutionSelector = ResolutionSelector.Builder()
                    .setResolutionStrategy(
                        ResolutionStrategy(targetSize, ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER)
                    )
                    .build()

                if (currentPixelFormat == "nv12") {
                    bindNv12ImageAnalysis(provider, selector, resolutionSelector)
                } else {
                    bindHardwareH264Preview(provider, selector, resolutionSelector)
                }
            }.onFailure { err ->
                onError(err)
            }
        }, ContextCompat.getMainExecutor(appContext))
    }

    private fun bindHardwareH264Preview(
        provider: ProcessCameraProvider,
        selector: CameraSelector,
        resolutionSelector: ResolutionSelector
    ) {
        val format = MediaFormat.createVideoFormat(
            MediaFormat.MIMETYPE_VIDEO_AVC,
            currentPreset.width,
            currentPreset.height
        ).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, currentBitrateKbps * 1000)
            setInteger(MediaFormat.KEY_FRAME_RATE, currentFps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            setInteger(MediaFormat.KEY_LATENCY, 0)
            setInteger(MediaFormat.KEY_PRIORITY, 0)
        }

        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val surface = codec.createInputSurface()
        codec.start()
        mediaCodec = codec
        codecInputSurface = surface

        val surfaceExecutor = Executors.newSingleThreadExecutor { r ->
            Thread(r, "droidlink-camx-surface").apply { isDaemon = true }
        }
        analysisExecutor = surfaceExecutor

        val preview = Preview.Builder()
            .setResolutionSelector(resolutionSelector)
            .build()
        preview.setSurfaceProvider(surfaceExecutor) { request ->
            if (!running.get() || !surface.isValid) {
                request.willNotProvideSurface()
                return@setSurfaceProvider
            }
            request.provideSurface(surface, surfaceExecutor) {
                // Surface released by CameraX on unbind; actual Surface release happens in releaseCodecOnly.
            }
        }

        val camera = provider.bindToLifecycle(lifecycleOwner, selector, preview)
        boundCamera = camera
        camera.cameraControl.enableTorch(torchEnabled && currentFacing == "back")
        if (zoomRatio > 1.0f) {
            camera.cameraControl.setZoomRatio(zoomRatio)
        }

        drainJob = scope.launch {
            val info = MediaCodec.BufferInfo()
            while (isActive && running.get()) {
                val idx = runCatching { codec.dequeueOutputBuffer(info, 10_000) }.getOrDefault(-1)
                if (idx >= 0) {
                    val outBuf = codec.getOutputBuffer(idx)
                    if (outBuf != null && info.size > 0) {
                        val bytes = ByteArray(info.size)
                        outBuf.position(info.offset)
                        outBuf.limit(info.offset + info.size)
                        outBuf.get(bytes)

                        var flags = 0
                        if ((info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0) {
                            flags = flags or WebcamFrameCodec.FLAG_KEYFRAME
                        }
                        if ((info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) {
                            flags = flags or WebcamFrameCodec.FLAG_CODEC_CONFIG
                        }
                        if (currentFacing == "front") {
                            flags = flags or WebcamFrameCodec.FLAG_FRONT_MIRROR
                        }

                        onEncodedPacket(
                            WebcamFramePacket(
                                kind = WebcamFrameCodec.KIND_H264,
                                flags = flags,
                                orientationDegrees = currentOrientationDeg.get(),
                                ptsUs = info.presentationTimeUs,
                                payload = bytes
                            )
                        )
                    }
                    runCatching { codec.releaseOutputBuffer(idx, false) }
                }
            }
        }
    }

    private fun bindNv12ImageAnalysis(
        provider: ProcessCameraProvider,
        selector: CameraSelector,
        resolutionSelector: ResolutionSelector
    ) {
        val executor = Executors.newSingleThreadExecutor { r ->
            Thread(r, "droidlink-camx-nv12").apply { isDaemon = true }
        }
        analysisExecutor = executor

        val analysis = ImageAnalysis.Builder()
            .setResolutionSelector(resolutionSelector)
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_YUV_420_888)
            .build()

        analysis.setAnalyzer(executor) { imageProxy ->
            try {
                if (!running.get()) return@setAnalyzer
                val nv12 = extractNv12Bytes(imageProxy)
                if (backgroundBlurEnabled) {
                    applyLightweightBackgroundBlurYPlane(nv12, imageProxy.width, imageProxy.height)
                }
                val flags = if (currentFacing == "front") WebcamFrameCodec.FLAG_FRONT_MIRROR else 0
                onEncodedPacket(
                    WebcamFramePacket(
                        kind = WebcamFrameCodec.KIND_NV12,
                        flags = flags,
                        orientationDegrees = currentOrientationDeg.get(),
                        ptsUs = imageProxy.imageInfo.timestamp / 1000L,
                        payload = nv12
                    )
                )
            } catch (t: Throwable) {
                onError(t)
            } finally {
                imageProxy.close()
            }
        }

        val camera = provider.bindToLifecycle(lifecycleOwner, selector, analysis)
        boundCamera = camera
        camera.cameraControl.enableTorch(torchEnabled && currentFacing == "back")
    }

    private fun extractNv12Bytes(imageProxy: ImageProxy): ByteArray {
        val yPlane = imageProxy.planes[0]
        val uPlane = imageProxy.planes[1]
        val vPlane = imageProxy.planes[2]

        fun ByteBuffer.toByteArrayCopy(): ByteArray {
            val dup = duplicate()
            dup.rewind()
            val out = ByteArray(dup.remaining())
            dup.get(out)
            return out
        }

        return WebcamFrameCodec.convertYuv420888ToNv12(
            yBytes = yPlane.buffer.toByteArrayCopy(),
            uBytes = uPlane.buffer.toByteArrayCopy(),
            vBytes = vPlane.buffer.toByteArrayCopy(),
            width = imageProxy.width,
            height = imageProxy.height,
            yRowStride = yPlane.rowStride,
            uvRowStride = uPlane.rowStride,
            uvPixelStride = uPlane.pixelStride
        )
    }

    /**
     * Lightweight zero-allocation in-place peripheral luma box blur for software background blur
     * while preserving a sharp central portrait oval (no cloud SDKs, zero stream drop).
     */
    private fun applyLightweightBackgroundBlurYPlane(nv12: ByteArray, width: Int, height: Int) {
        if (width < 8 || height < 8 || nv12.size < width * height) return
        val cx = width * 0.5f
        val cy = height * 0.48f
        val rx = width * 0.28f
        val ry = height * 0.36f
        val invRx2 = 1f / (rx * rx)
        val invRy2 = 1f / (ry * ry)

        for (y in 2 until (height - 2) step 2) {
            val dy = y - cy
            val dyNorm = dy * dy * invRy2
            val rowOffset = y * width
            for (x in 2 until (width - 2) step 2) {
                val dx = x - cx
                if (dx * dx * invRx2 + dyNorm <= 1.0f) continue
                val idx = rowOffset + x
                val avg = (
                    (nv12[idx].toInt() and 0xFF) +
                        (nv12[idx - 2].toInt() and 0xFF) +
                        (nv12[idx + 2].toInt() and 0xFF) +
                        (nv12[idx - width * 2].toInt() and 0xFF) +
                        (nv12[idx + width * 2].toInt() and 0xFF)
                    ) / 5
                val b = avg.toByte()
                nv12[idx] = b
                nv12[idx + 1] = b
                nv12[idx + width] = b
                nv12[idx + width + 1] = b
            }
        }
    }

    private fun stopInternal() {
        drainJob?.cancel()
        drainJob = null
        mainHandler.post {
            runCatching { cameraProvider?.unbindAll() }
            lifecycleOwner.moveToStopped()
            boundCamera = null
        }
        releaseCodecOnly()
    }

    private fun releaseCodecOnly() {
        drainJob?.cancel()
        drainJob = null
        runCatching { codecInputSurface?.release() }
        codecInputSurface = null
        runCatching {
            mediaCodec?.stop()
            mediaCodec?.release()
        }
        mediaCodec = null
        runCatching { analysisExecutor?.shutdownNow() }
        analysisExecutor = null
    }
}
