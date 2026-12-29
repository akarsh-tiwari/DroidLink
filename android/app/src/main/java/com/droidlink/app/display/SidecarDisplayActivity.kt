package com.droidlink.app.display

import android.annotation.SuppressLint
import android.os.Bundle
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Tv
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.R

private val SidecarObsidianColorScheme = darkColorScheme(
    primary = Color(0xFF38BDF8),
    secondary = Color(0xFF10B981),
    background = Color(0xFF0B0F17),
    surface = Color(0xFF131A26),
    surfaceVariant = Color(0xFF1E293B),
    onBackground = Color(0xFFF8FAFC),
    onSurface = Color(0xFFF8FAFC)
)

/**
 * `[FEAT-5]` Fullscreen hardware-accelerated Sidecar Extended Display receiver Activity.
 * Renders macOS virtual display HEVC/H.265 frames directly onto a `SurfaceView` via `MediaCodec`
 * while forwarding multi-touch & S-Pen/stylus pressure + tilt coordinates back to macOS over mTLS.
 */
class SidecarDisplayActivity : ComponentActivity() {

    private lateinit var sidecarModule: SidecarDisplayModule

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        enterImmersiveMode()

        sidecarModule = MacConnectApplication.repository(this).v2Bridge.sidecarDisplay

        setContent {
            MaterialTheme(colorScheme = SidecarObsidianColorScheme) {
                val state by sidecarModule.state.collectAsStateWithLifecycle()
                SidecarDisplayScreen(
                    state = state,
                    onSurfaceReady = { surface ->
                        sidecarModule.attachSurfaceAndStartDecoder(surface)
                    },
                    onSurfaceDestroyed = {
                        sidecarModule.detachSurface()
                    },
                    onMotionEvent = { event, width, height ->
                        dispatchPointerEvent(state.sessionId, event, width, height)
                    },
                    onDisconnect = {
                        sidecarModule.stopSession(notifyMac = true)
                        finish()
                    }
                )
            }
        }
    }

    override fun onDestroy() {
        if (::sidecarModule.isInitialized) {
            sidecarModule.detachSurface()
        }
        super.onDestroy()
    }

    private fun enterImmersiveMode() {
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        controller.hide(WindowInsetsCompat.Type.systemBars())
    }

    private fun dispatchPointerEvent(
        sessionId: String?,
        event: MotionEvent,
        width: Int,
        height: Int
    ) {
        val sid = sessionId ?: return
        val action = event.actionMasked
        if (action == MotionEvent.ACTION_MOVE || action == MotionEvent.ACTION_HOVER_MOVE) {
            for (idx in 0 until event.pointerCount) {
                SidecarTouchMapper.fromMotionEvent(sid, event, idx, width, height)
                    ?.let { sidecarModule.sendTouchEvent(it) }
            }
        } else {
            val idx = event.actionIndex.coerceIn(0, (event.pointerCount - 1).coerceAtLeast(0))
            SidecarTouchMapper.fromMotionEvent(sid, event, idx, width, height)
                ?.let { sidecarModule.sendTouchEvent(it) }
        }
    }
}

@SuppressLint("ClickableViewAccessibility")
@Composable
private fun SidecarDisplayScreen(
    state: SidecarDisplayState,
    onSurfaceReady: (android.view.Surface) -> Unit,
    onSurfaceDestroyed: () -> Unit,
    onMotionEvent: (MotionEvent, Int, Int) -> Unit,
    onDisconnect: () -> Unit
) {
    var hudVisible by remember { mutableStateOf(true) }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .testTag("sidecar_surface_container")
    ) {
        AndroidView(
            modifier = Modifier.fillMaxSize(),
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
                    setOnTouchListener { view, event ->
                        onMotionEvent(event, view.width.coerceAtLeast(1), view.height.coerceAtLeast(1))
                        true
                    }
                    setOnHoverListener { view, event ->
                        onMotionEvent(event, view.width.coerceAtLeast(1), view.height.coerceAtLeast(1))
                        true
                    }
                }
            }
        )

        // Collapsible Floating Obsidian-Slate HUD
        Box(
            modifier = Modifier
                .align(Alignment.TopCenter)
                .safeDrawingPadding()
                .padding(top = 12.dp, start = 16.dp, end = 16.dp)
        ) {
            AnimatedVisibility(
                visible = hudVisible,
                enter = fadeIn(),
                exit = fadeOut()
            ) {
                Surface(
                    shape = RoundedCornerShape(24.dp),
                    color = MaterialTheme.colorScheme.surface.copy(alpha = 0.92f),
                    tonalElevation = 4.dp,
                    modifier = Modifier.border(
                        width = 1.dp,
                        color = MaterialTheme.colorScheme.surfaceVariant,
                        shape = RoundedCornerShape(24.dp)
                    )
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .size(8.dp)
                                .background(
                                    color = if (state.errorMessage == null && state.active) {
                                        MaterialTheme.colorScheme.secondary
                                    } else {
                                        MaterialTheme.colorScheme.primary
                                    },
                                    shape = CircleShape
                                )
                        )
                        Icon(
                            imageVector = Icons.Default.Tv,
                            contentDescription = stringResource(R.string.sidecar_display_title),
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(18.dp)
                        )
                        Text(
                            text = "${state.width}×${state.height} · ${state.liveFps.toInt().coerceAtLeast(0)} FPS · ${state.codec.uppercase()}",
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                        if (state.lastStylusPressure != null) {
                            Icon(
                                imageVector = Icons.Default.Edit,
                                contentDescription = stringResource(R.string.sidecar_stylus_active),
                                tint = MaterialTheme.colorScheme.secondary,
                                modifier = Modifier.size(16.dp)
                            )
                        }
                        IconButton(
                            onClick = { hudVisible = false },
                            modifier = Modifier.testTag("sidecar_hud_toggle_button")
                        ) {
                            Icon(
                                imageVector = Icons.Default.VisibilityOff,
                                contentDescription = stringResource(R.string.sidecar_hide_hud),
                                tint = MaterialTheme.colorScheme.onSurface
                            )
                        }
                        IconButton(
                            onClick = onDisconnect,
                            modifier = Modifier.testTag("sidecar_disconnect_button")
                        ) {
                            Icon(
                                imageVector = Icons.Default.Close,
                                contentDescription = stringResource(R.string.sidecar_disconnect),
                                tint = Color(0xFFFB7185)
                            )
                        }
                    }
                }
            }
        }

        if (!hudVisible) {
            Surface(
                shape = CircleShape,
                color = MaterialTheme.colorScheme.surface.copy(alpha = 0.72f),
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .safeDrawingPadding()
                    .padding(12.dp)
                    .border(1.dp, MaterialTheme.colorScheme.surfaceVariant, CircleShape)
            ) {
                IconButton(
                    onClick = { hudVisible = true },
                    modifier = Modifier.testTag("sidecar_hud_show_button")
                ) {
                    Icon(
                        imageVector = Icons.Default.Visibility,
                        contentDescription = stringResource(R.string.sidecar_show_hud),
                        tint = MaterialTheme.colorScheme.primary
                    )
                }
            }
        }

        state.errorMessage?.let { error ->
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surface.copy(alpha = 0.94f),
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .safeDrawingPadding()
                    .padding(16.dp)
                    .border(1.dp, Color(0xFFFB7185), RoundedCornerShape(16.dp))
            ) {
                Text(
                    text = error,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp)
                )
            }
        }
    }
}
