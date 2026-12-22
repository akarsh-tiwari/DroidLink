package com.droidlink.app.mirror

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.graphics.Path
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.droidlink.app.protocol.MirrorInputPayload
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.lang.ref.WeakReference
import kotlin.math.hypot

/**
 * Zero-ADB Remote Control AccessibilityService.
 * Translates normalized pointer, swipe, scroll, keyboard text, and system navigation
 * events from the paired macOS mirror window into native Android gestures and global actions
 * without requiring Developer Options or USB/Wireless Debugging.
 */
class DroidLinkAccessibilityService : AccessibilityService() {

    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var activeDragStartX: Float? = null

    @Volatile
    private var activeDragStartY: Float? = null

    @Volatile
    private var activeDragStartMs: Long = 0L

    override fun onServiceConnected() {
        super.onServiceConnected()
        instanceRef = WeakReference(this)
        _isConnected.value = true
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // No continuous scraping needed; service acts strictly on explicit remote control commands.
    }

    override fun onInterrupt() {
        // Nothing to tear down on interrupt.
    }

    override fun onDestroy() {
        if (instanceRef.get() === this) {
            instanceRef = WeakReference(null)
        }
        _isConnected.value = false
        super.onDestroy()
    }

    fun executeInput(input: MirrorInputPayload): Boolean {
        when (input.action.lowercase()) {
            "tap" -> {
                val (x, y) = toScreenCoords(input.normX, input.normY)
                return dispatchSingleTap(x, y, input.durationMs.coerceIn(25L, 400L))
            }

            "touch_down" -> {
                val (x, y) = toScreenCoords(input.normX, input.normY)
                activeDragStartX = x
                activeDragStartY = y
                activeDragStartMs = System.currentTimeMillis()
                return true
            }

            "touch_move" -> {
                // Accumulated until touch_up to dispatch a single smooth hardware gesture
                return true
            }

            "touch_up" -> {
                val (endX, endY) = toScreenCoords(input.normX, input.normY)
                val startX = activeDragStartX ?: endX
                val startY = activeDragStartY ?: endY
                val elapsed = (System.currentTimeMillis() - activeDragStartMs).coerceIn(40L, 1200L)
                activeDragStartX = null
                activeDragStartY = null
                return if (hypot((endX - startX).toDouble(), (endY - startY).toDouble()) < 14.0) {
                    dispatchSingleTap(endX, endY, elapsed.coerceIn(30L, 500L))
                } else {
                    dispatchSwipe(startX, startY, endX, endY, elapsed.coerceIn(60L, 900L))
                }
            }

            "swipe" -> {
                val (startX, startY) = toScreenCoords(input.normX, input.normY)
                val (endX, endY) = toScreenCoords(
                    input.endNormX ?: input.normX,
                    input.endNormY ?: input.normY
                )
                return dispatchSwipe(startX, startY, endX, endY, input.durationMs.coerceIn(60L, 1000L))
            }

            "scroll" -> {
                val (cx, cy) = toScreenCoords(
                    if (input.normX in 0.01..0.99) input.normX else 0.5,
                    if (input.normY in 0.01..0.99) input.normY else 0.5
                )
                val (w, h) = screenDimensions()
                val dx = (input.deltaX * w * 0.25).toFloat().coerceIn(-w * 0.4f, w * 0.4f)
                val dy = (input.deltaY * h * 0.25).toFloat().coerceIn(-h * 0.4f, h * 0.4f)
                val endX = (cx + dx).coerceIn(8f, (w - 8).toFloat())
                val endY = (cy + dy).coerceIn(8f, (h - 8).toFloat())
                return dispatchSwipe(cx, cy, endX, endY, input.durationMs.coerceIn(70L, 280L))
            }

            "global_action" -> {
                val actionId = when (input.globalAction?.lowercase()) {
                    "back" -> GLOBAL_ACTION_BACK
                    "home" -> GLOBAL_ACTION_HOME
                    "recents", "overview" -> GLOBAL_ACTION_RECENTS
                    "notifications" -> GLOBAL_ACTION_NOTIFICATIONS
                    "quick_settings" -> GLOBAL_ACTION_QUICK_SETTINGS
                    "power_dialog" -> GLOBAL_ACTION_POWER_DIALOG
                    "lock" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) GLOBAL_ACTION_LOCK_SCREEN else GLOBAL_ACTION_HOME
                    "screenshot" -> if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) GLOBAL_ACTION_TAKE_SCREENSHOT else return false
                    else -> return false
                }
                mainHandler.post { performGlobalAction(actionId) }
                return true
            }

            "text", "key" -> {
                val text = input.text ?: return false
                mainHandler.post { injectTextIntoFocusedNode(text) }
                return true
            }

            else -> return false
        }
    }

    private fun screenDimensions(): Pair<Int, Int> {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.currentWindowMetrics.bounds
            bounds.width().coerceAtLeast(1) to bounds.height().coerceAtLeast(1)
        } else {
            val dm = resources.displayMetrics
            dm.widthPixels.coerceAtLeast(1) to dm.heightPixels.coerceAtLeast(1)
        }
    }

    private fun toScreenCoords(normX: Double, normY: Double): Pair<Float, Float> {
        val (w, h) = screenDimensions()
        val x = (normX.coerceIn(0.0, 1.0) * (w - 1)).toFloat()
        val y = (normY.coerceIn(0.0, 1.0) * (h - 1)).toFloat()
        return x to y
    }

    private fun dispatchSingleTap(x: Float, y: Float, durationMs: Long): Boolean {
        val path = Path().apply { moveTo(x, y) }
        val stroke = GestureDescription.StrokeDescription(path, 0L, durationMs)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        mainHandler.post { dispatchGesture(gesture, null, null) }
        return true
    }

    private fun dispatchSwipe(x1: Float, y1: Float, x2: Float, y2: Float, durationMs: Long): Boolean {
        val path = Path().apply {
            moveTo(x1, y1)
            lineTo(x2, y2)
        }
        val stroke = GestureDescription.StrokeDescription(path, 0L, durationMs)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        mainHandler.post { dispatchGesture(gesture, null, null) }
        return true
    }

    private fun injectTextIntoFocusedNode(incomingText: String) {
        val root = rootInActiveWindow ?: return
        val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            ?: findFirstEditableNode(root)
            ?: return

        if (incomingText == "\n" || incomingText == "\r") {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                focused.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
            }
            return
        }

        val current = focused.text?.toString().orEmpty()
        val updated = if (incomingText == "\b") {
            if (current.isNotEmpty()) current.dropLast(1) else ""
        } else {
            current + incomingText
        }
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, updated)
        }
        focused.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }

    private fun findFirstEditableNode(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        if (node.isEditable && node.isFocusable) return node
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val match = findFirstEditableNode(child)
            if (match != null) return match
        }
        return null
    }

    companion object {
        @Volatile
        private var instanceRef: WeakReference<DroidLinkAccessibilityService?> = WeakReference(null)

        private val _isConnected = MutableStateFlow(false)
        val isConnected: StateFlow<Boolean> = _isConnected.asStateFlow()

        fun handleMirrorInput(input: MirrorInputPayload): Boolean {
            return instanceRef.get()?.executeInput(input) ?: false
        }
    }
}
