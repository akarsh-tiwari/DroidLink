package com.droidlink.app.input

import android.content.Context
import android.os.Build
import android.view.WindowManager
import androidx.annotation.Keep
import com.droidlink.app.mirror.DroidLinkAccessibilityService
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.UcEdgeEnterPayload
import com.droidlink.app.protocol.UcEdgeExitPayload
import com.droidlink.app.protocol.UcInputPayload
import com.droidlink.app.protocol.UcStatePayload
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlin.math.hypot

@Keep
data class UniversalControlState(
    val active: Boolean = false,
    val sessionId: String? = null,
    val arrangedEdge: String = "right",
    val cursorX: Float = 0f,
    val cursorY: Float = 0f,
    val isDragging: Boolean = false,
    val lastReason: String = "standby"
)

/**
 * Pure, deterministic coordinate clamping & edge-crossing engine for Universal Control on Android.
 * Easily verified in local JVM tests without requiring real hardware or AccessibilityService.
 */
object UniversalControlCoordinateMapper {
    const val ESCAPE_VIRTUAL_KEYCODE = 53
    const val MODIFIER_SHIFT = 1L shl 0
    const val MODIFIER_CONTROL = 1L shl 1
    const val MODIFIER_OPTION = 1L shl 2
    const val MODIFIER_COMMAND = 1L shl 3
    private const val ENTRY_INSET_PX = 6f
    private const val RETURN_EXIT_DELTA_THRESHOLD = 3.5

    fun clampNormalized(value: Double): Double {
        if (!value.isFinite()) return 0.5
        return value.coerceIn(0.0, 1.0)
    }

    fun clampCoord(value: Float, dimensionPx: Int): Float {
        val maxVal = (dimensionPx - 1).coerceAtLeast(0).toFloat()
        if (!value.isFinite()) return 0f
        return value.coerceIn(0f, maxVal)
    }

    fun isEscapeHotkey(keyCode: Int?, modifiersMask: Long): Boolean {
        return keyCode == ESCAPE_VIRTUAL_KEYCODE &&
            (modifiersMask and MODIFIER_CONTROL) != 0L &&
            (modifiersMask and MODIFIER_OPTION) != 0L
    }

    /**
     * Maps the Mac's arranged peer edge to the opposite entry border on Android.
     * Example: If Android sits on the Mac's `"right"` edge, the cursor enters Android's left border.
     */
    fun entryPoint(
        macEdge: String,
        normPosition: Double,
        screenWidth: Int,
        screenHeight: Int
    ): Pair<Float, Float> {
        val w = screenWidth.coerceAtLeast(1)
        val h = screenHeight.coerceAtLeast(1)
        val norm = clampNormalized(normPosition).toFloat()
        val insetX = ENTRY_INSET_PX.coerceAtMost((w - 1).toFloat())
        val insetY = ENTRY_INSET_PX.coerceAtMost((h - 1).toFloat())

        val (rawX, rawY) = when (macEdge.lowercase()) {
            "right" -> insetX to (norm * (h - 1))
            "left" -> ((w - 1) - insetX) to (norm * (h - 1))
            "bottom" -> (norm * (w - 1)) to insetY
            "top" -> (norm * (w - 1)) to ((h - 1) - insetY)
            else -> insetX to (norm * (h - 1))
        }
        return clampCoord(rawX, w) to clampCoord(rawY, h)
    }

    /**
     * Returns a normalized exit position in `[0.0, 1.0]` when the user pushes back past
     * the return edge toward macOS, or `null` when the cursor remains on Android.
     */
    fun detectReturnEdgeExit(
        macEdge: String,
        currentX: Float,
        currentY: Float,
        dx: Double,
        dy: Double,
        screenWidth: Int,
        screenHeight: Int
    ): Double? {
        val w = screenWidth.coerceAtLeast(1)
        val h = screenHeight.coerceAtLeast(1)
        val nextX = currentX + dx.toFloat()
        val nextY = currentY + dy.toFloat()

        return when (macEdge.lowercase()) {
            "right" -> if (nextX <= 0f && dx <= -RETURN_EXIT_DELTA_THRESHOLD) {
                clampNormalized(currentY.toDouble() / (h - 1).coerceAtLeast(1))
            } else {
                null
            }

            "left" -> if (nextX >= (w - 1).toFloat() && dx >= RETURN_EXIT_DELTA_THRESHOLD) {
                clampNormalized(currentY.toDouble() / (h - 1).coerceAtLeast(1))
            } else {
                null
            }

            "bottom" -> if (nextY <= 0f && dy <= -RETURN_EXIT_DELTA_THRESHOLD) {
                clampNormalized(currentX.toDouble() / (w - 1).coerceAtLeast(1))
            } else {
                null
            }

            "top" -> if (nextY >= (h - 1).toFloat() && dy >= RETURN_EXIT_DELTA_THRESHOLD) {
                clampNormalized(currentX.toDouble() / (w - 1).coerceAtLeast(1))
            } else {
                null
            }

            else -> null
        }
    }
}

/**
 * Abstraction over `DroidLinkAccessibilityService` cursor overlay & gesture dispatch
 * so `UniversalControlReceiver` can be verified deterministically in JVM unit tests.
 */
interface UniversalControlInputSink {
    fun showCursor(x: Float, y: Float, dragging: Boolean): Boolean
    fun updateCursor(x: Float, y: Float, dragging: Boolean): Boolean
    fun hideCursor()
    fun tap(x: Float, y: Float, durationMs: Long): Boolean
    fun drag(startX: Float, startY: Float, endX: Float, endY: Float, durationMs: Long): Boolean
    fun scroll(x: Float, y: Float, dx: Float, dy: Float): Boolean
    fun globalAction(actionName: String): Boolean
    fun injectKey(keyCode: Int?, modifiersMask: Long, text: String?): Boolean
}

object AccessibilityUniversalControlSink : UniversalControlInputSink {
    override fun showCursor(x: Float, y: Float, dragging: Boolean): Boolean =
        DroidLinkAccessibilityService.showUniversalCursor(x, y, dragging)

    override fun updateCursor(x: Float, y: Float, dragging: Boolean): Boolean =
        DroidLinkAccessibilityService.updateUniversalCursor(x, y, dragging)

    override fun hideCursor() {
        DroidLinkAccessibilityService.hideUniversalCursor()
    }

    override fun tap(x: Float, y: Float, durationMs: Long): Boolean =
        DroidLinkAccessibilityService.dispatchUniversalTap(x, y, durationMs)

    override fun drag(startX: Float, startY: Float, endX: Float, endY: Float, durationMs: Long): Boolean =
        DroidLinkAccessibilityService.dispatchUniversalDrag(startX, startY, endX, endY, durationMs)

    override fun scroll(x: Float, y: Float, dx: Float, dy: Float): Boolean =
        DroidLinkAccessibilityService.dispatchUniversalScroll(x, y, dx, dy)

    override fun globalAction(actionName: String): Boolean =
        DroidLinkAccessibilityService.dispatchUniversalGlobalAction(actionName)

    override fun injectKey(keyCode: Int?, modifiersMask: Long, text: String?): Boolean =
        DroidLinkAccessibilityService.dispatchUniversalKey(keyCode, modifiersMask, text)
}

/**
 * `[FEAT-4]` Android Universal Control receiver module.
 * Handles `uc_edge_enter`, `uc_input`, `uc_edge_exit`, and `uc_state` over mTLS 1.3 with
 * zero Developer Options or `adb` required, driving the hardware-rendered floating cursor overlay
 * and native Accessibility gesture/key injection.
 */
class UniversalControlReceiver(
    private val context: Context,
    private val router: DroidLinkTransportRouter,
    private val inputSink: UniversalControlInputSink = AccessibilityUniversalControlSink,
    private val screenBoundsProvider: () -> Pair<Int, Int> = { resolveScreenDimensions(context) },
    private val onCrossEdgeClipboardSync: () -> Unit = {}
) : DroidLinkFeatureModule {

    override val handledTypes: Set<String> = setOf(
        MessageTypes.UC_EDGE_ENTER,
        MessageTypes.UC_INPUT,
        MessageTypes.UC_EDGE_EXIT,
        MessageTypes.UC_STATE
    )

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val _state = MutableStateFlow(UniversalControlState())
    val state: StateFlow<UniversalControlState> = _state.asStateFlow()

    @Volatile private var cursorSpeedScale: Double = 1.0
    @Volatile private var dragStartX: Float? = null
    @Volatile private var dragStartY: Float? = null
    @Volatile private var dragStartMs: Long = 0L
    @Volatile private var activePeerDeviceId: String? = null

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.UC_EDGE_ENTER -> {
                val payload = runCatching {
                    ProtocolCodec.decodePayload(envelope, UcEdgeEnterPayload.serializer())
                }.getOrNull() ?: return
                handleEdgeEnter(payload, fromDeviceId = envelope.deviceId)
            }

            MessageTypes.UC_INPUT -> {
                val payload = runCatching {
                    ProtocolCodec.decodePayload(envelope, UcInputPayload.serializer())
                }.getOrNull() ?: return
                handleInput(payload)
            }

            MessageTypes.UC_EDGE_EXIT -> {
                val payload = runCatching {
                    ProtocolCodec.decodePayload(envelope, UcEdgeExitPayload.serializer())
                }.getOrNull() ?: return
                releaseSession(
                    reason = payload.reason ?: "remote_exit",
                    notifyPeer = false
                )
            }

            MessageTypes.UC_STATE -> {
                val payload = runCatching {
                    ProtocolCodec.decodePayload(envelope, UcStatePayload.serializer())
                }.getOrNull() ?: return
                if (!payload.active && _state.value.active) {
                    releaseSession(reason = "state_inactive", notifyPeer = false)
                }
            }
        }
    }

    private suspend fun handleEdgeEnter(payload: UcEdgeEnterPayload, fromDeviceId: String) {
        val (w, h) = screenBoundsProvider()
        val (startX, startY) = UniversalControlCoordinateMapper.entryPoint(
            macEdge = payload.edge,
            normPosition = payload.normPosition,
            screenWidth = w,
            screenHeight = h
        )
        cursorSpeedScale = payload.cursorSpeedScale.coerceIn(0.25, 3.0)
        dragStartX = null
        dragStartY = null
        activePeerDeviceId = fromDeviceId

        _state.value = UniversalControlState(
            active = true,
            sessionId = payload.sessionId,
            arrangedEdge = payload.edge,
            cursorX = startX,
            cursorY = startY,
            isDragging = false,
            lastReason = "edge_enter"
        )
        inputSink.showCursor(startX, startY, dragging = false)
        onCrossEdgeClipboardSync()

        router.send(
            type = MessageTypes.UC_STATE,
            payload = UcStatePayload(
                sessionId = payload.sessionId,
                active = true,
                focusedDeviceId = router.localDeviceId,
                arrangedEdge = payload.edge
            ),
            serializer = UcStatePayload.serializer(),
            targetDeviceId = fromDeviceId
        )
    }

    private suspend fun handleInput(input: UcInputPayload) {
        val current = _state.value
        if (!current.active || (current.sessionId != null && current.sessionId != input.sessionId)) {
            return
        }

        // Global safety escape hotkey (`Ctrl+Option+Esc`) immediately releases cursor and cleans up overlay.
        if (input.eventKind.equals("key_down", ignoreCase = true) &&
            UniversalControlCoordinateMapper.isEscapeHotkey(input.keyCode, input.modifiersMask)
        ) {
            releaseSession(reason = "escape_hotkey", notifyPeer = true)
            return
        }

        val (w, h) = screenBoundsProvider()
        when (input.eventKind.lowercase()) {
            "move" -> {
                val scaledDx = input.dx * cursorSpeedScale
                val scaledDy = input.dy * cursorSpeedScale
                val exitNorm = UniversalControlCoordinateMapper.detectReturnEdgeExit(
                    macEdge = current.arrangedEdge,
                    currentX = current.cursorX,
                    currentY = current.cursorY,
                    dx = scaledDx,
                    dy = scaledDy,
                    screenWidth = w,
                    screenHeight = h
                )
                if (exitNorm != null && !current.isDragging) {
                    releaseSession(reason = "return_edge", normPosition = exitNorm, notifyPeer = true)
                    return
                }
                val nextX = UniversalControlCoordinateMapper.clampCoord(current.cursorX + scaledDx.toFloat(), w)
                val nextY = UniversalControlCoordinateMapper.clampCoord(current.cursorY + scaledDy.toFloat(), h)
                _state.value = current.copy(cursorX = nextX, cursorY = nextY)
                inputSink.updateCursor(nextX, nextY, dragging = current.isDragging)
            }

            "mouse_down" -> {
                when (input.button ?: 0) {
                    0 -> {
                        dragStartX = current.cursorX
                        dragStartY = current.cursorY
                        dragStartMs = System.currentTimeMillis()
                        _state.value = current.copy(isDragging = true)
                        inputSink.updateCursor(current.cursorX, current.cursorY, dragging = true)
                    }
                    1 -> inputSink.globalAction("back")
                    2 -> inputSink.globalAction("home")
                }
            }

            "mouse_up" -> {
                if ((input.button ?: 0) == 0) {
                    val sx = dragStartX ?: current.cursorX
                    val sy = dragStartY ?: current.cursorY
                    val elapsed = (System.currentTimeMillis() - dragStartMs).coerceIn(35L, 900L)
                    dragStartX = null
                    dragStartY = null
                    _state.value = current.copy(isDragging = false)
                    inputSink.updateCursor(current.cursorX, current.cursorY, dragging = false)

                    val distance = hypot((current.cursorX - sx).toDouble(), (current.cursorY - sy).toDouble())
                    if (distance < 14.0) {
                        inputSink.tap(current.cursorX, current.cursorY, elapsed.coerceIn(30L, 450L))
                    } else {
                        inputSink.drag(sx, sy, current.cursorX, current.cursorY, elapsed.coerceIn(70L, 900L))
                    }
                }
            }

            "scroll" -> {
                inputSink.scroll(
                    x = current.cursorX,
                    y = current.cursorY,
                    dx = (input.dx * 14.0).toFloat(),
                    dy = (input.dy * 14.0).toFloat()
                )
            }

            "key_down" -> {
                if (input.keyCode == UniversalControlCoordinateMapper.ESCAPE_VIRTUAL_KEYCODE) {
                    inputSink.globalAction("back")
                } else {
                    inputSink.injectKey(
                        keyCode = input.keyCode,
                        modifiersMask = input.modifiersMask,
                        text = input.text
                    )
                }
            }
        }
    }

    /**
     * Immediately hides the floating cursor overlay, clears drag state, and optionally informs macOS.
     */
    fun onDisconnected() {
        scope.launch {
            releaseSession(reason = "disconnect", notifyPeer = false)
        }
    }

    suspend fun releaseSession(
        reason: String,
        normPosition: Double = 0.5,
        notifyPeer: Boolean
    ) {
        val prev = _state.value
        dragStartX = null
        dragStartY = null
        inputSink.hideCursor()

        _state.value = UniversalControlState(
            active = false,
            sessionId = null,
            arrangedEdge = prev.arrangedEdge,
            cursorX = prev.cursorX,
            cursorY = prev.cursorY,
            isDragging = false,
            lastReason = reason
        )

        if (notifyPeer && prev.active && prev.sessionId != null) {
            val targetId = activePeerDeviceId
            runCatching {
                router.send(
                    type = MessageTypes.UC_EDGE_EXIT,
                    payload = UcEdgeExitPayload(
                        sessionId = prev.sessionId,
                        edge = prev.arrangedEdge,
                        normPosition = UniversalControlCoordinateMapper.clampNormalized(normPosition),
                        reason = reason
                    ),
                    serializer = UcEdgeExitPayload.serializer(),
                    targetDeviceId = targetId
                )
                router.send(
                    type = MessageTypes.UC_STATE,
                    payload = UcStatePayload(
                        sessionId = prev.sessionId,
                        active = false,
                        focusedDeviceId = targetId ?: "mac",
                        arrangedEdge = prev.arrangedEdge
                    ),
                    serializer = UcStatePayload.serializer(),
                    targetDeviceId = targetId
                )
            }
        }
        activePeerDeviceId = null
    }

    companion object {
        fun resolveScreenDimensions(context: Context): Pair<Int, Int> {
            val wm = context.getSystemService(Context.WINDOW_SERVICE) as? WindowManager
            if (wm != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val bounds = wm.currentWindowMetrics.bounds
                if (bounds.width() > 0 && bounds.height() > 0) {
                    return bounds.width() to bounds.height()
                }
            }
            val dm = context.resources.displayMetrics
            return dm.widthPixels.coerceAtLeast(1) to dm.heightPixels.coerceAtLeast(1)
        }
    }
}
