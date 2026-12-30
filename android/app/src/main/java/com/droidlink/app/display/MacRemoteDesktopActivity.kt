// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.display

import android.annotation.SuppressLint
import android.content.Intent
import android.os.Bundle
import android.view.KeyEvent as AndroidKeyEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroidSize
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material.icons.filled.DesktopMac
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Keyboard
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Mouse
import androidx.compose.material.icons.filled.TouchApp
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.filled.VolumeOff
import androidx.compose.material.icons.filled.VolumeUp
import androidx.compose.material.icons.filled.ZoomIn
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.droidlink.app.audio.ReverseAudioPlayer
import com.droidlink.app.audio.ReverseAudioUiState
import com.droidlink.app.input.MacKeyCodes
import com.droidlink.app.input.MacKeyModifiers
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.R
import kotlin.math.abs
import kotlin.math.hypot

private val RemoteObsidianDarkScheme = darkColorScheme(
    primary = Color(0xFF38BDF8),
    secondary = Color(0xFF10B981),
    background = Color(0xFF0B0F17),
    surface = Color(0xFF131A26),
    surfaceVariant = Color(0xFF1E293B),
    onBackground = Color(0xFFF8FAFC),
    onSurface = Color(0xFFF8FAFC),
    onSurfaceVariant = Color(0xFF94A3B8),
    error = Color(0xFFFB7185)
)

private val RemoteAlabasterLightScheme = lightColorScheme(
    primary = Color(0xFF0284C7),
    secondary = Color(0xFF059669),
    background = Color(0xFFF8FAFC),
    surface = Color(0xFFFFFFFF),
    surfaceVariant = Color(0xFFE2E8F0),
    onBackground = Color(0xFF0F172A),
    onSurface = Color(0xFF0F172A),
    onSurfaceVariant = Color(0xFF475569),
    error = Color(0xFFE11D48)
)

/**
 * `[FEAT-23]` Fullscreen edge-to-edge immersive Mac Remote Desktop & Headless Mac mini client.
 *
 * Decodes `DLE3` H.265/HEVC (H.264 auto-fallback) frames over pinned mTLS 1.3 (`:47930`)
 * directly onto a hardware `SurfaceView`, supporting Trackpad Mode, Direct Touch Mode,
 * 1.0x–5.0x pinch-to-zoom viewport pan, sticky macOS modifiers, soft keyboard IME capture,
 * Privacy Curtain, and Reverse Audio streaming.
 */
class MacRemoteDesktopActivity : ComponentActivity() {

    private lateinit var remoteModule: MacRemoteDesktopModule
    private lateinit var reverseAudioPlayer: ReverseAudioPlayer

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        enterImmersiveMode()

        val repo = MacConnectApplication.repository(this)
        val bridge = repo.v2Bridge
        remoteModule = bridge.macRemoteDesktop
        reverseAudioPlayer = bridge.reverseAudioPlayer

        applyLaunchIntent(intent, repo.connectionState.value.activeMac?.deviceId)

        setContent {
            val useDark = isSystemInDarkTheme()
            MaterialTheme(
                colorScheme = if (useDark) RemoteObsidianDarkScheme else RemoteAlabasterLightScheme
            ) {
                val state by remoteModule.state.collectAsStateWithLifecycle()
                val audioState by reverseAudioPlayer.uiState.collectAsStateWithLifecycle()

                MacRemoteDesktopWorkstationScreen(
                    state = state,
                    audioState = audioState,
                    onSurfaceReady = { surface -> remoteModule.attachSurfaceAndStartDecoder(surface) },
                    onSurfaceDestroyed = { remoteModule.detachSurface() },
                    onSetInputMode = { remoteModule.setInputMode(it) },
                    onTrackpadMove = { dx, dy, dt -> remoteModule.sendTrackpadMove(dx, dy, dt) },
                    onDirectTouch = { action, nx, ny, btn -> remoteModule.sendDirectTouch(action, nx, ny, btn) },
                    onMouseClick = { btn, count -> remoteModule.sendMouseClick(btn, count) },
                    onMouseButton = { btn, down -> remoteModule.sendMouseButton(btn, down) },
                    onToggleDragLock = { remoteModule.setDragLock(!state.modifiers.dragLocked) },
                    onScroll = { dx, dy -> remoteModule.sendTwoFingerScroll(dx, dy) },
                    onToggleModifier = { remoteModule.toggleModifier(it) },
                    onSendKeyCombo = { code, extra -> remoteModule.sendKeyCombo(code, extra) },
                    onSpotlight = { remoteModule.sendQuickActionSpotlight() },
                    onAppSwitcher = { remoteModule.sendQuickActionAppSwitcher() },
                    onAndroidKeyCode = { remoteModule.handleAndroidKeyCode(it) },
                    onSoftKeyboardText = { remoteModule.sendSoftKeyboardText(it) },
                    onToggleReverseAudio = { remoteModule.toggleReverseAudio() },
                    onReconfigure = { mode, w, h, fps, hiDpi, curtain ->
                        remoteModule.reconfigureSession(
                            displayMode = mode,
                            width = w,
                            height = h,
                            fps = fps,
                            hiDpi = hiDpi,
                            privacyCurtainEnabled = curtain
                        )
                    },
                    onDisconnect = {
                        remoteModule.stopSession(notifyMac = true)
                        finish()
                    }
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (::remoteModule.isInitialized) {
            val activeMacId = MacConnectApplication.repository(this).connectionState.value.activeMac?.deviceId
            applyLaunchIntent(intent, activeMacId)
        }
    }

    private fun applyLaunchIntent(launchIntent: Intent?, targetDeviceId: String?) {
        val requestedMode = launchIntent?.getStringExtra(MacRemoteDesktopModule.EXTRA_DISPLAY_MODE)
        val hasCurtainExtra = launchIntent?.hasExtra(MacRemoteDesktopModule.EXTRA_PRIVACY_CURTAIN) == true
        val requestedCurtain = if (hasCurtainExtra) {
            launchIntent?.getBooleanExtra(MacRemoteDesktopModule.EXTRA_PRIVACY_CURTAIN, false) ?: false
        } else {
            null
        }
        val current = remoteModule.state.value
        if (!current.active && !current.connecting) {
            remoteModule.startSession(
                displayMode = requestedMode ?: current.displayMode,
                privacyCurtainEnabled = requestedCurtain ?: current.privacyCurtainEnabled,
                targetDeviceId = targetDeviceId
            )
        } else {
            val modeChanged = requestedMode != null && requestedMode != current.displayMode
            val curtainChanged = requestedCurtain != null && requestedCurtain != current.privacyCurtainEnabled
            if (modeChanged || curtainChanged) {
                remoteModule.reconfigureSession(
                    displayMode = requestedMode,
                    privacyCurtainEnabled = requestedCurtain
                )
            }
        }
    }

    override fun onDestroy() {
        if (::remoteModule.isInitialized) {
            remoteModule.detachSurface()
            if (isFinishing) {
                remoteModule.stopSession(notifyMac = true)
            }
        }
        super.onDestroy()
    }

    private fun enterImmersiveMode() {
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        controller.hide(WindowInsetsCompat.Type.systemBars())
    }
}

@SuppressLint("ClickableViewAccessibility")
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MacRemoteDesktopWorkstationScreen(
    state: MacRemoteDesktopUiState,
    audioState: ReverseAudioUiState,
    onSurfaceReady: (android.view.Surface) -> Unit,
    onSurfaceDestroyed: () -> Unit,
    onSetInputMode: (RemoteInputMode) -> Unit,
    onTrackpadMove: (Float, Float, Long) -> Unit,
    onDirectTouch: (String, Double, Double, Int) -> Unit,
    onMouseClick: (Int, Int) -> Unit,
    onMouseButton: (Int, Boolean) -> Unit,
    onToggleDragLock: () -> Unit,
    onScroll: (Double, Double) -> Unit,
    onToggleModifier: (Int) -> Unit,
    onSendKeyCombo: (Int, Int) -> Unit,
    onSpotlight: () -> Unit,
    onAppSwitcher: () -> Unit,
    onAndroidKeyCode: (Int) -> Boolean,
    onSoftKeyboardText: (String) -> Unit,
    onToggleReverseAudio: () -> Unit,
    onReconfigure: (String, Int, Int, Int, Boolean, Boolean) -> Unit,
    onDisconnect: () -> Unit
) {
    val density = LocalDensity.current
    val keyboardController = LocalSoftwareKeyboardController.current

    val viewport = remember { RemoteWorkstationViewport(minScale = 1.0f, maxScale = 5.0f) }
    var viewportScale by remember { mutableFloatStateOf(1.0f) }
    var viewportPanX by remember { mutableFloatStateOf(0.0f) }
    var viewportPanY by remember { mutableFloatStateOf(0.0f) }
    var containerSize by remember { mutableStateOf(IntSize(1920, 1080)) }

    var hudVisible by remember { mutableStateOf(true) }
    var pinchZoomGestureArmed by remember { mutableStateOf(false) }
    var showConfigSheet by remember { mutableStateOf(false) }
    var showHeadlessInfoDialog by remember { mutableStateOf(false) }
    var keyboardActive by remember { mutableStateOf(false) }

    val focusRequester = remember { FocusRequester() }
    val sentinel = " "
    var imeFieldValue by remember { mutableStateOf(TextFieldValue(sentinel, TextRange(1))) }

    LaunchedEffect(keyboardActive) {
        if (keyboardActive) {
            runCatching { focusRequester.requestFocus() }
            keyboardController?.show()
        } else {
            keyboardController?.hide()
        }
    }

    DisposableEffect(Unit) {
        onDispose { keyboardController?.hide() }
    }

    // Video workstation canvas always sits on deep Obsidian-Slate for clean letterbox contrast
    val canvasBackground = Color(0xFF0B0F17)

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(canvasBackground)
            .onSizeChanged { containerSize = it }
            .testTag("remote_desktop_root")
    ) {
        // Hardware-decoded SurfaceView with zoom & pan graphicsLayer
        AndroidView(
            modifier = Modifier
                .fillMaxSize()
                .graphicsLayer {
                    scaleX = viewportScale
                    scaleY = viewportScale
                    translationX = viewportPanX
                    translationY = viewportPanY
                }
                .testTag("remote_desktop_surface"),
            factory = { ctx ->
                SurfaceView(ctx).apply {
                    holder.addCallback(object : SurfaceHolder.Callback {
                        override fun surfaceCreated(holder: SurfaceHolder) {
                            onSurfaceReady(holder.surface)
                        }

                        override fun surfaceChanged(
                            holder: SurfaceHolder,
                            format: Int,
                            width: Int,
                            height: Int
                        ) = Unit

                        override fun surfaceDestroyed(holder: SurfaceHolder) {
                            onSurfaceDestroyed()
                        }
                    })
                }
            }
        )

        // Invisible focusable IME key-interceptor capturing soft keyboard typing & Backspace/Enter
        BasicTextField(
            value = imeFieldValue,
            onValueChange = { updated ->
                val newText = updated.text
                if (newText.isEmpty()) {
                    onAndroidKeyCode(AndroidKeyEvent.KEYCODE_DEL)
                } else if (newText.startsWith(sentinel) && newText.length > sentinel.length) {
                    val inserted = newText.substring(sentinel.length)
                    onSoftKeyboardText(inserted)
                } else if (newText != sentinel) {
                    onSoftKeyboardText(newText)
                }
                imeFieldValue = TextFieldValue(sentinel, TextRange(1))
            },
            textStyle = TextStyle(color = Color.Transparent, fontSize = 1.sp),
            cursorBrush = SolidColor(Color.Transparent),
            modifier = Modifier
                .size(1.dp)
                .alpha(0f)
                .focusRequester(focusRequester)
                .onPreviewKeyEvent { keyEvent ->
                    if (keyEvent.type == KeyEventType.KeyDown) {
                        onAndroidKeyCode(keyEvent.nativeKeyEvent.keyCode)
                    } else {
                        false
                    }
                }
                .testTag("remote_desktop_ime_interceptor")
        )

        // Multi-touch Gesture Layer for Trackpad Mode & Direct Touch Mode
        val touchLayerModifier = Modifier
            .fillMaxSize()
            .pointerInput(
                state.inputMode,
                state.width,
                state.height,
                pinchZoomGestureArmed,
                containerSize
            ) {
                var lastSingleTapReleaseMs = 0L
                val tapMaxDurationMs = 230L
                val tapMaxTravelPx = with(density) { 12.dp.toPx() }
                val longPressThresholdMs = 480L
                val doubleTapWindowMs = 280L

                awaitEachGesture {
                    val firstDown = awaitFirstDown(requireUnconsumed = false)
                    val downTimeMs = firstDown.uptimeMillis
                    var lastMoveTimeMs = downTimeMs
                    var maxPointers = 1
                    var totalTravelPx = 0f
                    var isDoubleTapDragging = false
                    var directTouchLongPressed = false
                    var directTouchDownSent = false
                    var didTwoFingerZoomOrPan = false

                    val cw = containerSize.width.coerceAtLeast(1).toFloat()
                    val ch = containerSize.height.coerceAtLeast(1).toFloat()

                    if (state.inputMode == RemoteInputMode.TRACKPAD) {
                        if ((downTimeMs - lastSingleTapReleaseMs) <= doubleTapWindowMs) {
                            isDoubleTapDragging = true
                            onMouseButton(0, true)
                        }
                    } else {
                        val (nx, ny) = viewport.screenToNormalizedDesktop(
                            touchXPx = firstDown.position.x,
                            touchYPx = firstDown.position.y,
                            containerWidthPx = cw,
                            containerHeightPx = ch,
                            streamWidth = state.width,
                            streamHeight = state.height
                        )
                        onDirectTouch("down", nx, ny, 0)
                        directTouchDownSent = true
                    }

                    while (true) {
                        val event = awaitPointerEvent()
                        val pressedChanges = event.changes.filter { it.pressed }
                        val pointerCount = pressedChanges.size
                        if (pointerCount > maxPointers) {
                            maxPointers = pointerCount
                        }

                        if (pointerCount == 0) {
                            val endTimeMs = event.changes.firstOrNull()?.uptimeMillis ?: lastMoveTimeMs
                            val durationMs = (endTimeMs - downTimeMs).coerceAtLeast(0L)
                            val isTap = durationMs <= tapMaxDurationMs && totalTravelPx <= tapMaxTravelPx

                            if (state.inputMode == RemoteInputMode.TRACKPAD) {
                                if (isDoubleTapDragging) {
                                    onMouseButton(0, false)
                                    if (isTap) {
                                        onMouseClick(0, 2)
                                    }
                                } else if (isTap) {
                                    when (maxPointers) {
                                        1 -> {
                                            lastSingleTapReleaseMs = endTimeMs
                                            onMouseClick(0, 1)
                                        }
                                        2 -> onMouseClick(1, 1)
                                        3 -> onMouseClick(2, 1)
                                    }
                                }
                            } else {
                                if (directTouchDownSent && !didTwoFingerZoomOrPan && !directTouchLongPressed) {
                                    val lastPos = event.changes.firstOrNull()?.position ?: firstDown.position
                                    val (nx, ny) = viewport.screenToNormalizedDesktop(
                                        touchXPx = lastPos.x,
                                        touchYPx = lastPos.y,
                                        containerWidthPx = cw,
                                        containerHeightPx = ch,
                                        streamWidth = state.width,
                                        streamHeight = state.height
                                    )
                                    if (durationMs >= longPressThresholdMs && totalTravelPx <= tapMaxTravelPx) {
                                        onDirectTouch("up", nx, ny, 0)
                                        onDirectTouch("right_click", nx, ny, 1)
                                    } else {
                                        onDirectTouch("up", nx, ny, 0)
                                    }
                                }
                            }
                            break
                        }

                        val nowMs = pressedChanges.first().uptimeMillis
                        if (pointerCount >= 2) {
                            if (directTouchDownSent && !didTwoFingerZoomOrPan) {
                                onDirectTouch("cancel", state.cursorNormX, state.cursorNormY, 0)
                                directTouchDownSent = false
                            }
                            val zoomChange = event.calculateZoom()
                            val panChange = event.calculatePan()
                            val centroidSize = event.calculateCentroidSize(useCurrent = false)
                            totalTravelPx += hypot(panChange.x.toDouble(), panChange.y.toDouble()).toFloat()

                            val shouldTransformViewport = state.inputMode == RemoteInputMode.DIRECT_TOUCH ||
                                pinchZoomGestureArmed ||
                                (viewport.scale > 1.01f && abs(zoomChange - 1f) > 0.01f) ||
                                (abs(zoomChange - 1f) > 0.035f && centroidSize > 40f)

                            if (shouldTransformViewport) {
                                didTwoFingerZoomOrPan = true
                                viewport.applyTransform(
                                    zoomChange = zoomChange,
                                    panDxPx = panChange.x,
                                    panDyPx = panChange.y,
                                    containerWidthPx = cw,
                                    containerHeightPx = ch
                                )
                                viewportScale = viewport.scale
                                viewportPanX = viewport.panOffsetX
                                viewportPanY = viewport.panOffsetY
                            } else if (state.inputMode == RemoteInputMode.TRACKPAD && pointerCount == 2) {
                                val dxDp = with(density) { panChange.x.toDp().value }
                                val dyDp = with(density) { panChange.y.toDp().value }
                                if (abs(dxDp) > 0.25f || abs(dyDp) > 0.25f) {
                                    onScroll(dxDp.toDouble() * 2.0, dyDp.toDouble() * 2.0)
                                }
                            }
                            pressedChanges.forEach { it.consume() }
                        } else if (maxPointers == 1) {
                            val change = pressedChanges.first()
                            val delta = change.position - change.previousPosition
                            val dist = hypot(delta.x.toDouble(), delta.y.toDouble()).toFloat()
                            totalTravelPx += dist

                            if (state.inputMode == RemoteInputMode.TRACKPAD) {
                                if (dist > 0.1f) {
                                    val dt = (nowMs - lastMoveTimeMs).coerceAtLeast(4L)
                                    lastMoveTimeMs = nowMs
                                    val dxDp = with(density) { delta.x.toDp().value }
                                    val dyDp = with(density) { delta.y.toDp().value }
                                    onTrackpadMove(dxDp, dyDp, dt)
                                }
                            } else {
                                if (!directTouchLongPressed &&
                                    (nowMs - downTimeMs) >= longPressThresholdMs &&
                                    totalTravelPx <= tapMaxTravelPx
                                ) {
                                    directTouchLongPressed = true
                                    val (nx, ny) = viewport.screenToNormalizedDesktop(
                                        touchXPx = change.position.x,
                                        touchYPx = change.position.y,
                                        containerWidthPx = cw,
                                        containerHeightPx = ch,
                                        streamWidth = state.width,
                                        streamHeight = state.height
                                    )
                                    if (directTouchDownSent) {
                                        onDirectTouch("up", nx, ny, 0)
                                        directTouchDownSent = false
                                    }
                                    onDirectTouch("right_click", nx, ny, 1)
                                } else if (!directTouchLongPressed && dist > 0.5f) {
                                    val (nx, ny) = viewport.screenToNormalizedDesktop(
                                        touchXPx = change.position.x,
                                        touchYPx = change.position.y,
                                        containerWidthPx = cw,
                                        containerHeightPx = ch,
                                        streamWidth = state.width,
                                        streamHeight = state.height
                                    )
                                    onDirectTouch("move", nx, ny, 0)
                                }
                            }
                            change.consume()
                        }
                    }
                }
            }

        Box(modifier = touchLayerModifier.testTag("remote_desktop_touch_layer"))

        // High-contrast virtual cursor crosshair/arrow indicator in Trackpad Mode
        if (state.inputMode == RemoteInputMode.TRACKPAD) {
            Canvas(modifier = Modifier.fillMaxSize()) {
                val (cx, cy) = viewport.normalizedDesktopToScreen(
                    normX = state.cursorNormX,
                    normY = state.cursorNormY,
                    containerWidthPx = size.width,
                    containerHeightPx = size.height,
                    streamWidth = state.width,
                    streamHeight = state.height
                )
                val arrow = Path().apply {
                    moveTo(cx, cy)
                    lineTo(cx, cy + 28f)
                    lineTo(cx + 8f, cy + 21f)
                    lineTo(cx + 20f, cy + 22f)
                    close()
                }
                drawPath(path = arrow, color = Color(0xFF0B0F17))
                drawPath(
                    path = arrow,
                    color = if (state.modifiers.dragLocked) Color(0xFF10B981) else Color(0xFF38BDF8),
                    style = Stroke(width = 3f)
                )
                drawCircle(
                    color = Color(0xFFF8FAFC),
                    radius = 3.5f,
                    center = Offset(cx, cy)
                )
            }
        }

        // Top Floating Obsidian-Slate Status HUD
        Box(
            modifier = Modifier
                .align(Alignment.TopCenter)
                .safeDrawingPadding()
                .padding(top = 8.dp, start = 12.dp, end = 12.dp)
        ) {
            AnimatedVisibility(
                visible = hudVisible,
                enter = fadeIn(),
                exit = fadeOut()
            ) {
                Surface(
                    shape = RoundedCornerShape(22.dp),
                    color = Color(0xEB131A26),
                    border = BorderStroke(1.dp, Color(0xFF1E293B)),
                    tonalElevation = 6.dp
                ) {
                    Row(
                        modifier = Modifier
                            .horizontalScroll(rememberScrollState())
                            .padding(horizontal = 10.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .size(9.dp)
                                .background(
                                    color = if (state.errorMessage == null && state.active) {
                                        Color(0xFF10B981)
                                    } else {
                                        Color(0xFF38BDF8)
                                    },
                                    shape = CircleShape
                                )
                        )
                        Text(
                            text = "${state.width}×${state.height} · ${state.liveFps.toInt().coerceAtLeast(0)} FPS · ${state.codec.uppercase()}",
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight = FontWeight.SemiBold,
                            color = Color(0xFFF8FAFC),
                            maxLines = 1
                        )
                        if (state.usingVirtualDisplay) {
                            HudBadgePill(
                                text = stringResource(R.string.mac_remote_desktop_badge_headless_virtual),
                                containerColor = Color(0x2838BDF8),
                                contentColor = Color(0xFF38BDF8)
                            )
                        }
                        if (state.privacyCurtainActive) {
                            HudBadgePill(
                                text = stringResource(R.string.mac_remote_desktop_badge_curtain_on),
                                containerColor = Color(0x2810B981),
                                contentColor = Color(0xFF10B981)
                            )
                        }
                        val nextMode = if (state.inputMode == RemoteInputMode.TRACKPAD) {
                            RemoteInputMode.DIRECT_TOUCH
                        } else {
                            RemoteInputMode.TRACKPAD
                        }
                        WorkstationActionChip(
                            label = if (state.inputMode == RemoteInputMode.TRACKPAD) {
                                stringResource(R.string.mac_remote_desktop_mode_trackpad)
                            } else {
                                stringResource(R.string.mac_remote_desktop_mode_direct_touch)
                            },
                            active = true,
                            onClick = { onSetInputMode(nextMode) },
                            testTag = "remote_desktop_mode_switch"
                        )
                        WorkstationActionChip(
                            label = String.format("%.1fx", viewportScale),
                            active = viewportScale > 1.01f,
                            onClick = {
                                viewport.reset()
                                viewportScale = viewport.scale
                                viewportPanX = viewport.panOffsetX
                                viewportPanY = viewport.panOffsetY
                            },
                            testTag = "remote_desktop_zoom_reset"
                        )
                        IconButton(
                            onClick = { hudVisible = false },
                            modifier = Modifier.testTag("remote_desktop_hud_collapse_button")
                        ) {
                            Icon(
                                imageVector = Icons.Default.VisibilityOff,
                                contentDescription = stringResource(R.string.mac_remote_desktop_hide_hud),
                                tint = Color(0xFFF8FAFC),
                                modifier = Modifier.size(20.dp)
                            )
                        }
                        IconButton(
                            onClick = onDisconnect,
                            modifier = Modifier.testTag("remote_desktop_disconnect_button")
                        ) {
                            Icon(
                                imageVector = Icons.Default.Close,
                                contentDescription = stringResource(R.string.mac_remote_desktop_disconnect),
                                tint = Color(0xFFFB7185),
                                modifier = Modifier.size(20.dp)
                            )
                        }
                    }
                }
            }
        }

        // Restore HUD FAB when collapsed
        if (!hudVisible) {
            Surface(
                shape = CircleShape,
                color = Color(0xCC131A26),
                border = BorderStroke(1.dp, Color(0xFF1E293B)),
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .safeDrawingPadding()
                    .padding(12.dp)
            ) {
                IconButton(
                    onClick = { hudVisible = true },
                    modifier = Modifier.testTag("remote_desktop_hud_show_button")
                ) {
                    Icon(
                        imageVector = Icons.Default.Visibility,
                        contentDescription = stringResource(R.string.mac_remote_desktop_show_hud),
                        tint = Color(0xFF38BDF8)
                    )
                }
            }
        }

        // Error or Permission Guidance Banner
        val bannerText = state.errorMessage ?: state.fallbackGuidance
        if (bannerText != null && !hudVisible) {
            Surface(
                shape = RoundedCornerShape(14.dp),
                color = Color(0xEB131A26),
                border = BorderStroke(1.dp, Color(0xFFFB7185)),
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(16.dp)
            ) {
                Text(
                    text = bannerText,
                    style = MaterialTheme.typography.bodySmall,
                    color = Color(0xFFF8FAFC),
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp)
                )
            }
        }

        // Collapsible Bottom Obsidian-Slate Workstation Toolbar
        AnimatedVisibility(
            visible = hudVisible,
            enter = fadeIn() + slideInVertically { it / 2 },
            exit = fadeOut() + slideOutVertically { it / 2 },
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .navigationBarsPadding()
                .imePadding()
                .padding(horizontal = 10.dp, vertical = 8.dp)
        ) {
            Surface(
                shape = RoundedCornerShape(20.dp),
                color = Color(0xEB131A26),
                border = BorderStroke(1.dp, Color(0xFF1E293B)),
                tonalElevation = 8.dp,
                modifier = Modifier.widthIn(max = 760.dp)
            ) {
                Column(
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    if (bannerText != null) {
                        Text(
                            text = bannerText,
                            style = MaterialTheme.typography.labelMedium,
                            color = Color(0xFFFB7185),
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(horizontal = 4.dp)
                        )
                    }

                    // Row 1: Sticky Modifiers + Core Action Keys
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        WorkstationActionChip(
                            label = "⌘ Cmd",
                            active = state.modifiers.cmdActive,
                            onClick = { onToggleModifier(MacKeyModifiers.COMMAND) },
                            testTag = "remote_desktop_mod_cmd"
                        )
                        WorkstationActionChip(
                            label = "⌃ Ctrl",
                            active = state.modifiers.ctrlActive,
                            onClick = { onToggleModifier(MacKeyModifiers.CONTROL) },
                            testTag = "remote_desktop_mod_ctrl"
                        )
                        WorkstationActionChip(
                            label = "⌥ Opt",
                            active = state.modifiers.optionActive,
                            onClick = { onToggleModifier(MacKeyModifiers.OPTION) },
                            testTag = "remote_desktop_mod_opt"
                        )
                        WorkstationActionChip(
                            label = "⇧ Shift",
                            active = state.modifiers.shiftActive,
                            onClick = { onToggleModifier(MacKeyModifiers.SHIFT) },
                            testTag = "remote_desktop_mod_shift"
                        )
                        WorkstationActionChip(
                            label = "Esc",
                            active = false,
                            onClick = { onSendKeyCombo(MacKeyCodes.KEY_ESCAPE, 0) },
                            testTag = "remote_desktop_key_esc"
                        )
                        WorkstationActionChip(
                            label = "Tab",
                            active = false,
                            onClick = { onSendKeyCombo(MacKeyCodes.KEY_TAB, 0) },
                            testTag = "remote_desktop_key_tab"
                        )
                        WorkstationActionChip(
                            label = "⌘Space",
                            active = false,
                            onClick = onSpotlight,
                            testTag = "remote_desktop_key_spotlight"
                        )
                        WorkstationActionChip(
                            label = "⌘Tab",
                            active = false,
                            onClick = onAppSwitcher,
                            testTag = "remote_desktop_key_app_switcher"
                        )
                    }

                    // Row 2: Mouse Controls + Workstation Utilities
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        WorkstationActionChip(
                            label = stringResource(R.string.mac_remote_desktop_left_click),
                            active = false,
                            onClick = { onMouseClick(0, 1) },
                            testTag = "remote_desktop_left_click"
                        )
                        WorkstationActionChip(
                            label = stringResource(R.string.mac_remote_desktop_middle_click),
                            active = false,
                            onClick = { onMouseClick(2, 1) },
                            testTag = "remote_desktop_middle_click"
                        )
                        WorkstationActionChip(
                            label = stringResource(R.string.mac_remote_desktop_right_click),
                            active = false,
                            onClick = { onMouseClick(1, 1) },
                            testTag = "remote_desktop_right_click"
                        )
                        WorkstationActionChip(
                            label = stringResource(R.string.mac_remote_desktop_drag_lock),
                            active = state.modifiers.dragLocked,
                            accentColor = Color(0xFF10B981),
                            onClick = onToggleDragLock,
                            testTag = "remote_desktop_drag_lock"
                        )
                        WorkstationIconChip(
                            label = stringResource(R.string.mac_remote_desktop_keyboard),
                            icon = Icons.Default.Keyboard,
                            active = keyboardActive,
                            onClick = { keyboardActive = !keyboardActive },
                            testTag = "remote_desktop_keyboard_toggle"
                        )
                        if (state.inputMode == RemoteInputMode.TRACKPAD) {
                            WorkstationIconChip(
                                label = stringResource(R.string.mac_remote_desktop_zoom_gesture),
                                icon = Icons.Default.ZoomIn,
                                active = pinchZoomGestureArmed,
                                onClick = { pinchZoomGestureArmed = !pinchZoomGestureArmed },
                                testTag = "remote_desktop_zoom_gesture_toggle"
                            )
                        }
                        WorkstationIconChip(
                            label = stringResource(R.string.mac_remote_desktop_display_settings),
                            icon = Icons.Default.Tune,
                            active = state.privacyCurtainActive,
                            onClick = { showConfigSheet = true },
                            testTag = "remote_desktop_config_sheet_button"
                        )
                        WorkstationIconChip(
                            label = stringResource(R.string.mac_remote_desktop_mac_audio),
                            icon = if (audioState.isStreaming && !audioState.isMuted) {
                                Icons.Default.VolumeUp
                            } else {
                                Icons.Default.VolumeOff
                            },
                            active = audioState.isStreaming,
                            accentColor = Color(0xFF10B981),
                            onClick = onToggleReverseAudio,
                            testTag = "remote_desktop_audio_toggle"
                        )
                        IconButton(
                            onClick = { showHeadlessInfoDialog = true },
                            modifier = Modifier.testTag("remote_desktop_headless_info_button")
                        ) {
                            Icon(
                                imageVector = Icons.Default.Info,
                                contentDescription = stringResource(R.string.mac_remote_desktop_headless_info_title),
                                tint = Color(0xFF38BDF8),
                                modifier = Modifier.size(20.dp)
                            )
                        }
                    }
                }
            }
        }
    }

    if (showConfigSheet) {
        val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
        var selectedMode by remember(state.displayMode) { mutableStateOf(state.displayMode) }
        var selectedWidth by remember(state.width) { mutableIntStateOf(state.width) }
        var selectedHeight by remember(state.height) { mutableIntStateOf(state.height) }
        var selectedFps by remember(state.targetFps) { mutableIntStateOf(state.targetFps) }
        var selectedHiDpi by remember(state.hiDpi) { mutableStateOf(state.hiDpi) }
        var selectedCurtain by remember(state.privacyCurtainEnabled) { mutableStateOf(state.privacyCurtainEnabled) }

        val presets = remember(containerSize) {
            RemoteResolutionPreset.presetsForScreen(containerSize.width, containerSize.height)
        }

        ModalBottomSheet(
            onDismissRequest = { showConfigSheet = false },
            sheetState = sheetState,
            containerColor = MaterialTheme.colorScheme.surface
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .navigationBarsPadding()
                    .padding(horizontal = 20.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                Text(
                    text = stringResource(R.string.mac_remote_desktop_sheet_title),
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Bold
                )

                Text(
                    text = stringResource(R.string.mac_remote_desktop_display_mode_label),
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    listOf(
                        "auto" to stringResource(R.string.mac_remote_desktop_mode_auto),
                        "primary" to stringResource(R.string.mac_remote_desktop_mode_primary),
                        "virtual_headless" to stringResource(R.string.mac_remote_desktop_mode_virtual_headless)
                    ).forEach { (wire, label) ->
                        FilterChip(
                            selected = selectedMode == wire,
                            onClick = { selectedMode = wire },
                            label = { Text(label) },
                            modifier = Modifier.heightIn(min = 48.dp)
                        )
                    }
                }

                Text(
                    text = stringResource(R.string.mac_remote_desktop_resolution_label),
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    presets.forEach { preset ->
                        val isMatch = selectedWidth == preset.width && selectedHeight == preset.height
                        FilterChip(
                            selected = isMatch,
                            onClick = {
                                selectedWidth = preset.width
                                selectedHeight = preset.height
                            },
                            label = { Text("${preset.label} (${preset.width}×${preset.height})") },
                            modifier = Modifier.heightIn(min = 48.dp)
                        )
                    }
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    listOf(30, 60).forEach { fps ->
                        FilterChip(
                            selected = selectedFps == fps,
                            onClick = { selectedFps = fps },
                            label = { Text("$fps FPS") },
                            modifier = Modifier.heightIn(min = 48.dp)
                        )
                    }
                    Spacer(modifier = Modifier.weight(1f))
                    Text(text = "HiDPI", style = MaterialTheme.typography.bodyMedium)
                    Switch(
                        checked = selectedHiDpi,
                        onCheckedChange = { selectedHiDpi = it }
                    )
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = stringResource(R.string.mac_remote_desktop_privacy_curtain),
                            style = MaterialTheme.typography.bodyLarge,
                            fontWeight = FontWeight.Medium
                        )
                        Text(
                            text = stringResource(R.string.mac_remote_desktop_privacy_curtain_hint),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    Switch(
                        checked = selectedCurtain,
                        onCheckedChange = { selectedCurtain = it },
                        modifier = Modifier.testTag("remote_desktop_curtain_switch")
                    )
                }

                Button(
                    onClick = {
                        onReconfigure(
                            selectedMode,
                            selectedWidth,
                            selectedHeight,
                            selectedFps,
                            selectedHiDpi,
                            selectedCurtain
                        )
                        showConfigSheet = false
                    },
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 48.dp)
                        .testTag("remote_desktop_apply_config_button")
                ) {
                    Text(stringResource(R.string.mac_remote_desktop_apply_settings))
                }
                Spacer(modifier = Modifier.height(8.dp))
            }
        }
    }

    if (showHeadlessInfoDialog) {
        AlertDialog(
            onDismissRequest = { showHeadlessInfoDialog = false },
            title = { Text(stringResource(R.string.mac_remote_desktop_headless_info_title)) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        text = stringResource(R.string.mac_remote_desktop_headless_info_body),
                        style = MaterialTheme.typography.bodyMedium
                    )
                    Text(
                        text = "Virtual Display: ${if (state.usingVirtualDisplay) "Active" else "Off"} · " +
                            "Physical Displays: ${state.physicalDisplayCount} · " +
                            "Power Assertion: ${if (state.powerAssertionActive) "Active" else "Off"}",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.primary
                    )
                    Text(
                        text = "Screen Recording: ${if (state.screenRecordingGranted) "Granted" else "Missing"} · " +
                            "Accessibility: ${if (state.accessibilityGranted) "Granted" else "Missing"}",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    state.fallbackGuidance?.let { guidance ->
                        Text(
                            text = guidance,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error
                        )
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { showHeadlessInfoDialog = false }) {
                    Text(stringResource(R.string.mac_remote_desktop_close))
                }
            }
        )
    }
}

@Composable
private fun HudBadgePill(
    text: String,
    containerColor: Color,
    contentColor: Color
) {
    Surface(
        shape = RoundedCornerShape(10.dp),
        color = containerColor
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            color = contentColor,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp)
        )
    }
}

@Composable
private fun WorkstationActionChip(
    label: String,
    active: Boolean,
    accentColor: Color = Color(0xFF38BDF8),
    onClick: () -> Unit,
    testTag: String
) {
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(12.dp),
        color = if (active) accentColor.copy(alpha = 0.22f) else Color(0xFF1B2433),
        border = BorderStroke(
            width = 1.dp,
            color = if (active) accentColor else Color(0xFF2B394F)
        ),
        modifier = Modifier
            .heightIn(min = 48.dp)
            .widthIn(min = 48.dp)
            .semantics { contentDescription = label }
            .testTag(testTag)
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp)
        ) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelLarge,
                fontWeight = if (active) FontWeight.Bold else FontWeight.Medium,
                color = if (active) accentColor else Color(0xFFF8FAFC),
                maxLines = 1
            )
        }
    }
}

@Composable
private fun WorkstationIconChip(
    label: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    active: Boolean,
    accentColor: Color = Color(0xFF38BDF8),
    onClick: () -> Unit,
    testTag: String
) {
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(12.dp),
        color = if (active) accentColor.copy(alpha = 0.22f) else Color(0xFF1B2433),
        border = BorderStroke(
            width = 1.dp,
            color = if (active) accentColor else Color(0xFF2B394F)
        ),
        modifier = Modifier
            .heightIn(min = 48.dp)
            .semantics { contentDescription = label }
            .testTag(testTag)
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp)
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = if (active) accentColor else Color(0xFFF8FAFC),
                modifier = Modifier.size(18.dp)
            )
            Text(
                text = label,
                style = MaterialTheme.typography.labelLarge,
                fontWeight = if (active) FontWeight.Bold else FontWeight.Medium,
                color = if (active) accentColor else Color(0xFFF8FAFC),
                maxLines = 1
            )
        }
    }
}

/**
 * `[FEAT-23]` Bento launch card embedded in `DashboardScreen.kt` (`NavSection.MIRROR_AV` and
 * `NavSection.INPUT_CONTROL`) providing 1-tap Mac Remote Desktop launch, Headless Auto /
 * Privacy Curtain quick chips, and live session telemetry.
 */
@Composable
fun MacRemoteDesktopLaunchCard(
    state: MacRemoteDesktopUiState,
    isMacConnected: Boolean,
    macName: String,
    onOpenRemoteDesktop: (displayMode: String, privacyCurtain: Boolean) -> Unit,
    onStopRemoteDesktop: () -> Unit
) {
    val context = LocalContext.current
    var headlessAutoSelected by remember(state.displayMode) {
        mutableStateOf(state.displayMode != "primary")
    }
    var privacyCurtainSelected by remember(state.privacyCurtainEnabled) {
        mutableStateOf(state.privacyCurtainEnabled)
    }

    Surface(
        shape = RoundedCornerShape(20.dp),
        color = MaterialTheme.colorScheme.surface,
        border = BorderStroke(
            width = 1.dp,
            color = if (state.active) {
                Color(0xFF10B981).copy(alpha = 0.65f)
            } else {
                MaterialTheme.colorScheme.outlineVariant
            }
        ),
        tonalElevation = 2.dp,
        modifier = Modifier
            .fillMaxWidth()
            .testTag("mac_remote_desktop_launch_card")
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = MaterialTheme.colorScheme.primary.copy(alpha = 0.14f),
                    modifier = Modifier.size(44.dp)
                ) {
                    Box(contentAlignment = Alignment.Center) {
                        Icon(
                            imageVector = Icons.Default.DesktopMac,
                            contentDescription = stringResource(R.string.mac_remote_desktop_title),
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(24.dp)
                        )
                    }
                }
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = stringResource(R.string.mac_remote_desktop_title),
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurface
                    )
                    Text(
                        text = if (state.active) {
                            "${state.width}×${state.height} · ${state.liveFps.toInt()} FPS · ${state.codec.uppercase()}"
                        } else {
                            stringResource(R.string.mac_remote_desktop_subtitle)
                        },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                Surface(
                    shape = RoundedCornerShape(10.dp),
                    color = if (state.active) {
                        Color(0xFF10B981).copy(alpha = 0.16f)
                    } else {
                        MaterialTheme.colorScheme.surfaceVariant
                    }
                ) {
                    Text(
                        text = if (state.active) {
                            stringResource(R.string.mac_remote_desktop_status_live)
                        } else if (isMacConnected) {
                            stringResource(R.string.mac_remote_desktop_status_ready)
                        } else {
                            stringResource(R.string.mac_remote_desktop_status_offline)
                        },
                        style = MaterialTheme.typography.labelSmall,
                        fontWeight = FontWeight.SemiBold,
                        color = if (state.active) Color(0xFF10B981) else MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp)
                    )
                }
            }

            // Quick Option Chips: Headless Auto & Privacy Curtain
            Row(
                modifier = Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                FilterChip(
                    selected = headlessAutoSelected,
                    onClick = { headlessAutoSelected = !headlessAutoSelected },
                    label = { Text(stringResource(R.string.mac_remote_desktop_chip_headless_auto)) },
                    leadingIcon = {
                        Icon(
                            imageVector = Icons.Default.Computer,
                            contentDescription = null,
                            modifier = Modifier.size(16.dp)
                        )
                    },
                    colors = FilterChipDefaults.filterChipColors(
                        selectedContainerColor = MaterialTheme.colorScheme.primary.copy(alpha = 0.18f)
                    ),
                    modifier = Modifier
                        .heightIn(min = 48.dp)
                        .testTag("mac_remote_desktop_chip_headless")
                )
                FilterChip(
                    selected = privacyCurtainSelected,
                    onClick = { privacyCurtainSelected = !privacyCurtainSelected },
                    label = { Text(stringResource(R.string.mac_remote_desktop_privacy_curtain)) },
                    leadingIcon = {
                        Icon(
                            imageVector = Icons.Default.Lock,
                            contentDescription = null,
                            modifier = Modifier.size(16.dp)
                        )
                    },
                    colors = FilterChipDefaults.filterChipColors(
                        selectedContainerColor = Color(0xFF10B981).copy(alpha = 0.18f)
                    ),
                    modifier = Modifier
                        .heightIn(min = 48.dp)
                        .testTag("mac_remote_desktop_chip_curtain")
                )
            }

            if (state.active && (state.usingVirtualDisplay || state.privacyCurtainActive)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (state.usingVirtualDisplay) {
                        HudBadgePill(
                            text = stringResource(R.string.mac_remote_desktop_badge_headless_virtual),
                            containerColor = Color(0xFF38BDF8).copy(alpha = 0.18f),
                            contentColor = MaterialTheme.colorScheme.primary
                        )
                    }
                    if (state.privacyCurtainActive) {
                        HudBadgePill(
                            text = stringResource(R.string.mac_remote_desktop_badge_curtain_on),
                            containerColor = Color(0xFF10B981).copy(alpha = 0.18f),
                            contentColor = Color(0xFF10B981)
                        )
                    }
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Button(
                    onClick = {
                        val mode = if (headlessAutoSelected) "auto" else "primary"
                        onOpenRemoteDesktop(mode, privacyCurtainSelected)
                        val intent = Intent(context, MacRemoteDesktopActivity::class.java).apply {
                            putExtra(MacRemoteDesktopModule.EXTRA_DISPLAY_MODE, mode)
                            putExtra(MacRemoteDesktopModule.EXTRA_PRIVACY_CURTAIN, privacyCurtainSelected)
                        }
                        runCatching { context.startActivity(intent) }
                    },
                    enabled = isMacConnected,
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
                    modifier = Modifier
                        .weight(1f)
                        .heightIn(min = 48.dp)
                        .testTag("mac_remote_desktop_open_button")
                ) {
                    Icon(
                        imageVector = if (state.active) Icons.Default.Mouse else Icons.Default.TouchApp,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp)
                    )
                    Spacer(modifier = Modifier.width(8.dp))
                    Text(
                        text = if (state.active) {
                            stringResource(R.string.mac_remote_desktop_resume_cta, macName)
                        } else {
                            stringResource(R.string.mac_remote_desktop_open_cta)
                        },
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }

                if (state.active) {
                    OutlinedButton(
                        onClick = onStopRemoteDesktop,
                        colors = ButtonDefaults.outlinedButtonColors(
                            contentColor = MaterialTheme.colorScheme.error
                        ),
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .testTag("mac_remote_desktop_stop_button")
                    ) {
                        Text(stringResource(R.string.mac_remote_desktop_stop_cta))
                    }
                }
            }
        }
    }
}
