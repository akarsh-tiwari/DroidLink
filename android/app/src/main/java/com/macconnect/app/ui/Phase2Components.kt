package com.macconnect.app.ui

import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.VolumeOff
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.droidlink.app.audio.AudioOutputRoute
import com.droidlink.app.audio.ReverseAudioUiState
import com.droidlink.app.protocol.ProximityUnlockChallengePayload
import com.droidlink.app.proximity.ProximityAutoLockUiState
import com.droidlink.app.proximity.ProximityLockPolicy
import com.droidlink.app.proximity.ProximityLockState
import com.droidlink.app.system.WebcamStreamUiState
import kotlin.math.roundToInt

/**
 * Launch card in Continuity Hub opening the full-screen Wireless Trackpad & Keyboard (#6).
 */
@Composable
fun WirelessTrackpadLaunchCard(
    isMacConnected: Boolean,
    macName: String,
    onOpenTrackpad: () -> Unit
) {
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outlineVariant)
    ) {
        Row(
            modifier = Modifier.padding(14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Surface(
                shape = RoundedCornerShape(14.dp),
                color = MaterialTheme.colorScheme.primaryContainer,
                modifier = Modifier.size(48.dp)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        Icons.Default.TouchApp,
                        contentDescription = "Wireless Trackpad",
                        tint = MaterialTheme.colorScheme.onPrimaryContainer
                    )
                }
            }
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    "Wireless Trackpad & Keyboard",
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold
                )
                Text(
                    "Sub-15ms cursor, multi-touch scroll, pinch zoom & ⌘ shortcuts for $macName",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            Button(
                onClick = onOpenTrackpad,
                enabled = isMacConnected,
                modifier = Modifier
                    .heightIn(min = 48.dp)
                    .testTag("open_trackpad_button")
            ) {
                Text("Open")
            }
        }
    }
}

/**
 * Mac Audio -> Android Phone low-latency Reverse Audio control card (#9).
 */
@Composable
fun ReverseAudioControlCard(
    state: ReverseAudioUiState,
    isMacConnected: Boolean,
    onStartStop: () -> Unit,
    onVolumeChange: (Float) -> Unit,
    onToggleMute: () -> Unit,
    onSelectRoute: (AudioOutputRoute) -> Unit
) {
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(
            width = 0.5.dp,
            color = if (state.isStreaming) MaterialTheme.colorScheme.secondary.copy(alpha = 0.55f)
            else MaterialTheme.colorScheme.outlineVariant
        )
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Icon(
                    Icons.Default.Headphones,
                    contentDescription = "Reverse Audio Streaming",
                    tint = if (state.isStreaming) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.primary
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        "Mac Audio to Phone",
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        if (state.isStreaming) {
                            "${state.activeCodec.uppercase()} · ${state.sampleRateHz / 1000} kHz · Jitter ${"%.1f".format(state.jitterMs)} ms · ${state.activeDeviceName}"
                        } else {
                            "Stream Mac system audio natively via ScreenCaptureKit to phone or Bluetooth earphones"
                        },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Button(
                    onClick = onStartStop,
                    enabled = isMacConnected || state.isStreaming,
                    colors = if (state.isStreaming) {
                        ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error)
                    } else {
                        ButtonDefaults.buttonColors()
                    },
                    modifier = Modifier
                        .heightIn(min = 48.dp)
                        .testTag("reverse_audio_start_stop_button")
                ) {
                    Text(if (state.isStreaming) "Stop" else "Listen")
                }
            }

            state.lastError?.let { err ->
                Text(
                    text = err,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.error
                )
            }

            // Volume + Mute Row
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                IconButton(
                    onClick = onToggleMute,
                    modifier = Modifier
                        .size(48.dp)
                        .testTag("reverse_audio_mute_button")
                ) {
                    Icon(
                        if (state.isMuted) Icons.AutoMirrored.Filled.VolumeOff else Icons.AutoMirrored.Filled.VolumeUp,
                        contentDescription = if (state.isMuted) "Unmute Mac Audio" else "Mute Mac Audio"
                    )
                }
                Slider(
                    value = if (state.isMuted) 0f else state.volume,
                    onValueChange = onVolumeChange,
                    valueRange = 0f..1f,
                    modifier = Modifier
                        .weight(1f)
                        .testTag("reverse_audio_volume_slider")
                )
                Text(
                    text = "${((if (state.isMuted) 0f else state.volume) * 100f).roundToInt()}%",
                    style = MaterialTheme.typography.labelMedium
                )
            }

            // Output Audio Route Chips (Auto, Speaker, Bluetooth, Wired)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                state.availableRoutes.forEach { route ->
                    FilterChip(
                        selected = state.selectedRoute == route,
                        onClick = { onSelectRoute(route) },
                        label = { Text(route.displayLabel) },
                        leadingIcon = {
                            Icon(
                                when (route) {
                                    AudioOutputRoute.AUTO -> Icons.Default.AutoAwesome
                                    AudioOutputRoute.SPEAKER -> Icons.Default.SpeakerPhone
                                    AudioOutputRoute.BLUETOOTH -> Icons.Default.BluetoothAudio
                                    AudioOutputRoute.WIRED_HEADSET -> Icons.Default.Headset
                                },
                                contentDescription = null,
                                modifier = Modifier.size(16.dp)
                            )
                        },
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .testTag("reverse_audio_route_${route.name.lowercase()}")
                    )
                }
            }
        }
    }
}

/**
 * Standalone Android -> Mac Native Virtual Microphone card (zero BlackHole, #10).
 */
@Composable
fun VirtualMicStandaloneCard(
    state: WebcamStreamUiState,
    isMacConnected: Boolean,
    onStartStopMicOnly: () -> Unit,
    onToggleMute: () -> Unit
) {
    val micActive = state.isStreaming && state.isAudioOnly
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(
            width = 0.5.dp,
            color = if (micActive) MaterialTheme.colorScheme.primary.copy(alpha = 0.55f)
            else MaterialTheme.colorScheme.outlineVariant
        )
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Icon(
                    if (state.micMuted) Icons.Default.MicOff else Icons.Default.Mic,
                    contentDescription = "Virtual Microphone",
                    tint = if (micActive) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        "Native Virtual Microphone",
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        when {
                            micActive -> "Streaming 48 kHz voice audio to DroidLink Virtual Mic (zero BlackHole)"
                            state.macVirtualMicRegistered -> "DroidLink Virtual Mic active in macOS Sound Input"
                            else -> "Use Android mic on Mac with AEC & Noise Suppression (no BlackHole needed)"
                        },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Button(
                    onClick = onStartStopMicOnly,
                    enabled = isMacConnected || micActive,
                    colors = if (micActive) {
                        ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error)
                    } else {
                        ButtonDefaults.buttonColors()
                    },
                    modifier = Modifier
                        .heightIn(min = 48.dp)
                        .testTag("virtual_mic_start_stop_button")
                ) {
                    Text(if (micActive) "Stop" else "Mic Only")
                }
            }

            if (state.isStreaming) {
                LinearProgressIndicator(
                    progress = { state.micLevel.coerceIn(0f, 1f) },
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(6.dp)
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        if (state.aecActive) {
                            AssistChip(onClick = {}, label = { Text("AEC On") })
                        }
                        if (state.nsActive) {
                            AssistChip(onClick = {}, label = { Text("Noise Suppress") })
                        }
                    }
                    OutlinedButton(
                        onClick = onToggleMute,
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .testTag("virtual_mic_mute_button")
                    ) {
                        Text(if (state.micMuted) "Unmute" else "Mute Mic")
                    }
                }
            }
        }
    }
}

/**
 * BLE Proximity Auto-Lock & Biometric-Gated Auto-Unlock settings card (#15).
 */
@Composable
fun ProximityAutoLockCard(
    state: ProximityAutoLockUiState,
    onUpdatePolicy: ((ProximityLockPolicy) -> ProximityLockPolicy) -> Unit
) {
    val policy = state.policy
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outlineVariant)
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(Icons.Default.LockClock, contentDescription = "BLE Proximity Auto-Lock")
                    Text(
                        "BLE Proximity Auto-Lock & Unlock",
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold
                    )
                }
                state.filteredRssiDbm?.let { rssi ->
                    AssistChip(
                        onClick = {},
                        label = {
                            val suffix = if (state.lockState == ProximityLockState.AWAY_GRACE && state.awayCountdownSeconds > 0) {
                                " · ${state.awayCountdownSeconds}s"
                            } else ""
                            Text("${rssi.roundToInt()} dBm$suffix")
                        }
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Auto-Lock Mac When Walking Away", style = MaterialTheme.typography.bodyMedium)
                    Text(
                        "Kalman-filtered BLE RSSI lock after ${policy.awayGraceSeconds}s grace timer",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Switch(
                    checked = policy.autoLockEnabled,
                    onCheckedChange = { enabled -> onUpdatePolicy { it.copy(autoLockEnabled = enabled) } },
                    modifier = Modifier.testTag("proximity_autolock_switch")
                )
            }

            if (policy.autoLockEnabled) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        "Far Lock Threshold: ${policy.farThresholdDbm.roundToInt()} dBm  •  Grace Timer: ${policy.awayGraceSeconds}s",
                        style = MaterialTheme.typography.labelMedium
                    )
                    Slider(
                        value = policy.farThresholdDbm.toFloat(),
                        onValueChange = { v -> onUpdatePolicy { it.copy(farThresholdDbm = v.toDouble()) } },
                        valueRange = -95f..-64f,
                        modifier = Modifier.testTag("proximity_far_threshold_slider")
                    )
                    Slider(
                        value = policy.awayGraceSeconds.toFloat(),
                        onValueChange = { sec -> onUpdatePolicy { it.copy(awayGraceSeconds = sec.roundToInt()) } },
                        valueRange = 3f..60f,
                        modifier = Modifier.testTag("proximity_grace_timer_slider")
                    )
                }
            }

            HorizontalDivider(thickness = 0.5.dp)

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Opt-In Biometric Auto-Unlock on Return", style = MaterialTheme.typography.bodyMedium)
                    Text(
                        if (state.keychainUnlockConfigured) {
                            "Mac Keychain credential configured · Android biometric confirmation required"
                        } else {
                            "Wakes Mac on return; optional Keychain credential setup available in macOS Settings"
                        },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Switch(
                    checked = policy.autoUnlockEnabled,
                    onCheckedChange = { enabled -> onUpdatePolicy { it.copy(autoUnlockEnabled = enabled) } },
                    modifier = Modifier.testTag("proximity_autounlock_switch")
                )
            }

            if (policy.autoUnlockEnabled) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text("Require Android BiometricPrompt", style = MaterialTheme.typography.bodySmall)
                    Switch(
                        checked = policy.requireBiometricForUnlock,
                        onCheckedChange = { req -> onUpdatePolicy { it.copy(requireBiometricForUnlock = req) } },
                        modifier = Modifier.testTag("proximity_biometric_gate_switch")
                    )
                }

                Text(
                    "macOS SIP & Sandbox boundary: Apple restricts third-party loginwindow bypasses. DroidLink requires explicit opt-in Keychain storage on your Mac plus verified mTLS + HMAC-SHA256 + biometric confirmation, or wakes your Mac for Touch ID if Keychain storage is opted out.",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            state.lastStatusNote?.let { note ->
                Text(
                    note,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.primary
                )
            }
        }
    }
}

/**
 * Biometric-gated proximity unlock approval dialog invoking Android platform [BiometricPrompt] (API 30+).
 */
@Composable
fun ProximityUnlockChallengeDialog(
    challenge: ProximityUnlockChallengePayload,
    onApprove: (biometricVerified: Boolean) -> Unit,
    onDeny: (reason: String) -> Unit
) {
    val context = LocalContext.current
    var authError by remember(challenge.challengeId) { mutableStateOf<String?>(null) }

    fun launchSystemBiometricPrompt() {
        val executor = ContextCompat.getMainExecutor(context)
        val cancellationSignal = CancellationSignal()
        val prompt = BiometricPrompt.Builder(context)
            .setTitle("Unlock ${challenge.macName}")
            .setSubtitle("Verify your identity to confirm proximity unlock")
            .setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
            )
            .build()

        prompt.authenticate(
            cancellationSignal,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                    onApprove(true)
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                    authError = errString?.toString() ?: "Authentication canceled"
                }

                override fun onAuthenticationFailed() {
                    authError = "Biometric not recognized — try again"
                }
            }
        )
    }

    AlertDialog(
        onDismissRequest = { onDeny("Dismissed on Android") },
        icon = { Icon(Icons.Default.Fingerprint, contentDescription = null) },
        title = { Text("Unlock ${challenge.macName}?") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    "Your Mac detected your phone returning nearby over encrypted BLE and requested biometric confirmation to unlock."
                )
                authError?.let { err ->
                    Text(err, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                }
            }
        },
        confirmButton = {
            Button(
                onClick = { launchSystemBiometricPrompt() },
                modifier = Modifier
                    .heightIn(min = 48.dp)
                    .testTag("proximity_unlock_verify_button")
            ) {
                Icon(Icons.Default.Fingerprint, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text("Verify & Unlock")
            }
        },
        dismissButton = {
            TextButton(
                onClick = { onDeny("Denied by user") },
                modifier = Modifier
                    .heightIn(min = 48.dp)
                    .testTag("proximity_unlock_deny_button")
            ) {
                Text("Deny")
            }
        }
    )
}
