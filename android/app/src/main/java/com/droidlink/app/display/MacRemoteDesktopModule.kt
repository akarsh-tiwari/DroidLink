// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.display

import android.content.Context
import android.content.Intent
import android.view.KeyEvent
import android.view.Surface
import androidx.annotation.Keep
import com.droidlink.app.audio.ReverseAudioPlayer
import com.droidlink.app.input.MacKeyCodes
import com.droidlink.app.input.MacKeyModifiers
import com.droidlink.app.input.PointerAccelerationCurve
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MacRemoteDesktopConfigPayload
import com.droidlink.app.protocol.MacRemoteDesktopInputPayload
import com.droidlink.app.protocol.MacRemoteDesktopStatusPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong
import javax.net.ssl.SSLSocketFactory
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

@Keep
enum class RemoteInputMode {
    TRACKPAD,
    DIRECT_TOUCH
}

@Keep
data class RemoteResolutionPreset(
    val label: String,
    val width: Int,
    val height: Int
) {
    companion object {
        val HD_720P = RemoteResolutionPreset("1280×720", 1280, 720)
        val FHD_1080P = RemoteResolutionPreset("1920×1080", 1920, 1080)
        val QHD_1440P = RemoteResolutionPreset("2560×1440", 2560, 1440)

        /**
         * Computes an encoder-safe even-dimension preset matching the Android screen aspect ratio
         * in landscape orientation (e.g., 1920 × evenHeight).
         */
        fun matchPhoneAspect(
            screenWidthPx: Int,
            screenHeightPx: Int,
            longEdgeWidth: Int = 1920
        ): RemoteResolutionPreset {
            val safeW = screenWidthPx.coerceAtLeast(1)
            val safeH = screenHeightPx.coerceAtLeast(1)
            val longEdge = max(safeW, safeH).toDouble()
            val shortEdge = min(safeW, safeH).toDouble()
            val targetW = ((longEdgeWidth.coerceIn(1280, 3840) + 1) / 2) * 2
            val rawHeight = (targetW.toDouble() * (shortEdge / longEdge)).roundToInt()
            val clampedHeight = rawHeight.coerceIn(720, 2160)
            val evenHeight = (clampedHeight / 2) * 2
            return RemoteResolutionPreset(
                label = "Match Phone Aspect",
                width = targetW,
                height = evenHeight.coerceAtLeast(720)
            )
        }

        fun presetsForScreen(screenWidthPx: Int, screenHeightPx: Int): List<RemoteResolutionPreset> = listOf(
            HD_720P,
            FHD_1080P,
            QHD_1440P,
            matchPhoneAspect(screenWidthPx, screenHeightPx)
        )
    }
}

/**
 * Pure pinch-to-zoom (`1.0x..5.0x`), bounded pan, and aspect-fit inverse coordinate mapper
 * converting Android touch pixels into clamped `[0.0, 1.0]` macOS desktop coordinates.
 */
@Keep
class RemoteWorkstationViewport(
    val minScale: Float = 1.0f,
    val maxScale: Float = 5.0f
) {
    var scale: Float = 1.0f
        private set
    var panOffsetX: Float = 0.0f
        private set
    var panOffsetY: Float = 0.0f
        private set

    fun applyTransform(
        zoomChange: Float,
        panDxPx: Float,
        panDyPx: Float,
        containerWidthPx: Float,
        containerHeightPx: Float
    ) {
        val safeZoom = if (zoomChange.isFinite() && zoomChange > 0f) zoomChange else 1.0f
        val nextScale = (scale * safeZoom).coerceIn(minScale, maxScale)
        val safeW = containerWidthPx.coerceAtLeast(0f)
        val safeH = containerHeightPx.coerceAtLeast(0f)
        val maxPanX = (safeW * (nextScale - 1.0f)) / 2.0f
        val maxPanY = (safeH * (nextScale - 1.0f)) / 2.0f

        val rawPanX = if (panDxPx.isFinite()) panOffsetX + panDxPx else panOffsetX
        val rawPanY = if (panDyPx.isFinite()) panOffsetY + panDyPx else panOffsetY

        scale = nextScale
        if (nextScale <= minScale + 0.0001f) {
            panOffsetX = 0.0f
            panOffsetY = 0.0f
        } else {
            panOffsetX = rawPanX.coerceIn(-maxPanX, maxPanX)
            panOffsetY = rawPanY.coerceIn(-maxPanY, maxPanY)
        }
    }

    fun reset() {
        scale = minScale
        panOffsetX = 0.0f
        panOffsetY = 0.0f
    }

    /**
     * Computes the un-zoomed aspect-fit rectangle `(left, top, width, height)` of the Mac video
     * stream inside the Android container view (handling letterboxing & pillarboxing).
     */
    fun computeAspectFitRect(
        containerWidthPx: Float,
        containerHeightPx: Float,
        streamWidth: Int,
        streamHeight: Int
    ): FloatArray {
        val cw = containerWidthPx.coerceAtLeast(1f)
        val ch = containerHeightPx.coerceAtLeast(1f)
        val sw = streamWidth.coerceAtLeast(1).toFloat()
        val sh = streamHeight.coerceAtLeast(1).toFloat()
        val containerAspect = cw / ch
        val streamAspect = sw / sh

        val fitW: Float
        val fitH: Float
        val left: Float
        val top: Float
        if (streamAspect > containerAspect) {
            fitW = cw
            fitH = cw / streamAspect
            left = 0f
            top = (ch - fitH) / 2f
        } else {
            fitH = ch
            fitW = ch * streamAspect
            left = (cw - fitW) / 2f
            top = 0f
        }
        return floatArrayOf(left, top, fitW.coerceAtLeast(1f), fitH.coerceAtLeast(1f))
    }

    /**
     * Projects an Android touch point `(touchXPx, touchYPx)` in container coordinates through the
     * inverse of `graphicsLayer(scaleX, scaleY, translationX, translationY)` and the aspect-fit
     * video rectangle into clamped normalized `[0.0, 1.0]` Mac desktop coordinates.
     */
    fun screenToNormalizedDesktop(
        touchXPx: Float,
        touchYPx: Float,
        containerWidthPx: Float,
        containerHeightPx: Float,
        streamWidth: Int,
        streamHeight: Int
    ): Pair<Double, Double> {
        val cw = containerWidthPx.coerceAtLeast(1f)
        val ch = containerHeightPx.coerceAtLeast(1f)
        val tx = if (touchXPx.isFinite()) touchXPx else cw / 2f
        val ty = if (touchYPx.isFinite()) touchYPx else ch / 2f
        val cx = cw / 2f
        val cy = ch / 2f
        val s = scale.coerceAtLeast(minScale)

        val unzoomedX = cx + (tx - cx - panOffsetX) / s
        val unzoomedY = cy + (ty - cy - panOffsetY) / s

        val rect = computeAspectFitRect(cw, ch, streamWidth, streamHeight)
        val fitLeft = rect[0]
        val fitTop = rect[1]
        val fitW = rect[2]
        val fitH = rect[3]

        val normX = ((unzoomedX - fitLeft) / fitW).toDouble().coerceIn(0.0, 1.0)
        val normY = ((unzoomedY - fitTop) / fitH).toDouble().coerceIn(0.0, 1.0)
        return normX to normY
    }

    /**
     * Projects normalized `[0.0, 1.0]` Mac desktop coordinates back to screen pixels inside the
     * zoomed/panned Android container for rendering the virtual cursor indicator.
     */
    fun normalizedDesktopToScreen(
        normX: Double,
        normY: Double,
        containerWidthPx: Float,
        containerHeightPx: Float,
        streamWidth: Int,
        streamHeight: Int
    ): Pair<Float, Float> {
        val cw = containerWidthPx.coerceAtLeast(1f)
        val ch = containerHeightPx.coerceAtLeast(1f)
        val rect = computeAspectFitRect(cw, ch, streamWidth, streamHeight)
        val unzoomedX = rect[0] + normX.coerceIn(0.0, 1.0).toFloat() * rect[2]
        val unzoomedY = rect[1] + normY.coerceIn(0.0, 1.0).toFloat() * rect[3]
        val cx = cw / 2f
        val cy = ch / 2f
        val screenX = cx + (unzoomedX - cx) * scale + panOffsetX
        val screenY = cy + (unzoomedY - cy) * scale + panOffsetY
        return screenX to screenY
    }
}

@Keep
data class RemoteModifierSnapshot(
    val cmdActive: Boolean = false,
    val ctrlActive: Boolean = false,
    val optionActive: Boolean = false,
    val shiftActive: Boolean = false,
    val dragLocked: Boolean = false
) {
    val activeMask: Int
        get() {
            var mask = MacKeyModifiers.NONE
            if (shiftActive) mask = mask or MacKeyModifiers.SHIFT
            if (ctrlActive) mask = mask or MacKeyModifiers.CONTROL
            if (optionActive) mask = mask or MacKeyModifiers.OPTION
            if (cmdActive) mask = mask or MacKeyModifiers.COMMAND
            return mask
        }

    val hasAnyModifier: Boolean
        get() = cmdActive || ctrlActive || optionActive || shiftActive
}

/**
 * Pure sticky modifier toolbar state (`Cmd`, `Ctrl`, `Option`, `Shift`) plus drag-lock state.
 */
@Keep
class RemoteModifierToolbarState {
    var cmdActive: Boolean = false
        private set
    var ctrlActive: Boolean = false
        private set
    var optionActive: Boolean = false
        private set
    var shiftActive: Boolean = false
        private set
    var dragLocked: Boolean = false
        private set

    fun activeModifiersMask(): Int {
        var mask = MacKeyModifiers.NONE
        if (shiftActive) mask = mask or MacKeyModifiers.SHIFT
        if (ctrlActive) mask = mask or MacKeyModifiers.CONTROL
        if (optionActive) mask = mask or MacKeyModifiers.OPTION
        if (cmdActive) mask = mask or MacKeyModifiers.COMMAND
        return mask
    }

    fun toggle(modifierBit: Int) {
        when (modifierBit) {
            MacKeyModifiers.COMMAND -> cmdActive = !cmdActive
            MacKeyModifiers.CONTROL -> ctrlActive = !ctrlActive
            MacKeyModifiers.OPTION -> optionActive = !optionActive
            MacKeyModifiers.SHIFT -> shiftActive = !shiftActive
        }
    }

    fun setDragLock(locked: Boolean) {
        dragLocked = locked
    }

    fun toggleDragLock(): Boolean {
        dragLocked = !dragLocked
        return dragLocked
    }

    fun clearStickyModifiers() {
        cmdActive = false
        ctrlActive = false
        optionActive = false
        shiftActive = false
    }

    fun clearAll() {
        clearStickyModifiers()
        dragLocked = false
    }

    fun snapshot(): RemoteModifierSnapshot = RemoteModifierSnapshot(
        cmdActive = cmdActive,
        ctrlActive = ctrlActive,
        optionActive = optionActive,
        shiftActive = shiftActive,
        dragLocked = dragLocked
    )
}

@Keep
data class MacRemoteDesktopUiState(
    val active: Boolean = false,
    val connecting: Boolean = false,
    val sessionId: String? = null,
    val displayMode: String = "auto",
    val width: Int = 1920,
    val height: Int = 1080,
    val targetFps: Int = 60,
    val hiDpi: Boolean = true,
    val liveFps: Double = 0.0,
    val bitrateBps: Int = 14_000_000,
    val codec: String = "hevc",
    val streamPort: Int = DroidLinkPorts.MAC_REMOTE_DESKTOP_STREAM_PORT,
    val usingVirtualDisplay: Boolean = false,
    val headlessDetected: Boolean = false,
    val physicalDisplayCount: Int = 0,
    val privacyCurtainEnabled: Boolean = false,
    val privacyCurtainActive: Boolean = false,
    val powerAssertionActive: Boolean = false,
    val unattendedAllowed: Boolean = false,
    val screenRecordingGranted: Boolean = true,
    val accessibilityGranted: Boolean = true,
    val reverseAudioRequested: Boolean = false,
    val inputMode: RemoteInputMode = RemoteInputMode.TRACKPAD,
    val cursorNormX: Double = 0.5,
    val cursorNormY: Double = 0.5,
    val modifiers: RemoteModifierSnapshot = RemoteModifierSnapshot(),
    val statusMessage: String = "Ready for Mac Remote Desktop",
    val errorMessage: String? = null,
    val fallbackGuidance: String? = null
)

/**
 * `[FEAT-23]` Mac Remote Desktop & Headless Mac mini Mode coordinator for Android.
 *
 * Streams `DLE3` H.265/HEVC (with H.264 auto-fallback) frames directly from macOS on pinned
 * mTLS 1.3 port `47930` via [SidecarVideoDecoder], dispatches trackpad/direct-touch/keyboard
 * controls over the mTLS control plane, and integrates live Reverse Audio streaming.
 */
class MacRemoteDesktopModule(
    private val context: Context,
    private val router: DroidLinkTransportRouter,
    private val socketFactoryProvider: () -> SSLSocketFactory,
    private val macHostsProvider: () -> List<String>,
    private val reverseAudioPlayer: ReverseAudioPlayer,
    private val onAuditEvent: (String, String, String) -> Unit = { _, _, _ -> },
    ioDispatcher: CoroutineDispatcher = Dispatchers.IO
) : DroidLinkFeatureModule {

    override val handledTypes: Set<String> = setOf(
        MessageTypes.MAC_REMOTE_DESKTOP_STATUS,
        MessageTypes.MAC_REMOTE_DESKTOP_CONFIG
    )

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + ioDispatcher)
    private val inputSeq = AtomicLong(0L)
    private val pointerCurve = PointerAccelerationCurve(sensitivity = 1.35f)
    val modifierState = RemoteModifierToolbarState()

    private val _state = MutableStateFlow(MacRemoteDesktopUiState())
    val state: StateFlow<MacRemoteDesktopUiState> = _state.asStateFlow()

    @Volatile private var activeMacDeviceId: String? = null
    @Volatile private var activeDecoder: SidecarVideoDecoder? = null
    @Volatile private var attachedSurface: Surface? = null

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.MAC_REMOTE_DESKTOP_STATUS -> {
                val status = runCatching {
                    ProtocolCodec.decodePayload(envelope, MacRemoteDesktopStatusPayload.serializer())
                }.getOrNull() ?: return
                activeMacDeviceId = envelope.deviceId
                applyRemoteStatus(status)
            }

            MessageTypes.MAC_REMOTE_DESKTOP_CONFIG -> {
                val cfg = runCatching {
                    ProtocolCodec.decodePayload(envelope, MacRemoteDesktopConfigPayload.serializer())
                }.getOrNull() ?: return
                activeMacDeviceId = envelope.deviceId
                if (!cfg.enabled) {
                    stopSession(notifyMac = false)
                } else {
                    _state.update { cur ->
                        cur.copy(
                            active = true,
                            connecting = false,
                            sessionId = cfg.sessionId.ifBlank { cur.sessionId ?: UUID.randomUUID().toString() },
                            displayMode = cfg.displayMode,
                            width = cfg.width.coerceAtLeast(640),
                            height = cfg.height.coerceAtLeast(480),
                            targetFps = cfg.fps.coerceIn(15, 120),
                            hiDpi = cfg.hiDpi,
                            bitrateBps = cfg.bitrateBps.coerceAtLeast(1_000_000),
                            codec = cfg.codec,
                            streamPort = cfg.streamPort.takeIf { it in 1024..65535 }
                                ?: DroidLinkPorts.MAC_REMOTE_DESKTOP_STREAM_PORT,
                            privacyCurtainEnabled = cfg.privacyCurtainEnabled,
                            reverseAudioRequested = cfg.reverseAudioRequested,
                            errorMessage = null
                        )
                    }
                }
            }
        }
    }

    private fun applyRemoteStatus(status: MacRemoteDesktopStatusPayload) {
        val prev = _state.value
        val resolvedPort = status.streamPort.takeIf { it in 1024..65535 }
            ?: DroidLinkPorts.MAC_REMOTE_DESKTOP_STREAM_PORT
        val resolvedW = if (status.actualWidth > 0) status.actualWidth else prev.width
        val resolvedH = if (status.actualHeight > 0) status.actualHeight else prev.height

        if (!status.active) {
            activeDecoder?.stop()
            activeDecoder = null
            modifierState.clearAll()
            _state.update { cur ->
                cur.copy(
                    active = false,
                    connecting = false,
                    sessionId = status.sessionId.ifBlank { cur.sessionId },
                    usingVirtualDisplay = status.usingVirtualDisplay,
                    headlessDetected = status.headlessDetected,
                    physicalDisplayCount = status.physicalDisplayCount,
                    privacyCurtainActive = false,
                    powerAssertionActive = false,
                    unattendedAllowed = status.unattendedAllowed,
                    screenRecordingGranted = status.screenRecordingGranted,
                    accessibilityGranted = status.accessibilityGranted,
                    liveFps = 0.0,
                    modifiers = modifierState.snapshot(),
                    statusMessage = status.message ?: "Mac Remote Desktop stopped",
                    errorMessage = status.message,
                    fallbackGuidance = status.fallbackGuidance
                )
            }
            return
        }

        val shouldRestartDecoder = attachedSurface != null &&
            (activeDecoder == null || activeDecoder?.isConnectedOrConnecting != true || prev.streamPort != resolvedPort)

        _state.update { cur ->
            cur.copy(
                active = true,
                connecting = false,
                sessionId = status.sessionId.ifBlank { cur.sessionId },
                width = resolvedW,
                height = resolvedH,
                hiDpi = status.hiDpi,
                liveFps = if (status.actualFps > 0.0) status.actualFps else cur.liveFps,
                bitrateBps = if (status.bitrateBps > 0) status.bitrateBps else cur.bitrateBps,
                codec = status.codec.ifBlank { cur.codec },
                streamPort = resolvedPort,
                usingVirtualDisplay = status.usingVirtualDisplay,
                headlessDetected = status.headlessDetected,
                physicalDisplayCount = status.physicalDisplayCount,
                privacyCurtainActive = status.privacyCurtainActive,
                powerAssertionActive = status.powerAssertionActive,
                unattendedAllowed = status.unattendedAllowed,
                screenRecordingGranted = status.screenRecordingGranted,
                accessibilityGranted = status.accessibilityGranted,
                statusMessage = status.message
                    ?: "Live · ${resolvedW}×${resolvedH} · ${status.codec.uppercase()}",
                errorMessage = null,
                fallbackGuidance = status.fallbackGuidance
            )
        }

        if (shouldRestartDecoder) {
            attachedSurface?.let { attachSurfaceAndStartDecoder(it) }
        }
    }

    fun startSession(
        displayMode: String = _state.value.displayMode,
        width: Int = _state.value.width,
        height: Int = _state.value.height,
        hiDpi: Boolean = _state.value.hiDpi,
        fps: Int = _state.value.targetFps,
        bitrateBps: Int = _state.value.bitrateBps,
        codec: String = _state.value.codec,
        privacyCurtainEnabled: Boolean = _state.value.privacyCurtainEnabled,
        reverseAudioRequested: Boolean = _state.value.reverseAudioRequested,
        targetDeviceId: String? = activeMacDeviceId
    ): String {
        val sid = UUID.randomUUID().toString()
        val evenW = ((width.coerceIn(640, 3840)) / 2) * 2
        val evenH = ((height.coerceIn(480, 2160)) / 2) * 2
        val safeFps = fps.coerceIn(15, 60)
        val safeBitrate = bitrateBps.coerceIn(2_000_000, 30_000_000)

        activeMacDeviceId = targetDeviceId ?: activeMacDeviceId
        inputSeq.set(0L)
        modifierState.clearAll()

        _state.update { cur ->
            cur.copy(
                active = true,
                connecting = true,
                sessionId = sid,
                displayMode = displayMode,
                width = evenW,
                height = evenH,
                targetFps = safeFps,
                hiDpi = hiDpi,
                bitrateBps = safeBitrate,
                codec = codec,
                streamPort = DroidLinkPorts.MAC_REMOTE_DESKTOP_STREAM_PORT,
                privacyCurtainEnabled = privacyCurtainEnabled,
                reverseAudioRequested = reverseAudioRequested,
                modifiers = modifierState.snapshot(),
                statusMessage = "Starting Mac Remote Desktop (${evenW}×${evenH} @ ${safeFps}Hz)…",
                errorMessage = null,
                fallbackGuidance = null
            )
        }

        val payload = MacRemoteDesktopConfigPayload(
            sessionId = sid,
            enabled = true,
            displayMode = displayMode,
            width = evenW,
            height = evenH,
            hiDpi = hiDpi,
            fps = safeFps,
            bitrateBps = safeBitrate,
            streamPort = DroidLinkPorts.MAC_REMOTE_DESKTOP_STREAM_PORT,
            codec = codec,
            privacyCurtainEnabled = privacyCurtainEnabled,
            reverseAudioRequested = reverseAudioRequested
        )

        onAuditEvent(
            "REMOTE_DESKTOP_START",
            "android_client",
            "session=$sid mode=$displayMode ${evenW}x${evenH}@${safeFps} curtain=$privacyCurtainEnabled"
        )

        sendConfig(payload, activeMacDeviceId)

        if (reverseAudioRequested && !reverseAudioPlayer.uiState.value.isStreaming) {
            reverseAudioPlayer.startStreaming(preferredCodec = "opus")
        }

        attachedSurface?.let { attachSurfaceAndStartDecoder(it) }
        return sid
    }

    fun reconfigureSession(
        displayMode: String? = null,
        width: Int? = null,
        height: Int? = null,
        hiDpi: Boolean? = null,
        fps: Int? = null,
        bitrateBps: Int? = null,
        codec: String? = null,
        privacyCurtainEnabled: Boolean? = null,
        reverseAudioRequested: Boolean? = null
    ) {
        val cur = _state.value
        val sid = cur.sessionId ?: run {
            startSession(
                displayMode = displayMode ?: cur.displayMode,
                width = width ?: cur.width,
                height = height ?: cur.height,
                hiDpi = hiDpi ?: cur.hiDpi,
                fps = fps ?: cur.targetFps,
                bitrateBps = bitrateBps ?: cur.bitrateBps,
                codec = codec ?: cur.codec,
                privacyCurtainEnabled = privacyCurtainEnabled ?: cur.privacyCurtainEnabled,
                reverseAudioRequested = reverseAudioRequested ?: cur.reverseAudioRequested
            )
            return
        }

        val nextMode = displayMode ?: cur.displayMode
        val nextW = (((width ?: cur.width).coerceIn(640, 3840)) / 2) * 2
        val nextH = (((height ?: cur.height).coerceIn(480, 2160)) / 2) * 2
        val nextHiDpi = hiDpi ?: cur.hiDpi
        val nextFps = (fps ?: cur.targetFps).coerceIn(15, 60)
        val nextBitrate = (bitrateBps ?: cur.bitrateBps).coerceIn(2_000_000, 30_000_000)
        val nextCodec = codec ?: cur.codec
        val nextCurtain = privacyCurtainEnabled ?: cur.privacyCurtainEnabled
        val nextAudio = reverseAudioRequested ?: cur.reverseAudioRequested

        _state.update {
            it.copy(
                displayMode = nextMode,
                width = nextW,
                height = nextH,
                hiDpi = nextHiDpi,
                targetFps = nextFps,
                bitrateBps = nextBitrate,
                codec = nextCodec,
                privacyCurtainEnabled = nextCurtain,
                reverseAudioRequested = nextAudio,
                statusMessage = "Applying ${nextW}×${nextH} @ ${nextFps}Hz…"
            )
        }

        sendConfig(
            MacRemoteDesktopConfigPayload(
                sessionId = sid,
                enabled = true,
                displayMode = nextMode,
                width = nextW,
                height = nextH,
                hiDpi = nextHiDpi,
                fps = nextFps,
                bitrateBps = nextBitrate,
                streamPort = cur.streamPort,
                codec = nextCodec,
                privacyCurtainEnabled = nextCurtain,
                reverseAudioRequested = nextAudio
            ),
            activeMacDeviceId
        )
    }

    fun stopSession(notifyMac: Boolean = true, targetDeviceId: String? = null) {
        val prev = _state.value
        val resolvedTarget = targetDeviceId ?: activeMacDeviceId
        val wasDragging = modifierState.dragLocked
        if (wasDragging && notifyMac && prev.sessionId != null) {
            sendMouseButton(button = 0, isDown = false)
        }
        activeDecoder?.stop()
        activeDecoder = null
        modifierState.clearAll()

        if (prev.reverseAudioRequested && reverseAudioPlayer.uiState.value.isStreaming) {
            reverseAudioPlayer.stopStreaming(notifyMac = notifyMac)
        }

        _state.update { cur ->
            cur.copy(
                active = false,
                connecting = false,
                liveFps = 0.0,
                privacyCurtainActive = false,
                powerAssertionActive = false,
                reverseAudioRequested = false,
                modifiers = modifierState.snapshot(),
                statusMessage = "Mac Remote Desktop disconnected"
            )
        }

        if (notifyMac && prev.sessionId != null) {
            sendConfig(
                MacRemoteDesktopConfigPayload(
                    sessionId = prev.sessionId,
                    enabled = false,
                    displayMode = prev.displayMode,
                    width = prev.width,
                    height = prev.height,
                    hiDpi = prev.hiDpi,
                    fps = prev.targetFps,
                    bitrateBps = prev.bitrateBps,
                    streamPort = prev.streamPort,
                    codec = prev.codec,
                    privacyCurtainEnabled = false,
                    reverseAudioRequested = false
                ),
                resolvedTarget
            )
        }
        if (prev.active || prev.connecting) {
            onAuditEvent(
                "REMOTE_DESKTOP_STOP",
                "android_client",
                "session=${prev.sessionId.orEmpty()} notifyMac=$notifyMac"
            )
        }
    }

    fun attachSurfaceAndStartDecoder(surface: Surface) {
        attachedSurface = surface
        activeDecoder?.stop()
        val port = _state.value.streamPort
        val decoder = SidecarVideoDecoder(
            socketFactoryProvider = socketFactoryProvider,
            macHostsProvider = macHostsProvider,
            onStatsUpdated = { fps, codecName, w, h ->
                _state.update { cur ->
                    cur.copy(
                        active = true,
                        connecting = false,
                        liveFps = fps,
                        codec = codecName.lowercase(),
                        width = if (w > 0) w else cur.width,
                        height = if (h > 0) h else cur.height,
                        statusMessage = "Live · ${w}×${h} · ${fps.toInt()} FPS · $codecName",
                        errorMessage = null
                    )
                }
            },
            onError = { err ->
                activeDecoder = null
                _state.update { cur ->
                    cur.copy(
                        connecting = false,
                        errorMessage = err,
                        statusMessage = err
                    )
                }
            },
            streamLabel = "Mac Remote Desktop"
        )
        activeDecoder = decoder
        decoder.start(surface = surface, port = port)
    }

    fun detachSurface() {
        attachedSurface = null
        activeDecoder?.stop()
        activeDecoder = null
    }

    fun setInputMode(mode: RemoteInputMode) {
        _state.update { it.copy(inputMode = mode) }
    }

    fun sendTrackpadMove(rawDxDp: Float, rawDyDp: Float, dtMs: Long) {
        val sid = _state.value.sessionId ?: return
        val (accelDx, accelDy) = pointerCurve.transform(rawDxDp, rawDyDp, dtMs)
        if (accelDx == 0f && accelDy == 0f) return

        val cur = _state.value
        val desktopW = cur.width.coerceAtLeast(1).toDouble()
        val desktopH = cur.height.coerceAtLeast(1).toDouble()
        val nextNormX = (cur.cursorNormX + accelDx.toDouble() / desktopW).coerceIn(0.0, 1.0)
        val nextNormY = (cur.cursorNormY + accelDy.toDouble() / desktopH).coerceIn(0.0, 1.0)
        _state.update { it.copy(cursorNormX = nextNormX, cursorNormY = nextNormY) }

        sendInput(
            MacRemoteDesktopInputPayload(
                sessionId = sid,
                seq = inputSeq.incrementAndGet(),
                kind = "move_rel",
                dx = accelDx.toDouble(),
                dy = accelDy.toDouble(),
                normX = nextNormX,
                normY = nextNormY,
                modifiersMask = modifierState.activeModifiersMask()
            )
        )
    }

    fun sendDirectTouch(action: String, normX: Double, normY: Double, button: Int = 0) {
        val sid = _state.value.sessionId ?: return
        val clampedX = if (normX.isFinite()) normX.coerceIn(0.0, 1.0) else 0.5
        val clampedY = if (normY.isFinite()) normY.coerceIn(0.0, 1.0) else 0.5
        _state.update { it.copy(cursorNormX = clampedX, cursorNormY = clampedY) }
        val mods = modifierState.activeModifiersMask()

        when (action.lowercase()) {
            "down" -> {
                sendInput(
                    MacRemoteDesktopInputPayload(
                        sessionId = sid,
                        seq = inputSeq.incrementAndGet(),
                        kind = "touch_abs",
                        normX = clampedX,
                        normY = clampedY,
                        modifiersMask = mods
                    )
                )
                sendInput(
                    MacRemoteDesktopInputPayload(
                        sessionId = sid,
                        seq = inputSeq.incrementAndGet(),
                        kind = "mouse_down",
                        normX = clampedX,
                        normY = clampedY,
                        button = button,
                        clickCount = 1,
                        isDown = true,
                        modifiersMask = mods
                    )
                )
            }

            "move" -> {
                sendInput(
                    MacRemoteDesktopInputPayload(
                        sessionId = sid,
                        seq = inputSeq.incrementAndGet(),
                        kind = "touch_abs",
                        normX = clampedX,
                        normY = clampedY,
                        modifiersMask = mods
                    )
                )
            }

            "up", "cancel" -> {
                sendInput(
                    MacRemoteDesktopInputPayload(
                        sessionId = sid,
                        seq = inputSeq.incrementAndGet(),
                        kind = "mouse_up",
                        normX = clampedX,
                        normY = clampedY,
                        button = button,
                        clickCount = 1,
                        isDown = false,
                        modifiersMask = mods
                    )
                )
            }

            "right_click" -> {
                sendInput(
                    MacRemoteDesktopInputPayload(
                        sessionId = sid,
                        seq = inputSeq.incrementAndGet(),
                        kind = "click",
                        normX = clampedX,
                        normY = clampedY,
                        button = 1,
                        clickCount = 1,
                        modifiersMask = mods
                    )
                )
            }

            "double_click" -> {
                sendInput(
                    MacRemoteDesktopInputPayload(
                        sessionId = sid,
                        seq = inputSeq.incrementAndGet(),
                        kind = "click",
                        normX = clampedX,
                        normY = clampedY,
                        button = button,
                        clickCount = 2,
                        modifiersMask = mods
                    )
                )
            }

            else -> {
                sendInput(
                    MacRemoteDesktopInputPayload(
                        sessionId = sid,
                        seq = inputSeq.incrementAndGet(),
                        kind = "click",
                        normX = clampedX,
                        normY = clampedY,
                        button = button,
                        clickCount = 1,
                        modifiersMask = mods
                    )
                )
            }
        }
    }

    fun sendMouseClick(button: Int = 0, clickCount: Int = 1) {
        val cur = _state.value
        val sid = cur.sessionId ?: return
        val useAbsolute = cur.inputMode == RemoteInputMode.DIRECT_TOUCH
        sendInput(
            MacRemoteDesktopInputPayload(
                sessionId = sid,
                seq = inputSeq.incrementAndGet(),
                kind = "click",
                normX = if (useAbsolute) cur.cursorNormX else -1.0,
                normY = if (useAbsolute) cur.cursorNormY else -1.0,
                button = button.coerceIn(0, 2),
                clickCount = clickCount.coerceIn(1, 3),
                modifiersMask = modifierState.activeModifiersMask()
            )
        )
    }

    fun setDragLock(locked: Boolean) {
        if (modifierState.dragLocked == locked) return
        modifierState.setDragLock(locked)
        _state.update { it.copy(modifiers = modifierState.snapshot()) }
        sendMouseButton(button = 0, isDown = locked)
    }

    fun sendMouseButton(button: Int, isDown: Boolean) {
        val cur = _state.value
        val sid = cur.sessionId ?: return
        val useAbsolute = cur.inputMode == RemoteInputMode.DIRECT_TOUCH
        sendInput(
            MacRemoteDesktopInputPayload(
                sessionId = sid,
                seq = inputSeq.incrementAndGet(),
                kind = if (isDown) "mouse_down" else "mouse_up",
                normX = if (useAbsolute) cur.cursorNormX else -1.0,
                normY = if (useAbsolute) cur.cursorNormY else -1.0,
                button = button.coerceIn(0, 2),
                clickCount = 1,
                isDown = isDown,
                modifiersMask = modifierState.activeModifiersMask()
            )
        )
    }

    fun sendTwoFingerScroll(dx: Double, dy: Double) {
        val sid = _state.value.sessionId ?: return
        if (!dx.isFinite() || !dy.isFinite()) return
        if (dx == 0.0 && dy == 0.0) return
        sendInput(
            MacRemoteDesktopInputPayload(
                sessionId = sid,
                seq = inputSeq.incrementAndGet(),
                kind = "scroll",
                dx = dx,
                dy = dy,
                modifiersMask = modifierState.activeModifiersMask()
            )
        )
    }

    fun toggleModifier(modifierBit: Int) {
        modifierState.toggle(modifierBit)
        _state.update { it.copy(modifiers = modifierState.snapshot()) }
    }

    fun sendKeyCombo(
        macKeyCode: Int,
        extraModifiers: Int = 0,
        clearStickyModifiers: Boolean = true
    ) {
        val sid = _state.value.sessionId ?: return
        val combinedMask = modifierState.activeModifiersMask() or extraModifiers

        sendInput(
            MacRemoteDesktopInputPayload(
                sessionId = sid,
                seq = inputSeq.incrementAndGet(),
                kind = "key",
                isDown = true,
                macKeyCode = macKeyCode,
                modifiersMask = combinedMask
            )
        )
        sendInput(
            MacRemoteDesktopInputPayload(
                sessionId = sid,
                seq = inputSeq.incrementAndGet(),
                kind = "key",
                isDown = false,
                macKeyCode = macKeyCode,
                modifiersMask = combinedMask
            )
        )

        if (clearStickyModifiers && modifierState.activeModifiersMask() != MacKeyModifiers.NONE) {
            modifierState.clearStickyModifiers()
            _state.update { it.copy(modifiers = modifierState.snapshot()) }
        }
    }

    fun sendQuickActionSpotlight() {
        sendKeyCombo(
            macKeyCode = MacKeyCodes.KEY_SPACE,
            extraModifiers = MacKeyModifiers.COMMAND,
            clearStickyModifiers = true
        )
    }

    fun sendQuickActionAppSwitcher() {
        sendKeyCombo(
            macKeyCode = MacKeyCodes.KEY_TAB,
            extraModifiers = MacKeyModifiers.COMMAND,
            clearStickyModifiers = true
        )
    }

    /**
     * Maps Android hardware/IME special keys to macOS virtual key codes and dispatches
     * via [sendKeyCombo], preserving and auto-clearing sticky modifiers.
     */
    fun handleAndroidKeyCode(androidKeyCode: Int): Boolean {
        val macCode = mapAndroidKeyCodeToMac(androidKeyCode) ?: return false
        sendKeyCombo(macKeyCode = macCode, extraModifiers = 0, clearStickyModifiers = true)
        return true
    }

    /**
     * Dispatches soft-keyboard text to macOS. When a sticky `Cmd` or `Ctrl` modifier is active
     * and a single ASCII character is entered (e.g. A/S/Z/X/C/V/W/T), routes through [sendKeyCombo]
     * so shortcuts work natively from the Android IME; otherwise emits `kind = "text"`.
     */
    fun sendSoftKeyboardText(text: String) {
        val sid = _state.value.sessionId ?: return
        if (text.isEmpty()) return

        if (text == "\n") {
            sendKeyCombo(MacKeyCodes.KEY_RETURN, clearStickyModifiers = true)
            return
        }
        if (text == "\t") {
            sendKeyCombo(MacKeyCodes.KEY_TAB, clearStickyModifiers = true)
            return
        }

        val mask = modifierState.activeModifiersMask()
        val hasCmdOrCtrl = (mask and (MacKeyModifiers.COMMAND or MacKeyModifiers.CONTROL)) != 0
        if (hasCmdOrCtrl && text.length == 1) {
            val mappedKey = mapAsciiShortcutCharToMacKeyCode(text[0])
            if (mappedKey != null) {
                sendKeyCombo(macKeyCode = mappedKey, extraModifiers = 0, clearStickyModifiers = true)
                return
            }
        }

        sendInput(
            MacRemoteDesktopInputPayload(
                sessionId = sid,
                seq = inputSeq.incrementAndGet(),
                kind = "text",
                modifiersMask = mask,
                text = text
            )
        )

        if (mask != MacKeyModifiers.NONE) {
            modifierState.clearStickyModifiers()
            _state.update { it.copy(modifiers = modifierState.snapshot()) }
        }
    }

    fun toggleReverseAudio() {
        val currentlyStreaming = reverseAudioPlayer.uiState.value.isStreaming
        if (currentlyStreaming) {
            reverseAudioPlayer.stopStreaming(notifyMac = true)
            _state.update { it.copy(reverseAudioRequested = false) }
        } else {
            reverseAudioPlayer.startStreaming(preferredCodec = "opus")
            _state.update { it.copy(reverseAudioRequested = true) }
        }
    }

    fun launchActivity(
        displayMode: String = _state.value.displayMode,
        privacyCurtainEnabled: Boolean = _state.value.privacyCurtainEnabled
    ) {
        val intent = Intent(appContext, MacRemoteDesktopActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            putExtra(EXTRA_DISPLAY_MODE, displayMode)
            putExtra(EXTRA_PRIVACY_CURTAIN, privacyCurtainEnabled)
        }
        runCatching { appContext.startActivity(intent) }
    }

    private fun sendConfig(payload: MacRemoteDesktopConfigPayload, targetDeviceId: String?) {
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.MAC_REMOTE_DESKTOP_CONFIG,
                    payload = payload,
                    serializer = MacRemoteDesktopConfigPayload.serializer(),
                    targetDeviceId = targetDeviceId
                )
            }
        }
    }

    private fun sendInput(payload: MacRemoteDesktopInputPayload) {
        val targetId = activeMacDeviceId
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.MAC_REMOTE_DESKTOP_INPUT,
                    payload = payload,
                    serializer = MacRemoteDesktopInputPayload.serializer(),
                    targetDeviceId = targetId
                )
            }
        }
    }

    companion object {
        const val EXTRA_DISPLAY_MODE = "extra_display_mode"
        const val EXTRA_PRIVACY_CURTAIN = "extra_privacy_curtain"

        fun mapAndroidKeyCodeToMac(androidKeyCode: Int): Int? = when (androidKeyCode) {
            KeyEvent.KEYCODE_DEL -> MacKeyCodes.KEY_DELETE
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> MacKeyCodes.KEY_RETURN
            KeyEvent.KEYCODE_TAB -> MacKeyCodes.KEY_TAB
            KeyEvent.KEYCODE_ESCAPE -> MacKeyCodes.KEY_ESCAPE
            KeyEvent.KEYCODE_DPAD_LEFT -> MacKeyCodes.KEY_LEFT_ARROW
            KeyEvent.KEYCODE_DPAD_RIGHT -> MacKeyCodes.KEY_RIGHT_ARROW
            KeyEvent.KEYCODE_DPAD_UP -> MacKeyCodes.KEY_UP_ARROW
            KeyEvent.KEYCODE_DPAD_DOWN -> MacKeyCodes.KEY_DOWN_ARROW
            else -> null
        }

        fun mapAsciiShortcutCharToMacKeyCode(ch: Char): Int? = when (ch.lowercaseChar()) {
            'a' -> MacKeyCodes.KEY_A
            's' -> MacKeyCodes.KEY_S
            'z' -> MacKeyCodes.KEY_Z
            'x' -> MacKeyCodes.KEY_X
            'c' -> MacKeyCodes.KEY_C
            'v' -> MacKeyCodes.KEY_V
            'w' -> MacKeyCodes.KEY_W
            't' -> MacKeyCodes.KEY_T
            'q' -> 12
            'r' -> 15
            'f' -> 3
            'n' -> 45
            'l' -> 37
            ' ' -> MacKeyCodes.KEY_SPACE
            '+', '=' -> MacKeyCodes.KEY_PLUS
            '-' -> MacKeyCodes.KEY_MINUS
            else -> null
        }
    }
}
