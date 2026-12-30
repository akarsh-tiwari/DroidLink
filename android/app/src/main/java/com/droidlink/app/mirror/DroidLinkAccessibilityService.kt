package com.droidlink.app.mirror

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.droidlink.app.productivity.BrowserHandoffUrlGuard
import com.droidlink.app.protocol.MirrorInputPayload
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.lang.ref.WeakReference
import kotlin.math.hypot

/**
 * Zero-ADB Remote Control AccessibilityService + opt-in v3.1.0 hooks:
 * - Translates normalized pointer, swipe, scroll, keyboard text, and system navigation
 *   events from the paired macOS mirror window into native Android gestures and global actions.
 * - `[FEAT-4]` Hardware-accelerated floating Universal Control cursor overlay (`TYPE_ACCESSIBILITY_OVERLAY`)
 *   and key/gesture dispatch without requiring `adb` or `SYSTEM_ALERT_WINDOW`.
 * - `[FEAT-18]` Reports top-window package changes to Privacy Shield (only when enabled).
 * - `[FIX-5]` Supports opt-in background clipboard copy trigger on Android 12–15 when enabled.
 * - `[FEAT-19]` Reads active browser URL bar for 1-tap Browser Tab Handoff (strictly opt-in).
 */
class DroidLinkAccessibilityService : AccessibilityService() {

    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var activeDragStartX: Float? = null

    @Volatile
    private var activeDragStartY: Float? = null

    @Volatile
    private var activeDragStartMs: Long = 0L

    @Volatile
    private var lastObservedPackage: String? = null

    @Volatile
    private var lastClipboardTriggerMs: Long = 0L

    @Volatile
    private var lastObservedUrl: String? = null

    private var cursorOverlayView: UniversalCursorOverlayView? = null
    private var cursorLayoutParams: WindowManager.LayoutParams? = null

    override fun onServiceConnected() {
        super.onServiceConnected()
        instanceRef = WeakReference(this)
        _isConnected.value = true
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return
        val pkg = event.packageName?.toString()?.trim()?.takeIf { it.isNotEmpty() }

        when (event.eventType) {
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> {
                if (pkg != null && pkg != lastObservedPackage) {
                    lastObservedPackage = pkg
                    _foregroundPackage.value = pkg
                    if (optInPrivacyShieldEnabled) {
                        onForegroundPackageChanged?.invoke(pkg)
                    }
                }
                if (optInBrowserTabHandoffEnabled && pkg != null && pkg in KNOWN_BROWSER_PACKAGES) {
                    extractAndNotifyBrowserUrl(pkg)
                }
            }

            AccessibilityEvent.TYPE_VIEW_CLICKED -> {
                if (optInBackgroundClipboardSyncEnabled) {
                    val label = buildString {
                        event.text?.forEach { append(it).append(' ') }
                        event.contentDescription?.let { append(it) }
                    }.lowercase()
                    if (label.contains("copy")) {
                        val now = System.currentTimeMillis()
                        if (now - lastClipboardTriggerMs >= 600L) {
                            lastClipboardTriggerMs = now
                            mainHandler.postDelayed({
                                onBackgroundClipboardCopyHint?.invoke(pkg)
                            }, 180L)
                        }
                    }
                }
            }

            AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED -> {
                if (optInBrowserTabHandoffEnabled && pkg != null && pkg in KNOWN_BROWSER_PACKAGES) {
                    extractAndNotifyBrowserUrl(pkg)
                }
            }
        }
    }

    override fun onInterrupt() {
        removeUniversalCursorOverlay()
    }

    override fun onDestroy() {
        removeUniversalCursorOverlay()
        if (instanceRef.get() === this) {
            instanceRef = WeakReference(null)
        }
        _isConnected.value = false
        super.onDestroy()
    }

    private fun extractAndNotifyBrowserUrl(packageName: String) {
        val root = rootInActiveWindow ?: return
        val urlBarIds = BROWSER_URL_BAR_IDS[packageName] ?: return
        for (resId in urlBarIds) {
            val nodes = runCatching { root.findAccessibilityNodeInfosByViewId(resId) }.getOrNull()
            val candidate = nodes?.firstOrNull()?.text?.toString()?.trim()
            if (!candidate.isNullOrEmpty()) {
                val withScheme = if (candidate.startsWith("http://") || candidate.startsWith("https://")) {
                    candidate
                } else if (candidate.contains('.') && !candidate.contains(' ')) {
                    "https://$candidate"
                } else {
                    null
                }
                val cleanUrl = BrowserHandoffUrlGuard.sanitizeHttpUrl(withScheme)
                if (cleanUrl != null && cleanUrl != lastObservedUrl) {
                    lastObservedUrl = cleanUrl
                    onBrowserUrlObserved?.invoke(cleanUrl, packageName)
                }
                return
            }
        }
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

    private fun injectTextIntoFocusedNode(incomingText: String): Boolean {
        val root = rootInActiveWindow ?: return false
        val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            ?: findFirstEditableNode(root)
            ?: return false
        return injectTextIntoNode(focused, incomingText)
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
        private const val TAG = "DroidLinkAccessibility"

        @Volatile
        private var instanceRef: WeakReference<DroidLinkAccessibilityService?> = WeakReference(null)

        /**
         * Safely computes the next text buffer & cursor offset for remote text injection,
         * honoring hint-text state, active selection range, and backspace semantics.
         */
        internal fun computeTextEdit(
            rawText: String,
            isShowingHint: Boolean,
            selectionStart: Int,
            selectionEnd: Int,
            incomingText: String
        ): Pair<String, Int> {
            val current = if (isShowingHint) "" else rawText
            val hasValidSelection = !isShowingHint &&
                selectionStart in 0..current.length &&
                selectionEnd in 0..current.length

            if (hasValidSelection) {
                val start = minOf(selectionStart, selectionEnd)
                val end = maxOf(selectionStart, selectionEnd)
                return if (incomingText == "\b") {
                    when {
                        end > start -> current.removeRange(start, end) to start
                        start > 0 -> current.removeRange(start - 1, start) to (start - 1)
                        else -> current to 0
                    }
                } else {
                    val updated = buildString(current.length - (end - start) + incomingText.length) {
                        append(current, 0, start)
                        append(incomingText)
                        append(current, end, current.length)
                    }
                    updated to (start + incomingText.length)
                }
            }

            return if (incomingText == "\b") {
                val updated = if (current.isNotEmpty()) current.dropLast(1) else ""
                updated to updated.length
            } else {
                val updated = current + incomingText
                updated to updated.length
            }
        }

        /**
         * Injects [incomingText] into [focused] with hint-text awareness, cursor selection
         * replacement, cursor advancement (`ACTION_SET_SELECTION`), `ACTION_IME_ENTER`, and
         * protection against OEM-masked password bullets (`•`, `●`, `*`).
         */
        internal fun injectTextIntoNode(
            focused: AccessibilityNodeInfo,
            incomingText: String
        ): Boolean {
            if (incomingText == "\n" || incomingText == "\r") {
                return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    focused.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
                } else {
                    false
                }
            }

            val rawText = focused.text?.toString().orEmpty()
            val isShowingHint = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && focused.isShowingHintText

            if (focused.isPassword && !isShowingHint) {
                val looksMasked = rawText.any { ch -> ch == '\u2022' || ch == '\u25CF' || ch == '*' }
                if (looksMasked) {
                    Log.w(
                        TAG,
                        "Refusing ACTION_SET_TEXT on OEM-masked password field to avoid corrupting masked input."
                    )
                    return false
                }
            }

            val (updated, newCursor) = computeTextEdit(
                rawText = rawText,
                isShowingHint = isShowingHint,
                selectionStart = focused.textSelectionStart,
                selectionEnd = focused.textSelectionEnd,
                incomingText = incomingText
            )

            val setTextArgs = Bundle().apply {
                putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, updated)
            }
            val setOk = focused.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, setTextArgs)

            val selectionArgs = Bundle().apply {
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, newCursor)
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, newCursor)
            }
            focused.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, selectionArgs)
            return setOk
        }

        private val _isConnected = MutableStateFlow(false)
        val isConnected: StateFlow<Boolean> = _isConnected.asStateFlow()

        private val _foregroundPackage = MutableStateFlow<String?>(null)
        val foregroundPackage: StateFlow<String?> = _foregroundPackage.asStateFlow()

        @Volatile var optInPrivacyShieldEnabled: Boolean = true
        @Volatile var optInBackgroundClipboardSyncEnabled: Boolean = false
        @Volatile var optInBrowserTabHandoffEnabled: Boolean = false

        @Volatile var onForegroundPackageChanged: ((packageName: String) -> Unit)? = null
        @Volatile var onBackgroundClipboardCopyHint: ((packageName: String?) -> Unit)? = null
        @Volatile var onBrowserUrlObserved: ((url: String, browserPackage: String) -> Unit)? = null

        private val KNOWN_BROWSER_PACKAGES: Set<String> = setOf(
            "com.android.chrome",
            "com.chrome.beta",
            "com.brave.browser",
            "org.mozilla.firefox",
            "com.microsoft.emmx",
            "com.sec.android.app.sbrowser",
            "com.opera.browser",
            "com.vivaldi.browser",
            "com.duckduckgo.mobile.android"
        )

        private val BROWSER_URL_BAR_IDS: Map<String, List<String>> = mapOf(
            "com.android.chrome" to listOf("com.android.chrome:id/url_bar"),
            "com.chrome.beta" to listOf("com.chrome.beta:id/url_bar"),
            "com.brave.browser" to listOf("com.brave.browser:id/url_bar"),
            "org.mozilla.firefox" to listOf("org.mozilla.firefox:id/mozac_browser_toolbar_url_view"),
            "com.microsoft.emmx" to listOf("com.microsoft.emmx:id/url_bar"),
            "com.sec.android.app.sbrowser" to listOf("com.sec.android.app.sbrowser:id/location_bar_edit_text"),
            "com.opera.browser" to listOf("com.opera.browser:id/url_field"),
            "com.vivaldi.browser" to listOf("com.vivaldi.browser:id/url_bar"),
            "com.duckduckgo.mobile.android" to listOf("com.duckduckgo.mobile.android:id/omnibarTextInput")
        )

        fun handleMirrorInput(input: MirrorInputPayload): Boolean {
            return instanceRef.get()?.executeInput(input) ?: false
        }

        fun showUniversalCursor(x: Float, y: Float, dragging: Boolean = false): Boolean {
            val svc = instanceRef.get() ?: return false
            svc.showOrMoveUniversalCursor(x, y, dragging)
            return true
        }

        fun updateUniversalCursor(x: Float, y: Float, dragging: Boolean = false): Boolean {
            val svc = instanceRef.get() ?: return false
            svc.showOrMoveUniversalCursor(x, y, dragging)
            return true
        }

        fun hideUniversalCursor() {
            instanceRef.get()?.removeUniversalCursorOverlay()
        }

        fun dispatchUniversalTap(x: Float, y: Float, durationMs: Long = 45L): Boolean {
            val svc = instanceRef.get() ?: return false
            return svc.dispatchSingleTap(x, y, durationMs.coerceIn(25L, 500L))
        }

        fun dispatchUniversalDrag(
            x1: Float,
            y1: Float,
            x2: Float,
            y2: Float,
            durationMs: Long = 160L
        ): Boolean {
            val svc = instanceRef.get() ?: return false
            return svc.dispatchSwipe(x1, y1, x2, y2, durationMs.coerceIn(60L, 1000L))
        }

        fun dispatchUniversalScroll(x: Float, y: Float, dx: Float, dy: Float): Boolean {
            val svc = instanceRef.get() ?: return false
            return svc.executeUniversalScroll(x, y, dx, dy)
        }

        fun dispatchUniversalGlobalAction(actionName: String): Boolean {
            val svc = instanceRef.get() ?: return false
            return svc.executeGlobalActionByName(actionName)
        }

        fun dispatchUniversalKey(keyCode: Int?, modifiersMask: Long, text: String?): Boolean {
            val svc = instanceRef.get() ?: return false
            return svc.executeUniversalKey(keyCode, modifiersMask, text)
        }
    }

    internal fun showOrMoveUniversalCursor(x: Float, y: Float, dragging: Boolean) {
        mainHandler.post {
            val wm = getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return@post
            val density = resources.displayMetrics.density.coerceAtLeast(1f)
            val sizePx = (36f * density).toInt().coerceAtLeast(36)

            val existingView = cursorOverlayView
            val existingParams = cursorLayoutParams
            if (existingView == null || existingParams == null) {
                val view = UniversalCursorOverlayView(this).apply {
                    setLayerType(View.LAYER_TYPE_HARDWARE, null)
                    isDraggingState = dragging
                }
                val params = WindowManager.LayoutParams(
                    sizePx,
                    sizePx,
                    WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                        WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
                    PixelFormat.TRANSLUCENT
                ).apply {
                    gravity = Gravity.TOP or Gravity.START
                    this.x = x.toInt()
                    this.y = y.toInt()
                }
                runCatching {
                    wm.addView(view, params)
                    cursorOverlayView = view
                    cursorLayoutParams = params
                }
            } else {
                existingParams.x = x.toInt()
                existingParams.y = y.toInt()
                existingView.isDraggingState = dragging
                runCatching { wm.updateViewLayout(existingView, existingParams) }
            }
        }
    }

    internal fun removeUniversalCursorOverlay() {
        mainHandler.post {
            val view = cursorOverlayView ?: return@post
            cursorOverlayView = null
            cursorLayoutParams = null
            val wm = getSystemService(Context.WINDOW_SERVICE) as? WindowManager
            runCatching { wm?.removeViewImmediate(view) }
        }
    }

    private fun executeUniversalScroll(x: Float, y: Float, dx: Float, dy: Float): Boolean {
        val (w, h) = screenDimensions()
        val startX = x.coerceIn(12f, (w - 12).coerceAtLeast(12).toFloat())
        val startY = y.coerceIn(12f, (h - 12).coerceAtLeast(12).toFloat())
        val clampedDx = dx.coerceIn(-w * 0.35f, w * 0.35f)
        val clampedDy = dy.coerceIn(-h * 0.35f, h * 0.35f)
        val endX = (startX + clampedDx).coerceIn(8f, (w - 8).coerceAtLeast(8).toFloat())
        val endY = (startY + clampedDy).coerceIn(8f, (h - 8).coerceAtLeast(8).toFloat())
        return dispatchSwipe(startX, startY, endX, endY, 130L)
    }

    private fun executeGlobalActionByName(actionName: String): Boolean {
        val actionId = when (actionName.lowercase()) {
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

    private fun executeUniversalKey(keyCode: Int?, modifiersMask: Long, text: String?): Boolean {
        val commandOrControl = (modifiersMask and ((1L shl 1) or (1L shl 3))) != 0L
        if (commandOrControl && !text.isNullOrEmpty()) {
            val shortcut = text.lowercase()
            mainHandler.post {
                val root = rootInActiveWindow ?: return@post
                val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
                    ?: findFirstEditableNode(root)
                    ?: return@post
                when (shortcut) {
                    "c" -> focused.performAction(AccessibilityNodeInfo.ACTION_COPY)
                    "v" -> focused.performAction(AccessibilityNodeInfo.ACTION_PASTE)
                    "x" -> focused.performAction(AccessibilityNodeInfo.ACTION_CUT)
                    "a" -> {
                        val len = focused.text?.length ?: 0
                        val args = Bundle().apply {
                            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, 0)
                            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, len)
                        }
                        focused.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, args)
                    }
                }
            }
            return true
        }

        val resolvedText = when (keyCode) {
            36, 76 -> "\n" // Return / Enter
            51 -> "\b"     // Backspace / Delete
            48 -> "\t"     // Tab
            53 -> {
                mainHandler.post { performGlobalAction(GLOBAL_ACTION_BACK) }
                return true
            }
            else -> text
        } ?: return false

        if (resolvedText.isEmpty()) return false
        mainHandler.post { injectTextIntoFocusedNode(resolvedText) }
        return true
    }

    private class UniversalCursorOverlayView(context: Context) : View(context) {
        var isDraggingState: Boolean = false
            set(value) {
                if (field != value) {
                    field = value
                    invalidate()
                }
            }

        private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
            color = Color.parseColor("#0B0F17")
        }

        private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 2.5f
            strokeJoin = Paint.Join.ROUND
            color = Color.WHITE
        }

        private val haloPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 2.0f
            color = Color.parseColor("#38BDF8")
        }

        private val pointerPath = Path()

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val d = resources.displayMetrics.density.coerceAtLeast(1f)
            haloPaint.color = if (isDraggingState) {
                Color.parseColor("#10B981")
            } else {
                Color.parseColor("#38BDF8")
            }
            haloPaint.alpha = if (isDraggingState) 230 else 170
            canvas.drawCircle(6f * d, 6f * d, 4.5f * d, haloPaint)

            pointerPath.reset()
            pointerPath.moveTo(2f * d, 2f * d)
            pointerPath.lineTo(2f * d, 22f * d)
            pointerPath.lineTo(7.5f * d, 17f * d)
            pointerPath.lineTo(11.5f * d, 25f * d)
            pointerPath.lineTo(14.5f * d, 23.5f * d)
            pointerPath.lineTo(10.5f * d, 15.5f * d)
            pointerPath.lineTo(17.5f * d, 15.5f * d)
            pointerPath.close()

            canvas.drawPath(pointerPath, fillPaint)
            canvas.drawPath(pointerPath, strokePaint)
        }
    }
}
