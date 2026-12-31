package com.macconnect.app.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Backspace
import androidx.compose.material.icons.automirrored.filled.KeyboardReturn
import androidx.compose.material.icons.automirrored.filled.VolumeDown
import androidx.compose.material.icons.automirrored.filled.VolumeOff
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import com.droidlink.app.input.MacKeyCodes
import com.droidlink.app.input.MacKeyModifiers
import com.droidlink.app.input.MacMediaKeys
import com.droidlink.app.input.TrackpadGestureInterpreter
import com.droidlink.app.input.TrackpadUiState
import com.droidlink.app.input.WirelessTrackpadClient
import com.droidlink.app.ui.MacroDeckScreen
import com.droidlink.app.ui.MacroDeckViewModel
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.R
import kotlin.math.hypot

/**
 * DroidLink v3.1.0: Dedicated full-screen low-latency Wireless Trackpad, Touch Macro Deck & Mac Keyboard.
 *
 * Supports:
 * - Single-finger cursor movement with non-linear acceleration curve
 * - Tap-to-click, double-tap-and-hold drag-and-drop, and dedicated Drag Lock
 * - Two-finger tap right-click, two-finger smooth scroll, and two-finger pinch-to-zoom
 * - Collapsible 4-key Touch Macro Deck strip wired directly to macOS shortcut combos
 * - Full soft keyboard forwarding + scrollable macOS shortcut & media key bar
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WirelessTrackpadScreen(
    client: WirelessTrackpadClient,
    macName: String,
    onBack: () -> Unit,
    macroDeckViewModel: MacroDeckViewModel? = null
) {
    BackHandler(onBack = onBack)

    val context = LocalContext.current
    val resolvedMacroDeckVm = remember(context, macroDeckViewModel) {
        macroDeckViewModel ?: MacConnectApplication.repository(context).v2Bridge.macroDeck
    }
    val state by client.uiState.collectAsState()
    val haptics = LocalHapticFeedback.current
    val density = LocalDensity.current.density.coerceAtLeast(1f)

    var showSettingsBar by remember { mutableStateOf(false) }
    var showKeyboardBar by remember { mutableStateOf(false) }
    var showMacroDeck by remember { mutableStateOf(false) }
    var activeTab by remember { mutableIntStateOf(0) } // 0 = Trackpad, 1 = Full Macro Deck
    var keyboardDraft by remember { mutableStateOf("") }
    var activeTouchPoints by remember { mutableStateOf<List<Offset>>(emptyList()) }

    val interpreter = client.gestureInterpreter

    DisposableEffect(client) {
        client.startSession()
        onDispose {
            client.stopSession(notifyMac = true)
        }
    }

    fun dispatchActions(actions: List<TrackpadGestureInterpreter.GestureAction>) {
        if (actions.isEmpty()) return
        for (action in actions) {
            when (action) {
                is TrackpadGestureInterpreter.GestureAction.LeftClick ->
                    haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                TrackpadGestureInterpreter.GestureAction.RightClick,
                TrackpadGestureInterpreter.GestureAction.DragStart ->
                    haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                else -> Unit
            }
        }
        client.dispatchGestureActions(actions)
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.surfaceContainer
                ),
                navigationIcon = {
                    IconButton(
                        onClick = onBack,
                        modifier = Modifier.testTag("trackpad_back_button")
                    ) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back to Dashboard")
                    }
                },
                title = {
                    Column {
                        Text(
                            text = "Trackpad · $macName",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold
                        )
                        val transportLabel = when (state.transportMode) {
                            "UDP" -> "UDP Fast Path"
                            "USB/WS" -> "USB Direct (mTLS)"
                            else -> "WebSocket mTLS"
                        }
                        val rttText = state.rttMs?.let { "$it ms" } ?: "Low-latency"
                        Text(
                            text = "$transportLabel · $rttText · v3.1.0",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                },
                actions = {
                    IconButton(
                        onClick = {
                            activeTab = if (activeTab == 1) 0 else 1
                            showMacroDeck = activeTab == 1
                        },
                        modifier = Modifier.testTag("trackpad_toggle_macros_button")
                    ) {
                        Icon(
                            Icons.Default.GridView,
                            contentDescription = "Toggle Touch Macro Deck",
                            tint = if (activeTab == 1) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.onSurface
                        )
                    }
                    IconButton(
                        onClick = { showKeyboardBar = !showKeyboardBar },
                        modifier = Modifier.testTag("trackpad_toggle_keyboard_button")
                    ) {
                        Icon(
                            Icons.Default.Keyboard,
                            contentDescription = "Toggle Keyboard",
                            tint = if (showKeyboardBar) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface
                        )
                    }
                    IconButton(
                        onClick = { showSettingsBar = !showSettingsBar },
                        modifier = Modifier.testTag("trackpad_toggle_settings_button")
                    ) {
                        Icon(
                            Icons.Default.Tune,
                            contentDescription = "Trackpad Settings",
                            tint = if (showSettingsBar) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface
                        )
                    }
                }
            )
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .padding(innerPadding)
                .navigationBarsPadding()
                .imePadding()
                .fillMaxSize()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            SingleChoiceSegmentedButtonRow(
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("trackpad_mode_segmented_tabs")
            ) {
                SegmentedButton(
                    selected = activeTab == 0,
                    onClick = {
                        activeTab = 0
                        showMacroDeck = false
                    },
                    shape = SegmentedButtonDefaults.itemShape(index = 0, count = 2),
                    modifier = Modifier.testTag("trackpad_tab_surface")
                ) {
                    Text(stringResource(R.string.macro_deck_tab_trackpad))
                }
                SegmentedButton(
                    selected = activeTab == 1,
                    onClick = {
                        activeTab = 1
                        showMacroDeck = true
                    },
                    shape = SegmentedButtonDefaults.itemShape(index = 1, count = 2),
                    modifier = Modifier.testTag("trackpad_tab_macro_deck")
                ) {
                    Text(stringResource(R.string.macro_deck_tab_macros))
                }
            }

            if (activeTab == 1) {
                MacroDeckScreen(
                    viewModel = resolvedMacroDeckVm,
                    modifier = Modifier.weight(1f)
                )
            } else {
                if (!state.errorMessage.isNullOrBlank()) {
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = MaterialTheme.colorScheme.errorContainer,
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.error.copy(alpha = 0.45f)),
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("trackpad_error_banner")
                    ) {
                        Row(
                            modifier = Modifier.padding(12.dp),
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(
                                Icons.Default.Warning,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onErrorContainer
                            )
                            Text(
                                text = state.errorMessage.orEmpty(),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onErrorContainer
                            )
                        }
                    }
                }

                if (!state.accessibilityGranted) {
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = MaterialTheme.colorScheme.errorContainer,
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.error.copy(alpha = 0.45f)),
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("trackpad_accessibility_banner")
                    ) {
                        Row(
                            modifier = Modifier.padding(12.dp),
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(
                                Icons.Default.AdminPanelSettings,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onErrorContainer
                            )
                            Text(
                                text = state.accessibilityGuidance
                                    ?: "Grant Accessibility permission to DroidLink on your Mac in System Settings → Privacy & Security → Accessibility.",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onErrorContainer
                            )
                        }
                    }
                }

                AnimatedVisibility(visible = showSettingsBar) {
                    TrackpadSettingsPanel(
                        state = state,
                        onSensitivityChange = { client.setSensitivity(it) },
                        onNaturalScrollChange = { client.setNaturalScroll(it) }
                    )
                }

                AnimatedVisibility(visible = showMacroDeck) {
                    TrackpadMacroDeckStrip(
                        onSpotlight = { client.sendKeyCombo(MacKeyCodes.KEY_SPACE, MacKeyModifiers.COMMAND) },
                        onAppSwitch = { client.sendKeyCombo(MacKeyCodes.KEY_TAB, MacKeyModifiers.COMMAND) },
                        onPlayPause = { client.sendMediaKey(MacMediaKeys.PLAY_PAUSE) },
                        onMute = { client.sendMediaKey(MacMediaKeys.MUTE) }
                    )
                }

                // macOS Shortcut & Media Key Bar
                MacShortcutAndMediaBar(client = client)

            // Main Multi-Touch Capacitive Trackpad Surface
            val gridColor = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.14f)
            val touchRingColor = MaterialTheme.colorScheme.primary
            val borderColor = if (state.isDragLocked) {
                MaterialTheme.colorScheme.primary
            } else {
                MaterialTheme.colorScheme.outline
            }

            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(22.dp))
                    .background(MaterialTheme.colorScheme.surfaceContainerLow)
                    .testTag("trackpad_touch_surface")
                    .pointerInput(interpreter, density) {
                        awaitPointerEventScope {
                            var prevMultiCenter: Offset? = null
                            var prevPinchSpan: Float? = null
                            var prevSinglePos: Offset? = null
                            var gestureActive = false

                            while (true) {
                                val event = awaitPointerEvent()
                                val active = event.changes.filter { it.pressed }
                                activeTouchPoints = active.map { it.position }
                                val nowMs = System.currentTimeMillis()

                                if (active.isEmpty()) {
                                    if (gestureActive) {
                                        dispatchActions(interpreter.onGestureEnd(nowMs))
                                    }
                                    gestureActive = false
                                    prevSinglePos = null
                                    prevMultiCenter = null
                                    prevPinchSpan = null
                                    event.changes.forEach { it.consume() }
                                    continue
                                }

                                if (!gestureActive) {
                                    gestureActive = true
                                    dispatchActions(interpreter.onGestureStart(active.size, nowMs))
                                } else {
                                    interpreter.onPointerCountChanged(active.size)
                                }

                                if (active.size == 1) {
                                    val pos = active[0].position
                                    val prev = prevSinglePos
                                    if (prev != null) {
                                        val dxDp = (pos.x - prev.x) / density
                                        val dyDp = (pos.y - prev.y) / density
                                        dispatchActions(interpreter.onSingleFingerMove(dxDp, dyDp, nowMs))
                                    }
                                    prevSinglePos = pos
                                    prevMultiCenter = null
                                    prevPinchSpan = null
                                } else {
                                    val p0 = active[0].position
                                    val p1 = active[1].position
                                    val center = Offset((p0.x + p1.x) / 2f, (p0.y + p1.y) / 2f)
                                    val span = hypot(p1.x - p0.x, p1.y - p0.y).coerceAtLeast(1f)

                                    val prevCenter = prevMultiCenter
                                    val prevSpan = prevPinchSpan
                                    if (prevCenter != null && prevSpan != null) {
                                        val cdxDp = (center.x - prevCenter.x) / density
                                        val cdyDp = (center.y - prevCenter.y) / density
                                        val zoomFactor = span / prevSpan
                                        dispatchActions(
                                            interpreter.onTwoFingerTransform(cdxDp, cdyDp, zoomFactor, nowMs)
                                        )
                                    }
                                    prevMultiCenter = center
                                    prevPinchSpan = span
                                    prevSinglePos = null
                                }

                                event.changes.forEach { it.consume() }
                            }
                        }
                    }
            ) {
                Surface(
                    modifier = Modifier.fillMaxSize(),
                    shape = RoundedCornerShape(22.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                    border = BorderStroke(if (state.isDragLocked) 2.dp else 1.dp, borderColor)
                ) {
                    Canvas(modifier = Modifier.fillMaxSize()) {
                        val step = 28.dp.toPx()
                        var y = step
                        while (y < size.height) {
                            var x = step
                            while (x < size.width) {
                                drawCircle(
                                    color = gridColor,
                                    radius = 1.6.dp.toPx(),
                                    center = Offset(x, y)
                                )
                                x += step
                            }
                            y += step
                        }
                        activeTouchPoints.forEach { pt ->
                            drawCircle(
                                color = touchRingColor.copy(alpha = 0.20f),
                                radius = 26.dp.toPx(),
                                center = pt
                            )
                            drawCircle(
                                color = touchRingColor,
                                radius = 26.dp.toPx(),
                                center = pt,
                                style = Stroke(width = 2.dp.toPx())
                            )
                        }
                    }
                }

                Text(
                    text = if (state.isDragLocked) {
                        "Dragging — release or tap Drop to release"
                    } else {
                        "1-finger move/tap • 2-finger tap right-click • 2-finger scroll & pinch"
                    },
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.72f),
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .padding(bottom = 12.dp)
                )
            }

            // Soft Keyboard Real-Time Input Bar
            AnimatedVisibility(visible = showKeyboardBar) {
                Surface(
                    shape = RoundedCornerShape(16.dp),
                    color = MaterialTheme.colorScheme.surfaceContainer,
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier.padding(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        OutlinedTextField(
                            value = keyboardDraft,
                            onValueChange = { updated ->
                                if (updated.length > keyboardDraft.length) {
                                    val delta = updated.substring(keyboardDraft.length)
                                    client.sendUnicodeText(delta)
                                } else if (updated.length < keyboardDraft.length) {
                                    repeat(keyboardDraft.length - updated.length) {
                                        client.sendKeyCombo(MacKeyCodes.KEY_DELETE)
                                    }
                                }
                                keyboardDraft = updated
                            },
                            placeholder = { Text("Type directly onto Mac…") },
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                            keyboardActions = KeyboardActions(
                                onSend = {
                                    client.sendKeyCombo(MacKeyCodes.KEY_RETURN)
                                    keyboardDraft = ""
                                }
                            ),
                            modifier = Modifier
                                .weight(1f)
                                .testTag("trackpad_keyboard_input")
                        )
                        IconButton(
                            onClick = { client.sendKeyCombo(MacKeyCodes.KEY_DELETE) },
                            modifier = Modifier
                                .size(48.dp)
                                .testTag("trackpad_backspace_button")
                        ) {
                            Icon(Icons.AutoMirrored.Filled.Backspace, contentDescription = "Backspace")
                        }
                        IconButton(
                            onClick = {
                                client.sendKeyCombo(MacKeyCodes.KEY_RETURN)
                                keyboardDraft = ""
                            },
                            modifier = Modifier
                                .size(48.dp)
                                .testTag("trackpad_return_button")
                        ) {
                            Icon(Icons.AutoMirrored.Filled.KeyboardReturn, contentDescription = "Return")
                        }
                    }
                }
            }

            // Hardware-Style Left Click / Drag Lock / Right Click Row
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FilledTonalButton(
                    onClick = {
                        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        client.sendLeftClick()
                    },
                    shape = RoundedCornerShape(16.dp),
                    modifier = Modifier
                        .weight(1f)
                        .height(54.dp)
                        .testTag("trackpad_left_click_button")
                ) {
                    Text("Left Click", fontWeight = FontWeight.Medium)
                }

                OutlinedButton(
                    onClick = {
                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                        client.toggleDragLock()
                    },
                    shape = RoundedCornerShape(16.dp),
                    colors = if (state.isDragLocked) {
                        ButtonDefaults.outlinedButtonColors(
                            containerColor = MaterialTheme.colorScheme.primaryContainer,
                            contentColor = MaterialTheme.colorScheme.onPrimaryContainer
                        )
                    } else {
                        ButtonDefaults.outlinedButtonColors()
                    },
                    modifier = Modifier
                        .height(54.dp)
                        .testTag("trackpad_drag_lock_button")
                ) {
                    Icon(
                        if (state.isDragLocked) Icons.Default.Lock else Icons.Default.PanTool,
                        contentDescription = "Toggle Drag and Drop",
                        modifier = Modifier.size(18.dp)
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(if (state.isDragLocked) "Drop" else "Drag")
                }

                FilledTonalButton(
                    onClick = {
                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                        client.sendRightClick()
                    },
                    shape = RoundedCornerShape(16.dp),
                    modifier = Modifier
                        .weight(1f)
                        .height(54.dp)
                        .testTag("trackpad_right_click_button")
                ) {
                    Text("Right Click", fontWeight = FontWeight.Medium)
                }
            }
            }
        }
    }
}

@Composable
private fun TrackpadMacroDeckStrip(
    onSpotlight: () -> Unit,
    onAppSwitch: () -> Unit,
    onPlayPause: () -> Unit,
    onMute: () -> Unit
) {
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline),
        modifier = Modifier.fillMaxWidth().testTag("trackpad_macro_deck_strip")
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            FilledTonalButton(
                onClick = onSpotlight,
                modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("trackpad_macro_spotlight")
            ) { Text("Search") }
            FilledTonalButton(
                onClick = onAppSwitch,
                modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("trackpad_macro_switch")
            ) { Text("Switch") }
            FilledTonalButton(
                onClick = onPlayPause,
                modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("trackpad_macro_play")
            ) { Text("Media") }
            FilledTonalButton(
                onClick = onMute,
                modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("trackpad_macro_mute")
            ) { Text("Mute") }
        }
    }
}

@Composable
private fun TrackpadSettingsPanel(
    state: TrackpadUiState,
    onSensitivityChange: (Float) -> Unit,
    onNaturalScrollChange: (Boolean) -> Unit
) {
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    "Pointer Speed: ${"%.2f".format(state.sensitivity)}x",
                    style = MaterialTheme.typography.labelLarge
                )
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Natural Scroll", style = MaterialTheme.typography.labelMedium)
                    Spacer(Modifier.width(6.dp))
                    Switch(
                        checked = state.naturalScroll,
                        onCheckedChange = onNaturalScrollChange,
                        modifier = Modifier.testTag("trackpad_natural_scroll_switch")
                    )
                }
            }
            Slider(
                value = state.sensitivity,
                onValueChange = onSensitivityChange,
                valueRange = 0.5f..2.8f,
                modifier = Modifier.testTag("trackpad_sensitivity_slider")
            )
        }
    }
}

@Composable
private fun MacShortcutAndMediaBar(client: WirelessTrackpadClient) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        ShortcutChip("⌘C", "trackpad_shortcut_copy") {
            client.sendKeyCombo(MacKeyCodes.KEY_C, MacKeyModifiers.COMMAND)
        }
        ShortcutChip("⌘V", "trackpad_shortcut_paste") {
            client.sendKeyCombo(MacKeyCodes.KEY_V, MacKeyModifiers.COMMAND)
        }
        ShortcutChip("⌘X", "trackpad_shortcut_cut") {
            client.sendKeyCombo(MacKeyCodes.KEY_X, MacKeyModifiers.COMMAND)
        }
        ShortcutChip("⌘Z", "trackpad_shortcut_undo") {
            client.sendKeyCombo(MacKeyCodes.KEY_Z, MacKeyModifiers.COMMAND)
        }
        ShortcutChip("⌘Tab", "trackpad_shortcut_cmd_tab") {
            client.sendKeyCombo(MacKeyCodes.KEY_TAB, MacKeyModifiers.COMMAND)
        }
        ShortcutChip("Esc", "trackpad_shortcut_esc") {
            client.sendKeyCombo(MacKeyCodes.KEY_ESCAPE)
        }
        ShortcutChip("Spotlight", "trackpad_shortcut_spotlight") {
            client.sendKeyCombo(MacKeyCodes.KEY_SPACE, MacKeyModifiers.COMMAND)
        }
        FilledTonalIconButton(
            onClick = { client.sendMediaKey(MacMediaKeys.PREVIOUS) },
            modifier = Modifier.size(48.dp).testTag("trackpad_media_prev")
        ) {
            Icon(Icons.Default.SkipPrevious, contentDescription = "Previous Track")
        }
        FilledTonalIconButton(
            onClick = { client.sendMediaKey(MacMediaKeys.PLAY_PAUSE) },
            modifier = Modifier.size(48.dp).testTag("trackpad_media_play_pause")
        ) {
            Icon(Icons.Default.PlayArrow, contentDescription = "Play or Pause")
        }
        FilledTonalIconButton(
            onClick = { client.sendMediaKey(MacMediaKeys.NEXT) },
            modifier = Modifier.size(48.dp).testTag("trackpad_media_next")
        ) {
            Icon(Icons.Default.SkipNext, contentDescription = "Next Track")
        }
        FilledTonalIconButton(
            onClick = { client.sendMediaKey(MacMediaKeys.SOUND_DOWN) },
            modifier = Modifier.size(48.dp).testTag("trackpad_media_vol_down")
        ) {
            Icon(Icons.AutoMirrored.Filled.VolumeDown, contentDescription = "Volume Down")
        }
        FilledTonalIconButton(
            onClick = { client.sendMediaKey(MacMediaKeys.MUTE) },
            modifier = Modifier.size(48.dp).testTag("trackpad_media_mute")
        ) {
            Icon(Icons.AutoMirrored.Filled.VolumeOff, contentDescription = "Mute Mac Audio")
        }
        FilledTonalIconButton(
            onClick = { client.sendMediaKey(MacMediaKeys.SOUND_UP) },
            modifier = Modifier.size(48.dp).testTag("trackpad_media_vol_up")
        ) {
            Icon(Icons.AutoMirrored.Filled.VolumeUp, contentDescription = "Volume Up")
        }
    }
}

@Composable
private fun ShortcutChip(
    label: String,
    tag: String,
    onClick: () -> Unit
) {
    AssistChip(
        onClick = onClick,
        label = { Text(label, fontWeight = FontWeight.Medium) },
        modifier = Modifier
            .heightIn(min = 48.dp)
            .testTag(tag)
    )
}
