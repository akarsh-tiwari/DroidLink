package com.droidlink.app.input

import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.StandardCharsets
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.pow

/**
 * macOS Carbon/HIToolbox virtual key codes matching macOS `CGKeyCode`.
 */
object MacKeyCodes {
    const val KEY_A: Int = 0
    const val KEY_S: Int = 1
    const val KEY_Z: Int = 6
    const val KEY_X: Int = 7
    const val KEY_C: Int = 8
    const val KEY_V: Int = 9
    const val KEY_W: Int = 13
    const val KEY_T: Int = 17
    const val KEY_PLUS: Int = 24
    const val KEY_MINUS: Int = 27
    const val KEY_RETURN: Int = 36
    const val KEY_TAB: Int = 48
    const val KEY_SPACE: Int = 49
    const val KEY_DELETE: Int = 51
    const val KEY_ESCAPE: Int = 53
    const val KEY_LEFT_ARROW: Int = 123
    const val KEY_RIGHT_ARROW: Int = 124
    const val KEY_DOWN_ARROW: Int = 125
    const val KEY_UP_ARROW: Int = 126
}

/**
 * Compact modifier bitmask shared between Android and macOS TrackpadProtocol.
 */
object MacKeyModifiers {
    const val NONE: Int = 0
    const val SHIFT: Int = 1 shl 0
    const val CONTROL: Int = 1 shl 1
    const val OPTION: Int = 1 shl 2
    const val COMMAND: Int = 1 shl 3
}

/**
 * macOS `NX_KEYTYPE_*` media key constants for `NSEvent.otherEvent(.systemDefined)`.
 */
object MacMediaKeys {
    const val SOUND_UP: Int = 0
    const val SOUND_DOWN: Int = 1
    const val MUTE: Int = 7
    const val PLAY_PAUSE: Int = 16
    const val NEXT: Int = 17
    const val PREVIOUS: Int = 18
}

/**
 * Compact binary packet representation for sub-15ms trackpad & keyboard control over UDP or WebSocket fallback.
 */
sealed class TrackpadPacket {
    abstract val seq: Int

    data class Move(
        override val seq: Int,
        val dx: Float,
        val dy: Float,
        val flags: Int = 0
    ) : TrackpadPacket()

    data class LeftClick(
        override val seq: Int,
        val clickCount: Int = 1
    ) : TrackpadPacket()

    data class RightClick(
        override val seq: Int,
        val clickCount: Int = 1
    ) : TrackpadPacket()

    data class LeftDown(override val seq: Int) : TrackpadPacket()

    data class LeftUp(override val seq: Int) : TrackpadPacket()

    data class Scroll(
        override val seq: Int,
        val dx: Float,
        val dy: Float,
        val phase: Int = 0
    ) : TrackpadPacket()

    data class PinchZoom(
        override val seq: Int,
        val scaleDelta: Float
    ) : TrackpadPacket()

    data class KeyEvent(
        override val seq: Int,
        val macKeyCode: Int,
        val modifiersMask: Int,
        val isDown: Boolean
    ) : TrackpadPacket()

    data class UnicodeText(
        override val seq: Int,
        val text: String
    ) : TrackpadPacket()

    data class MediaKey(
        override val seq: Int,
        val nxKeyType: Int
    ) : TrackpadPacket()

    data class HeartbeatPing(
        override val seq: Int,
        val timestampMs: Long
    ) : TrackpadPacket()

    data class HeartbeatPong(
        override val seq: Int,
        val echoTimestampMs: Long
    ) : TrackpadPacket()
}

/**
 * Byte-for-byte compact binary encoder/decoder matching macOS `TrackpadBinaryCodec`.
 *
 * Wire format (big-endian):
 *   [0] magic = 0xD2
 *   [1] opCode (0x01..0x0C)
 *   [2..5] seq (Int32 BE)
 *   [6..] op-specific payload
 */
object TrackpadBinaryCodec {
    const val MAGIC: Byte = 0xD2.toByte()
    const val MAX_UNICODE_BYTES: Int = 512

    const val OP_MOVE: Byte = 0x01
    const val OP_LEFT_CLICK: Byte = 0x02
    const val OP_RIGHT_CLICK: Byte = 0x03
    const val OP_LEFT_DOWN: Byte = 0x04
    const val OP_LEFT_UP: Byte = 0x05
    const val OP_SCROLL: Byte = 0x06
    const val OP_PINCH_ZOOM: Byte = 0x07
    const val OP_KEY_EVENT: Byte = 0x08
    const val OP_UNICODE_TEXT: Byte = 0x09
    const val OP_MEDIA_KEY: Byte = 0x0A
    const val OP_HEARTBEAT_PING: Byte = 0x0B
    const val OP_HEARTBEAT_PONG: Byte = 0x0C

    fun encode(packet: TrackpadPacket): ByteArray {
        return when (packet) {
            is TrackpadPacket.Move -> ByteBuffer.allocate(15).order(ByteOrder.BIG_ENDIAN).apply {
                put(MAGIC)
                put(OP_MOVE)
                putInt(packet.seq)
                putFloat(packet.dx)
                putFloat(packet.dy)
                put(packet.flags.toByte())
            }.array()

            is TrackpadPacket.LeftClick -> ByteBuffer.allocate(7).order(ByteOrder.BIG_ENDIAN).apply {
                put(MAGIC)
                put(OP_LEFT_CLICK)
                putInt(packet.seq)
                put(packet.clickCount.coerceIn(1, 3).toByte())
            }.array()

            is TrackpadPacket.RightClick -> ByteBuffer.allocate(7).order(ByteOrder.BIG_ENDIAN).apply {
                put(MAGIC)
                put(OP_RIGHT_CLICK)
                putInt(packet.seq)
                put(packet.clickCount.coerceIn(1, 2).toByte())
            }.array()

            is TrackpadPacket.LeftDown -> ByteBuffer.allocate(6).order(ByteOrder.BIG_ENDIAN).apply {
                put(MAGIC)
                put(OP_LEFT_DOWN)
                putInt(packet.seq)
            }.array()

            is TrackpadPacket.LeftUp -> ByteBuffer.allocate(6).order(ByteOrder.BIG_ENDIAN).apply {
                put(MAGIC)
                put(OP_LEFT_UP)
                putInt(packet.seq)
            }.array()

            is TrackpadPacket.Scroll -> ByteBuffer.allocate(15).order(ByteOrder.BIG_ENDIAN).apply {
                put(MAGIC)
                put(OP_SCROLL)
                putInt(packet.seq)
                putFloat(packet.dx)
                putFloat(packet.dy)
                put(packet.phase.toByte())
            }.array()

            is TrackpadPacket.PinchZoom -> ByteBuffer.allocate(10).order(ByteOrder.BIG_ENDIAN).apply {
                put(MAGIC)
                put(OP_PINCH_ZOOM)
                putInt(packet.seq)
                putFloat(packet.scaleDelta)
            }.array()

            is TrackpadPacket.KeyEvent -> ByteBuffer.allocate(13).order(ByteOrder.BIG_ENDIAN).apply {
                put(MAGIC)
                put(OP_KEY_EVENT)
                putInt(packet.seq)
                putShort(packet.macKeyCode.toShort())
                putInt(packet.modifiersMask)
                put(if (packet.isDown) 1 else 0)
            }.array()

            is TrackpadPacket.UnicodeText -> {
                val utf8 = packet.text.toByteArray(StandardCharsets.UTF_8)
                val safeLen = utf8.size.coerceAtMost(MAX_UNICODE_BYTES)
                ByteBuffer.allocate(8 + safeLen).order(ByteOrder.BIG_ENDIAN).apply {
                    put(MAGIC)
                    put(OP_UNICODE_TEXT)
                    putInt(packet.seq)
                    putShort(safeLen.toShort())
                    put(utf8, 0, safeLen)
                }.array()
            }

            is TrackpadPacket.MediaKey -> ByteBuffer.allocate(8).order(ByteOrder.BIG_ENDIAN).apply {
                put(MAGIC)
                put(OP_MEDIA_KEY)
                putInt(packet.seq)
                putShort(packet.nxKeyType.toShort())
            }.array()

            is TrackpadPacket.HeartbeatPing -> ByteBuffer.allocate(14).order(ByteOrder.BIG_ENDIAN).apply {
                put(MAGIC)
                put(OP_HEARTBEAT_PING)
                putInt(packet.seq)
                putLong(packet.timestampMs)
            }.array()

            is TrackpadPacket.HeartbeatPong -> ByteBuffer.allocate(14).order(ByteOrder.BIG_ENDIAN).apply {
                put(MAGIC)
                put(OP_HEARTBEAT_PONG)
                putInt(packet.seq)
                putLong(packet.echoTimestampMs)
            }.array()
        }
    }

    fun decode(bytes: ByteArray): TrackpadPacket? {
        if (bytes.size < 6 || bytes[0] != MAGIC) return null
        val buf = ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN)
        buf.get() // magic
        val op = buf.get()
        val seq = buf.int

        return when (op) {
            OP_MOVE -> {
                if (bytes.size < 15) return null
                val dx = buf.float
                val dy = buf.float
                val flags = buf.get().toInt() and 0xFF
                if (!dx.isFinite() || !dy.isFinite()) return null
                TrackpadPacket.Move(seq, dx, dy, flags)
            }

            OP_LEFT_CLICK -> {
                if (bytes.size < 7) return null
                val clicks = (buf.get().toInt() and 0xFF).coerceIn(1, 3)
                TrackpadPacket.LeftClick(seq, clicks)
            }

            OP_RIGHT_CLICK -> {
                if (bytes.size < 7) return null
                val clicks = (buf.get().toInt() and 0xFF).coerceIn(1, 2)
                TrackpadPacket.RightClick(seq, clicks)
            }

            OP_LEFT_DOWN -> TrackpadPacket.LeftDown(seq)

            OP_LEFT_UP -> TrackpadPacket.LeftUp(seq)

            OP_SCROLL -> {
                if (bytes.size < 15) return null
                val dx = buf.float
                val dy = buf.float
                val phase = buf.get().toInt() and 0xFF
                if (!dx.isFinite() || !dy.isFinite()) return null
                TrackpadPacket.Scroll(seq, dx, dy, phase)
            }

            OP_PINCH_ZOOM -> {
                if (bytes.size < 10) return null
                val delta = buf.float
                if (!delta.isFinite()) return null
                TrackpadPacket.PinchZoom(seq, delta)
            }

            OP_KEY_EVENT -> {
                if (bytes.size < 13) return null
                val keyCode = buf.short.toInt() and 0xFFFF
                val mods = buf.int
                val isDown = buf.get().toInt() != 0
                TrackpadPacket.KeyEvent(seq, keyCode, mods, isDown)
            }

            OP_UNICODE_TEXT -> {
                if (bytes.size < 8) return null
                val len = buf.short.toInt() and 0xFFFF
                if (len > MAX_UNICODE_BYTES || bytes.size < 8 + len) return null
                val raw = ByteArray(len)
                buf.get(raw)
                TrackpadPacket.UnicodeText(seq, String(raw, StandardCharsets.UTF_8))
            }

            OP_MEDIA_KEY -> {
                if (bytes.size < 8) return null
                val nxKey = buf.short.toInt() and 0xFFFF
                TrackpadPacket.MediaKey(seq, nxKey)
            }

            OP_HEARTBEAT_PING -> {
                if (bytes.size < 14) return null
                TrackpadPacket.HeartbeatPing(seq, buf.long)
            }

            OP_HEARTBEAT_PONG -> {
                if (bytes.size < 14) return null
                TrackpadPacket.HeartbeatPong(seq, buf.long)
            }

            else -> null
        }
    }
}

/**
 * macOS-like non-linear pointer acceleration curve with sub-pixel precision.
 * Slow micro-movements (< 2 dp/frame) use precision gain (~0.75x) for pixel-exact targeting,
 * while fast flicks scale smoothly up to ~4.5x to cross large 4K/5K displays in one swipe.
 */
class PointerAccelerationCurve(
    @Volatile var sensitivity: Float = 1.35f,
    private val maxGainMultiplier: Float = 4.5f
) {
    fun transform(rawDxDp: Float, rawDyDp: Float, deltaTimeMs: Long): Pair<Float, Float> {
        val dt = deltaTimeMs.coerceIn(4L, 64L).toFloat()
        val distance = hypot(rawDxDp.toDouble(), rawDyDp.toDouble()).toFloat()
        if (distance < 0.01f) return 0f to 0f

        val velocityDpPerMs = distance / dt // typical slow: 0.08, medium: 0.4, fast flick: 2.0+
        val dynamicGain = when {
            velocityDpPerMs < 0.15f -> 0.75f
            else -> {
                val boosted = 0.75f + (velocityDpPerMs - 0.15f).toDouble().pow(1.32).toFloat() * 1.95f
                boosted.coerceAtMost(maxGainMultiplier)
            }
        }
        val scale = sensitivity.coerceIn(0.4f, 3.0f) * dynamicGain
        return (rawDxDp * scale) to (rawDyDp * scale)
    }
}

/**
 * Deterministic multi-touch trackpad gesture interpreter supporting:
 * - Single-finger cursor move (with pointer acceleration)
 * - Single-finger tap-to-click
 * - Double-tap-and-hold drag-and-drop
 * - Two-finger tap right-click
 * - Two-finger smooth scroll (natural or classic)
 * - Two-finger pinch-to-zoom
 */
class TrackpadGestureInterpreter(
    private val curve: PointerAccelerationCurve = PointerAccelerationCurve(),
    @Volatile var naturalScroll: Boolean = true,
    private val tapMaxDurationMs: Long = 220L,
    private val tapMaxTravelDp: Float = 10f,
    private val doubleTapWindowMs: Long = 280L
) {
    sealed class GestureAction {
        data class Move(val dx: Float, val dy: Float) : GestureAction()
        data class LeftClick(val count: Int = 1) : GestureAction()
        data object RightClick : GestureAction()
        data object DragStart : GestureAction()
        data object DragEnd : GestureAction()
        data class Scroll(val dx: Float, val dy: Float) : GestureAction()
        data class Pinch(val scaleDelta: Float) : GestureAction()
    }

    private var pointerCount = 0
    private var maxPointerCountInGesture = 0
    private var gestureStartMs = 0L
    private var lastMoveMs = 0L
    private var totalTravelDp = 0f
    private var lastSingleTapReleaseMs = 0L
    private var isDragging = false

    fun onGestureStart(initialPointerCount: Int, nowMs: Long): List<GestureAction> {
        pointerCount = initialPointerCount
        maxPointerCountInGesture = initialPointerCount
        gestureStartMs = nowMs
        lastMoveMs = nowMs
        totalTravelDp = 0f

        if (initialPointerCount == 1 && (nowMs - lastSingleTapReleaseMs) <= doubleTapWindowMs) {
            isDragging = true
            return listOf(GestureAction.DragStart)
        }
        return emptyList()
    }

    fun onPointerCountChanged(newPointerCount: Int) {
        pointerCount = newPointerCount
        if (newPointerCount > maxPointerCountInGesture) {
            maxPointerCountInGesture = newPointerCount
        }
    }

    fun onSingleFingerMove(dxDp: Float, dyDp: Float, nowMs: Long): List<GestureAction> {
        val dt = (nowMs - lastMoveMs).coerceAtLeast(4L)
        lastMoveMs = nowMs
        totalTravelDp += hypot(dxDp.toDouble(), dyDp.toDouble()).toFloat()

        val (accelDx, accelDy) = curve.transform(dxDp, dyDp, dt)
        return if (abs(accelDx) > 0.001f || abs(accelDy) > 0.001f) {
            listOf(GestureAction.Move(accelDx, accelDy))
        } else {
            emptyList()
        }
    }

    fun onTwoFingerTransform(panDxDp: Float, panDyDp: Float, zoomFactor: Float, nowMs: Long): List<GestureAction> {
        lastMoveMs = nowMs
        totalTravelDp += hypot(panDxDp.toDouble(), panDyDp.toDouble()).toFloat()
        val actions = mutableListOf<GestureAction>()

        val zoomDelta = zoomFactor - 1.0f
        if (abs(zoomDelta) >= 0.015f) {
            actions.add(GestureAction.Pinch(zoomDelta))
        }

        if (abs(panDxDp) > 0.25f || abs(panDyDp) > 0.25f) {
            val dir = if (naturalScroll) 1f else -1f
            actions.add(GestureAction.Scroll(panDxDp * dir * 2.2f, panDyDp * dir * 2.2f))
        }
        return actions
    }

    fun onGestureEnd(nowMs: Long): List<GestureAction> {
        val duration = (nowMs - gestureStartMs).coerceAtLeast(0L)
        val actions = mutableListOf<GestureAction>()

        if (isDragging) {
            isDragging = false
            actions.add(GestureAction.DragEnd)
            // Quick double-tap without drag travel acts as double-click
            if (duration <= tapMaxDurationMs && totalTravelDp <= tapMaxTravelDp) {
                actions.add(GestureAction.LeftClick(count = 2))
            }
            pointerCount = 0
            maxPointerCountInGesture = 0
            return actions
        }

        val isTap = duration <= tapMaxDurationMs && totalTravelDp <= tapMaxTravelDp
        if (isTap) {
            when (maxPointerCountInGesture) {
                1 -> {
                    lastSingleTapReleaseMs = nowMs
                    actions.add(GestureAction.LeftClick(count = 1))
                }
                2 -> {
                    actions.add(GestureAction.RightClick)
                }
            }
        }

        pointerCount = 0
        maxPointerCountInGesture = 0
        return actions
    }

    fun reset() {
        pointerCount = 0
        maxPointerCountInGesture = 0
        totalTravelDp = 0f
        isDragging = false
    }
}
