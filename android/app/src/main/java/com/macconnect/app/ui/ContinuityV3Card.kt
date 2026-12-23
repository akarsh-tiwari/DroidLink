package com.macconnect.app.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.automirrored.filled.VolumeOff
import androidx.compose.material.icons.filled.Bolt
import androidx.compose.material.icons.filled.Coffee
import androidx.compose.material.icons.filled.DarkMode
import androidx.compose.material.icons.filled.Key
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.NightlightRound
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.ScreenshotMonitor
import androidx.compose.material.icons.filled.Timer
import androidx.compose.material3.Button
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.droidlink.app.productivity.ContinuityV3UiState
import com.droidlink.app.productivity.MacRemoteActionKind
import com.macconnect.app.R

/**
 * DroidLink v3.0.0 Continuity & Productivity Card:
 * - Cross-Device Handoff banner & 1-tap Clipboard/URL handoff push
 * - Allowlisted Mac Quick Actions deck (Lock, Keep Awake, Screenshot, Mute, Dark Mode, Sleep)
 * - Smart Ephemeral 2FA OTP Auto-Bridge toggle
 * - Bidirectional Shared Focus / Pomodoro Timer
 */
@Composable
fun ContinuityV3Card(
    state: ContinuityV3UiState,
    isMacConnected: Boolean,
    onBroadcastHandoff: () -> Unit,
    onResumeIncomingHandoff: () -> Unit,
    onDismissIncomingHandoff: () -> Unit,
    onTriggerMacAction: (MacRemoteActionKind) -> Unit,
    onToggleOtpBridge: (Boolean) -> Unit,
    onStartFocus: (minutes: Int, phase: String, label: String) -> Unit,
    onToggleFocusPause: () -> Unit,
    onResetFocus: () -> Unit,
    modifier: Modifier = Modifier
) {
    Surface(
        modifier = modifier
            .fillMaxWidth()
            .testTag("continuity_v3_card"),
        shape = RoundedCornerShape(22.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        tonalElevation = 2.dp,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            // Header
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .background(MaterialTheme.colorScheme.primaryContainer),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Filled.Bolt,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onPrimaryContainer,
                        modifier = Modifier.size(22.dp)
                    )
                }
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = stringResource(R.string.continuity_v3_title),
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface
                    )
                    Text(
                        text = stringResource(R.string.continuity_v3_subtitle),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            // Incoming Handoff Banner (if Mac/iOS shared an activity)
            state.incomingHandoff?.let { handoff ->
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = MaterialTheme.colorScheme.secondaryContainer,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Filled.OpenInNew,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSecondaryContainer,
                            modifier = Modifier.size(20.dp)
                        )
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = "Continue from ${handoff.sourceDeviceName}",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSecondaryContainer
                            )
                            Text(
                                text = handoff.title,
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                color = MaterialTheme.colorScheme.onSecondaryContainer
                            )
                        }
                        FilledTonalButton(
                            onClick = onResumeIncomingHandoff,
                            modifier = Modifier
                                .heightIn(min = 48.dp)
                                .testTag("continuity_handoff_resume_button")
                        ) {
                            Text("Open")
                        }
                        OutlinedButton(
                            onClick = onDismissIncomingHandoff,
                            modifier = Modifier
                                .heightIn(min = 48.dp)
                                .testTag("continuity_handoff_dismiss_button")
                        ) {
                            Text("Dismiss")
                        }
                    }
                }
            }

            // 1-Tap Handoff Push
            Button(
                onClick = onBroadcastHandoff,
                enabled = isMacConnected,
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 48.dp)
                    .testTag("continuity_handoff_push_button")
            ) {
                Icon(
                    imageVector = Icons.AutoMirrored.Filled.OpenInNew,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(8.dp))
                Text(stringResource(R.string.continuity_handoff_cta))
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            // Mac Quick Actions 2x3 Deck
            Text(
                text = "Mac Quick Actions",
                style = MaterialTheme.typography.labelLarge,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface
            )

            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    MacQuickActionChip(
                        label = "Lock Mac",
                        icon = Icons.Filled.Lock,
                        highlighted = false,
                        enabled = isMacConnected,
                        tag = "mac_action_lock",
                        onClick = { onTriggerMacAction(MacRemoteActionKind.LOCK_SCREEN) },
                        modifier = Modifier.weight(1f)
                    )
                    MacQuickActionChip(
                        label = if (state.macCaffeineActive) "Awake On" else "Keep Awake",
                        icon = Icons.Filled.Coffee,
                        highlighted = state.macCaffeineActive,
                        enabled = isMacConnected,
                        tag = "mac_action_caffeine",
                        onClick = { onTriggerMacAction(MacRemoteActionKind.TOGGLE_CAFFEINE) },
                        modifier = Modifier.weight(1f)
                    )
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    MacQuickActionChip(
                        label = "Mac Shot",
                        icon = Icons.Filled.ScreenshotMonitor,
                        highlighted = false,
                        enabled = isMacConnected,
                        tag = "mac_action_screenshot",
                        onClick = { onTriggerMacAction(MacRemoteActionKind.CAPTURE_SCREENSHOT) },
                        modifier = Modifier.weight(1f)
                    )
                    MacQuickActionChip(
                        label = if (state.macMuted) "Unmute Mac" else "Mute Mac",
                        icon = Icons.AutoMirrored.Filled.VolumeOff,
                        highlighted = state.macMuted,
                        enabled = isMacConnected,
                        tag = "mac_action_mute",
                        onClick = { onTriggerMacAction(MacRemoteActionKind.TOGGLE_MUTE) },
                        modifier = Modifier.weight(1f)
                    )
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    MacQuickActionChip(
                        label = "Dark Mode",
                        icon = Icons.Filled.DarkMode,
                        highlighted = state.macDarkModeEnabled == true,
                        enabled = isMacConnected,
                        tag = "mac_action_dark_mode",
                        onClick = { onTriggerMacAction(MacRemoteActionKind.TOGGLE_DARK_MODE) },
                        modifier = Modifier.weight(1f)
                    )
                    MacQuickActionChip(
                        label = "Sleep Display",
                        icon = Icons.Filled.NightlightRound,
                        highlighted = false,
                        enabled = isMacConnected,
                        tag = "mac_action_sleep",
                        onClick = { onTriggerMacAction(MacRemoteActionKind.SLEEP_DISPLAY) },
                        modifier = Modifier.weight(1f)
                    )
                }
            }

            state.lastMacActionMessage?.let { status ->
                Text(
                    text = status,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.primary
                )
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            // Smart 2FA OTP Auto-Bridge Toggle
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Icon(
                    imageVector = Icons.Filled.Key,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(20.dp)
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = stringResource(R.string.continuity_otp_title),
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Medium,
                        color = MaterialTheme.colorScheme.onSurface
                    )
                    Text(
                        text = state.lastBridgedOtpSender?.let { "Last bridged from $it" }
                            ?: stringResource(R.string.continuity_otp_subtitle),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Switch(
                    checked = state.otpBridgeEnabled,
                    onCheckedChange = onToggleOtpBridge,
                    modifier = Modifier.testTag("continuity_otp_bridge_switch")
                )
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            // Shared Focus / Pomodoro Timer
            val timer = state.focusTimer
            val mins = timer.remainingSeconds / 60
            val secs = timer.remainingSeconds % 60
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(
                        imageVector = Icons.Filled.Timer,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(20.dp)
                    )
                    Column {
                        Text(
                            text = stringResource(R.string.continuity_focus_title),
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = FontWeight.Medium,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                        Text(
                            text = if (timer.phase == "idle") "Synced DND + Pomodoro" else timer.label,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
                Text(
                    text = "%02d:%02d".format(mins, secs),
                    style = MaterialTheme.typography.headlineSmall,
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Bold,
                    color = if (timer.isRunning) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (timer.phase == "idle") {
                    FilledTonalButton(
                        onClick = { onStartFocus(25, "focus", "Deep Focus") },
                        modifier = Modifier
                            .weight(1f)
                            .heightIn(min = 48.dp)
                            .testTag("focus_start_25m_button")
                    ) {
                        Icon(Icons.Filled.PlayArrow, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("25m Focus")
                    }
                    OutlinedButton(
                        onClick = { onStartFocus(5, "short_break", "Short Break") },
                        modifier = Modifier
                            .weight(1f)
                            .heightIn(min = 48.dp)
                            .testTag("focus_start_5m_button")
                    ) {
                        Text("5m Break")
                    }
                } else {
                    FilledTonalButton(
                        onClick = onToggleFocusPause,
                        modifier = Modifier
                            .weight(1f)
                            .heightIn(min = 48.dp)
                            .testTag("focus_pause_resume_button")
                    ) {
                        Icon(
                            imageVector = if (timer.isRunning) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp)
                        )
                        Spacer(Modifier.width(6.dp))
                        Text(if (timer.isRunning) "Pause" else "Resume")
                    }
                    OutlinedButton(
                        onClick = onResetFocus,
                        modifier = Modifier
                            .weight(1f)
                            .heightIn(min = 48.dp)
                            .testTag("focus_reset_button")
                    ) {
                        Icon(Icons.Filled.Refresh, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("Reset")
                    }
                }
            }
        }
    }
}

@Composable
private fun MacQuickActionChip(
    label: String,
    icon: ImageVector,
    highlighted: Boolean,
    enabled: Boolean,
    tag: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    if (highlighted) {
        Button(
            onClick = onClick,
            enabled = enabled,
            modifier = modifier
                .heightIn(min = 48.dp)
                .testTag(tag),
            shape = RoundedCornerShape(14.dp)
        ) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(6.dp))
            Text(label, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    } else {
        FilledTonalButton(
            onClick = onClick,
            enabled = enabled,
            modifier = modifier
                .heightIn(min = 48.dp)
                .testTag(tag),
            shape = RoundedCornerShape(14.dp)
        ) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(6.dp))
            Text(label, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}
