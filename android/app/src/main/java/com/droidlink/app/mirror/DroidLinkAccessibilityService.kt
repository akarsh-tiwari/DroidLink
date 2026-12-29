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
        // Nothing to tear down on interrupt.
    }

    override fun onDestroy() {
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
    }
}
