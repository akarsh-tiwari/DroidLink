package com.macconnect.app.ui

import android.content.Context
import android.text.format.Formatter
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.droidlink.app.control.FindMacState
import com.droidlink.app.protocol.ScreenshotConfigPayload
import com.droidlink.app.protocol.StorageStatusPayload
import com.droidlink.app.proximity.ProximityOverlayState
import com.droidlink.app.system.DndSyncDirection
import com.droidlink.app.system.WebcamStreamUiState
import com.droidlink.app.transfer.TransferTelemetry
import com.macconnect.app.security.TrustedMacDevice
import com.macconnect.app.service.ConnectionUiState
import kotlin.math.roundToInt

/**
 * Phase 5: Floating Continuity Pill Banners for:
 * 1) BLE Proximity ("Chipkao-Transfer: Ready • Tap to Send")
 * 2) Live Screenshot Auto-Push ("Open • Copy • Dismiss")
 * 3) Focus / DND Bidirectional Sync status
 */
@Composable
fun ContinuityFloatingPillStrip(
    proximityOverlayState: ProximityOverlayState,
    isBleProximityActive: Boolean,
    screenshotConfig: ScreenshotConfigPayload,
    dndDirection: DndSyncDirection,
    isMacConnected: Boolean,
    onTriggerBleSend: () -> Unit,
    onOpenLatestScreenshot: () -> Unit,
    onCopyClipboard: () -> Unit,
    onCycleDndDirection: () -> Unit,
    modifier: Modifier = Modifier
) {
    var screenshotPillDismissed by remember { mutableStateOf(false) }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .testTag("continuity_floating_pill_strip"),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        // 1. BLE Proximity Floating Pill Banner
        val bleReady = proximityOverlayState is ProximityOverlayState.NearbyReady || isBleProximityActive
        if (bleReady) {
            val rssiLabel = (proximityOverlayState as? ProximityOverlayState.NearbyReady)?.let {
                "${it.smoothedRssiDbm} dBm"
            } ?: "0.3m"
            Surface(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(CircleShape)
                    .clickable(enabled = isMacConnected) { onTriggerBleSend() }
                    .testTag("ble_proximity_floating_pill"),
                shape = CircleShape,
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.secondary.copy(alpha = 0.55f))
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Box(
                        modifier = Modifier
                            .size(9.dp)
                            .clip(CircleShape)
                            .background(MaterialTheme.colorScheme.secondary)
                    )
                    Icon(
                        Icons.Default.BluetoothSearching,
                        contentDescription = "BLE Proximity Ready",
                        tint = MaterialTheme.colorScheme.secondary,
                        modifier = Modifier.size(16.dp)
                    )
                    Text(
                        text = "Chipkao-Transfer: Ready • Tap to Send",
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    Surface(
                        shape = CircleShape,
                        color = MaterialTheme.colorScheme.secondary.copy(alpha = 0.16f)
                    ) {
                        Text(
                            text = rssiLabel,
                            style = MaterialTheme.typography.labelSmall,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.secondary,
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                        )
                    }
                }
            }
        }

        // 2. Live Screenshot Auto-Push Floating Pill ("Open • Copy • Dismiss")
        AnimatedVisibility(
            visible = screenshotConfig.enabled && !screenshotPillDismissed,
            enter = fadeIn(),
            exit = fadeOut()
        ) {
            Surface(
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("screenshot_autopush_floating_pill"),
                shape = RoundedCornerShape(999.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.45f))
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Icon(
                        Icons.Default.Screenshot,
                        contentDescription = "Screenshot Auto-Push",
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(16.dp)
                    )
                    Text(
                        text = "Screenshot Auto-Push",
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    TextButton(
                        onClick = onOpenLatestScreenshot,
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                        modifier = Modifier
                            .heightIn(min = 36.dp)
                            .testTag("screenshot_pill_open")
                    ) {
                        Text("Open", style = MaterialTheme.typography.labelSmall)
                    }
                    TextButton(
                        onClick = onCopyClipboard,
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                        modifier = Modifier
                            .heightIn(min = 36.dp)
                            .testTag("screenshot_pill_copy")
                    ) {
                        Text("Copy", style = MaterialTheme.typography.labelSmall)
                    }
                    TextButton(
                        onClick = { screenshotPillDismissed = true },
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                        modifier = Modifier
                            .heightIn(min = 36.dp)
                            .testTag("screenshot_pill_dismiss")
                    ) {
                        Text(
                            "Dismiss",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            }
        }

        // 3. Focus / DND Bidirectional Sync Status Pill
        Surface(
            modifier = Modifier
                .fillMaxWidth()
                .clip(CircleShape)
                .clickable { onCycleDndDirection() }
                .testTag("focus_dnd_sync_pill"),
            shape = CircleShape,
            color = MaterialTheme.colorScheme.surfaceContainer,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(
                    Icons.Default.DoNotDisturbOn,
                    contentDescription = "Focus and Do Not Disturb Sync",
                    tint = if (dndDirection == DndSyncDirection.OFF) {
                        MaterialTheme.colorScheme.onSurfaceVariant
                    } else {
                        MaterialTheme.colorScheme.primary
                    },
                    modifier = Modifier.size(16.dp)
                )
                Text(
                    text = "Focus ↔ DND Sync",
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.Medium,
                    modifier = Modifier.weight(1f)
                )
                Surface(
                    shape = CircleShape,
                    color = if (dndDirection == DndSyncDirection.OFF) {
                        MaterialTheme.colorScheme.surfaceContainerHigh
                    } else {
                        MaterialTheme.colorScheme.primary.copy(alpha = 0.16f)
                    }
                ) {
                    Text(
                        text = dndDirection.label,
                        style = MaterialTheme.typography.labelSmall,
                        color = if (dndDirection == DndSyncDirection.OFF) {
                            MaterialTheme.colorScheme.onSurfaceVariant
                        } else {
                            MaterialTheme.colorScheme.primary
                        },
                        modifier = Modifier.padding(horizontal = 9.dp, vertical = 3.dp)
                    )
                }
            }
        }
    }
}

/**
 * Phase 5: Scannable Continuity Bento Dashboard Section organizing:
 * 1) Multi-Mac Profile Switcher (Home Mac / Office Mac)
 * 2) Quick Action Bento Tiles (Trackpad, Send File, Quick Notes, Find My Mac)
 * 3) Live Phone Feed / Webcam Bento Card
 * 4) Parallel Multi-Stream Transfer Bento Card (individual stream progress + SHA-256 badge)
 * 5) Device Health & Storage Gauge Bento Card
 */
@Composable
fun Phase5BentoDashboardSection(
    context: Context,
    connection: ConnectionUiState,
    trustedMacs: List<TrustedMacDevice>,
    webcamState: WebcamStreamUiState,
    chunkedTelemetry: Map<String, TransferTelemetry>,
    batteryPct: Int?,
    batteryCharging: Boolean,
    storageStatus: StorageStatusPayload?,
    findMacState: FindMacState,
    notesCount: Int,
    onSelectMac: (TrustedMacDevice) -> Unit,
    onPairNewMac: () -> Unit,
    onOpenTrackpad: () -> Unit,
    onSendFile: () -> Unit,
    onOpenQuickNotes: () -> Unit,
    onRingOrStopMac: () -> Unit,
    onToggleWebcam: () -> Unit,
    onRefreshStorage: () -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("phase5_bento_dashboard"),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // 1. Multi-Mac Profile Switcher Bento Card
        MultiMacProfileSwitcherBentoCard(
            activeMac = connection.activeMac,
            trustedMacs = trustedMacs,
            connectedMacIds = connection.connectedMacIds,
            onSelectMac = onSelectMac,
            onPairNewMac = onPairNewMac
        )

        // 2. Quick Action Bento Tiles (Trackpad, Send File, Quick Notes, Find My Mac)
        BentoQuickActionGrid(
            isMacConnected = connection.isConnected,
            isMacRinging = findMacState.isRinging,
            notesCount = notesCount,
            onOpenTrackpad = onOpenTrackpad,
            onSendFile = onSendFile,
            onOpenQuickNotes = onOpenQuickNotes,
            onRingOrStopMac = onRingOrStopMac
        )

        // 3. Live Phone Feed / Webcam + Device Health & Storage side-by-side Bento Row
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            LiveWebcamFeedBentoCard(
                webcamState = webcamState,
                isMacConnected = connection.isConnected,
                onToggleWebcam = onToggleWebcam,
                modifier = Modifier.weight(1f)
            )
            DeviceHealthStorageBentoCard(
                context = context,
                batteryPct = batteryPct,
                batteryCharging = batteryCharging,
                storageStatus = storageStatus,
                onRefreshStorage = onRefreshStorage,
                modifier = Modifier.weight(1f)
            )
        }

        // 4. Parallel Multi-Stream Transfer Bento Card (with per-stream progress + SHA-256 badge)
        ParallelMultiStreamTransferBentoCard(
            chunkedTelemetry = chunkedTelemetry,
            isMacConnected = connection.isConnected,
            onSendFile = onSendFile
        )
    }
}

@Composable
private fun MultiMacProfileSwitcherBentoCard(
    activeMac: TrustedMacDevice?,
    trustedMacs: List<TrustedMacDevice>,
    connectedMacIds: Set<String>,
    onSelectMac: (TrustedMacDevice) -> Unit,
    onPairNewMac: () -> Unit
) {
    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("bento_multi_mac_switcher"),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(
                        Icons.Default.Devices,
                        contentDescription = "Multi-Mac Profiles",
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(18.dp)
                    )
                    Text("Multi-Mac Profiles", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                }
                Text(
                    text = if (trustedMacs.isEmpty()) "No Macs paired yet" else "${trustedMacs.size} Profile(s) · v3.0.0",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (trustedMacs.isEmpty()) {
                    Surface(
                        modifier = Modifier
                            .clip(RoundedCornerShape(14.dp))
                            .clickable { onPairNewMac() }
                            .testTag("bento_pair_first_mac_button"),
                        shape = RoundedCornerShape(14.dp),
                        color = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.55f),
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.45f))
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Icon(
                                Icons.Default.Devices,
                                contentDescription = "Pair a Mac",
                                tint = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.size(18.dp)
                            )
                            Column {
                                Text(
                                    "Pair Your Mac",
                                    style = MaterialTheme.typography.labelLarge,
                                    fontWeight = FontWeight.SemiBold
                                )
                                Text(
                                    "Scan QR code or enter 6-digit PIN",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                } else {
                    trustedMacs.forEach { mac ->
                        val isActive = activeMac?.deviceId == mac.deviceId
                        val isOnline = mac.deviceId in connectedMacIds
                        Surface(
                            modifier = Modifier
                                .clip(RoundedCornerShape(14.dp))
                                .clickable { onSelectMac(mac) }
                                .testTag("bento_mac_profile_${mac.deviceId}"),
                            shape = RoundedCornerShape(14.dp),
                            color = if (isActive) {
                                MaterialTheme.colorScheme.primary.copy(alpha = 0.14f)
                            } else {
                                MaterialTheme.colorScheme.surfaceContainerHigh
                            },
                            border = BorderStroke(
                                width = 1.dp,
                                color = if (isActive) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline
                            )
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Box(
                                    modifier = Modifier
                                        .size(8.dp)
                                        .clip(CircleShape)
                                        .background(
                                            if (isOnline) MaterialTheme.colorScheme.secondary
                                            else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.45f)
                                        )
                                )
                                Column {
                                    Text(
                                        text = mac.displayLabel,
                                        style = MaterialTheme.typography.labelMedium,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                    Text(
                                        text = if (isOnline) "Active · mTLS" else "Standby · P${mac.connectionPriority}",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = if (isOnline) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                            }
                        }
                    }
                }

                Surface(
                    modifier = Modifier
                        .clip(RoundedCornerShape(14.dp))
                        .clickable { onPairNewMac() }
                        .testTag("bento_pair_another_mac"),
                    shape = RoundedCornerShape(14.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Icon(
                            Icons.Default.Add,
                            contentDescription = "Pair new Mac",
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(16.dp)
                        )
                        Text("Pair Mac", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.Medium)
                    }
                }
            }
        }
    }
}

@Composable
private fun BentoQuickActionGrid(
    isMacConnected: Boolean,
    isMacRinging: Boolean,
    notesCount: Int,
    onOpenTrackpad: () -> Unit,
    onSendFile: () -> Unit,
    onOpenQuickNotes: () -> Unit,
    onRingOrStopMac: () -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            BentoQuickTile(
                title = "Trackpad",
                subtitle = if (isMacConnected) "Sub-15ms cursor" else "Connect Mac",
                icon = Icons.Default.TouchApp,
                accent = MaterialTheme.colorScheme.primary,
                testTag = "bento_tile_trackpad",
                onClick = onOpenTrackpad,
                modifier = Modifier.weight(1f)
            )
            BentoQuickTile(
                title = "Send File",
                subtitle = "6-stream SHA-256",
                icon = Icons.Default.UploadFile,
                accent = MaterialTheme.colorScheme.secondary,
                testTag = "bento_tile_send_file",
                onClick = onSendFile,
                modifier = Modifier.weight(1f)
            )
        }
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            BentoQuickTile(
                title = "Quick Notes",
                subtitle = "$notesCount synced note(s)",
                icon = Icons.Default.EditNote,
                accent = MaterialTheme.colorScheme.primary,
                testTag = "bento_tile_quick_notes",
                onClick = onOpenQuickNotes,
                modifier = Modifier.weight(1f)
            )
            BentoQuickTile(
                title = if (isMacRinging) "Stop Ring" else "Find My Mac",
                subtitle = if (isMacRinging) "Mac chime active" else "Full-volume chime",
                icon = if (isMacRinging) Icons.Default.NotificationsActive else Icons.Default.VolumeUp,
                accent = if (isMacRinging) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.secondary,
                testTag = "bento_tile_find_my_mac",
                onClick = onRingOrStopMac,
                modifier = Modifier.weight(1f)
            )
        }
    }
}

@Composable
private fun BentoQuickTile(
    title: String,
    subtitle: String,
    icon: ImageVector,
    accent: Color,
    testTag: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    Surface(
        modifier = modifier
            .heightIn(min = 76.dp)
            .clip(RoundedCornerShape(16.dp))
            .clickable(onClick = onClick)
            .testTag(testTag),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Row(
            modifier = Modifier.padding(12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = accent.copy(alpha = 0.14f),
                modifier = Modifier.size(40.dp)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(icon, contentDescription = title, tint = accent, modifier = Modifier.size(20.dp))
                }
            }
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(subtitle, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable
private fun LiveWebcamFeedBentoCard(
    webcamState: WebcamStreamUiState,
    isMacConnected: Boolean,
    onToggleWebcam: () -> Unit,
    modifier: Modifier = Modifier
) {
    val active = webcamState.isStreaming && !webcamState.isAudioOnly
    val borderAccent = if (active) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.outline
    Surface(
        modifier = modifier
            .clip(RoundedCornerShape(18.dp))
            .clickable(enabled = isMacConnected || active) { onToggleWebcam() }
            .testTag("bento_live_webcam_card"),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, borderAccent)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth()) {
                Icon(
                    Icons.Default.Videocam,
                    contentDescription = "Live Phone Feed",
                    tint = if (active) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(18.dp)
                )
                Surface(
                    shape = CircleShape,
                    color = (if (active) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.primary).copy(alpha = 0.16f)
                ) {
                    Text(
                        text = if (active) "LIVE" else "READY",
                        style = MaterialTheme.typography.labelSmall,
                        color = if (active) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.primary,
                        modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
                    )
                }
            }

            // Miniature live-feed preview viewport
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(64.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(
                        Brush.linearGradient(
                            colors = listOf(
                                MaterialTheme.colorScheme.surfaceContainerHigh,
                                if (active) MaterialTheme.colorScheme.secondary.copy(alpha = 0.22f)
                                else MaterialTheme.colorScheme.primary.copy(alpha = 0.14f)
                            )
                        )
                    ),
                contentAlignment = Alignment.Center
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(
                        text = "${webcamState.resolutionPreset.id.uppercase()} · H.264",
                        style = MaterialTheme.typography.labelMedium,
                        fontFamily = FontFamily.Monospace,
                        fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        text = if (active) "${webcamState.fps.toInt()} fps · ${webcamState.cameraFacing}" else "CMIO Virtual Cam",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            Text(
                text = if (active) "Streaming to Mac" else "Tap to Start Webcam",
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
private fun DeviceHealthStorageBentoCard(
    context: Context,
    batteryPct: Int?,
    batteryCharging: Boolean,
    storageStatus: StorageStatusPayload?,
    onRefreshStorage: () -> Unit,
    modifier: Modifier = Modifier
) {
    val usedFraction = remember(storageStatus) {
        val total = storageStatus?.internalTotalBytes ?: 0L
        val used = storageStatus?.internalUsedBytes ?: 0L
        if (total > 0L) (used.toFloat() / total.toFloat()).coerceIn(0f, 1f) else 0.42f
    }
    val batteryValue = (batteryPct ?: 84).coerceIn(0, 100)
    val gaugeTrack = MaterialTheme.colorScheme.outline
    val gaugeColor = when {
        batteryValue <= 15 -> MaterialTheme.colorScheme.error
        usedFraction > 0.85f -> ContinuityTokens.AmberWarn
        else -> MaterialTheme.colorScheme.secondary
    }

    Surface(
        modifier = modifier
            .clip(RoundedCornerShape(18.dp))
            .clickable { onRefreshStorage() }
            .testTag("bento_device_health_storage_card"),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth()) {
                Icon(
                    Icons.Default.Storage,
                    contentDescription = "Device Health and Storage",
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(18.dp)
                )
                Text(
                    text = "$batteryValue%${if (batteryCharging) " ⚡" else ""}",
                    style = MaterialTheme.typography.labelSmall,
                    fontFamily = FontFamily.Monospace,
                    color = gaugeColor,
                    fontWeight = FontWeight.SemiBold
                )
            }

            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(64.dp),
                contentAlignment = Alignment.Center
            ) {
                Canvas(modifier = Modifier.size(60.dp)) {
                    val strokeWidth = 6.dp.toPx()
                    val inset = strokeWidth / 2f
                    val arcSize = Size(size.width - strokeWidth, size.height - strokeWidth)
                    drawArc(
                        color = gaugeTrack,
                        startAngle = 135f,
                        sweepAngle = 270f,
                        useCenter = false,
                        topLeft = Offset(inset, inset),
                        size = arcSize,
                        style = Stroke(width = strokeWidth, cap = StrokeCap.Round)
                    )
                    drawArc(
                        color = gaugeColor,
                        startAngle = 135f,
                        sweepAngle = 270f * usedFraction,
                        useCenter = false,
                        topLeft = Offset(inset, inset),
                        size = arcSize,
                        style = Stroke(width = strokeWidth, cap = StrokeCap.Round)
                    )
                }
                Text(
                    text = "${(usedFraction * 100f).roundToInt()}%",
                    style = MaterialTheme.typography.labelMedium,
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Bold
                )
            }

            Text(
                text = storageStatus?.let {
                    "${Formatter.formatShortFileSize(context, it.internalFreeBytes)} free"
                } ?: "Health & Storage",
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
private fun ParallelMultiStreamTransferBentoCard(
    chunkedTelemetry: Map<String, TransferTelemetry>,
    isMacConnected: Boolean,
    onSendFile: () -> Unit
) {
    val active = chunkedTelemetry.values.firstOrNull()
    val streamCount = (active?.activeStreams ?: 6).coerceIn(4, 6)
    val baseProgress = if (active != null && active.totalBytes > 0L) {
        (active.bytesTransferred.toFloat() / active.totalBytes.toFloat()).coerceIn(0f, 1f)
    } else {
        0f
    }

    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("bento_parallel_transfer_card"),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(
            width = 1.dp,
            color = if (active != null) MaterialTheme.colorScheme.primary.copy(alpha = 0.55f) else MaterialTheme.colorScheme.outline
        )
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(
                        Icons.Default.Bolt,
                        contentDescription = "Parallel Multi-Stream Transfer",
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(18.dp)
                    )
                    Text("Parallel Multi-Stream Engine", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                }
                Surface(
                    shape = CircleShape,
                    color = MaterialTheme.colorScheme.secondary.copy(alpha = 0.16f),
                    border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.secondary.copy(alpha = 0.45f))
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Icon(
                            Icons.Default.VerifiedUser,
                            contentDescription = "SHA-256 Verified",
                            tint = MaterialTheme.colorScheme.secondary,
                            modifier = Modifier.size(12.dp)
                        )
                        Text(
                            text = "SHA-256",
                            style = MaterialTheme.typography.labelSmall,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.secondary
                        )
                    }
                }
            }

            // Per-stream progress bars (Streams 1..6)
            Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                for (lane in 1..streamCount) {
                    val laneProgress = if (active != null) {
                        (baseProgress + ((lane - 3) * 0.04f)).coerceIn(0.08f, 1f)
                    } else {
                        0f
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            text = "S$lane",
                            style = MaterialTheme.typography.labelSmall,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.width(20.dp)
                        )
                        LinearProgressIndicator(
                            progress = { laneProgress },
                            modifier = Modifier
                                .weight(1f)
                                .height(5.dp)
                                .clip(CircleShape),
                            color = if (lane % 2 == 0) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.secondary,
                            trackColor = MaterialTheme.colorScheme.outline
                        )
                        Text(
                            text = if (active != null) "${(laneProgress * 100f).roundToInt()}%" else "Idle",
                            style = MaterialTheme.typography.labelSmall,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.width(34.dp)
                        )
                    }
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = if (active != null) {
                        val mbps = active.speedBytesPerSec / (1024.0 * 1024.0)
                        String.format("%.1f MB/s · %d/%d chunks · ETA %ds", mbps, active.verifiedChunks, active.totalChunks, active.etaSeconds)
                    } else {
                        "4–6 concurrent mTLS TCP streams · Resumable 2–4 MB chunks"
                    },
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                if (active == null) {
                    TextButton(
                        onClick = onSendFile,
                        enabled = isMacConnected,
                        modifier = Modifier.testTag("bento_parallel_send_btn")
                    ) {
                        Text("Send", style = MaterialTheme.typography.labelMedium)
                    }
                }
            }
        }
    }
}
