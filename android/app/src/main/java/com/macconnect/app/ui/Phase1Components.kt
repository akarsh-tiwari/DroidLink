package com.macconnect.app.ui

import android.content.Context
import android.text.format.Formatter
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.droidlink.app.proximity.ProximityOverlayState
import com.droidlink.app.system.WebcamResolutionPreset
import com.droidlink.app.system.WebcamStreamUiState
import com.droidlink.app.transfer.TransferTelemetry
import com.droidlink.app.transfer.db.TransferRecordEntity
import com.droidlink.app.transfer.db.TransferStatus
import com.macconnect.app.security.TrustedMacDevice

/**
 * Top-bar Quick-Switch Mac Selector (Many-to-Many Pairing: 1 Android <-> Multiple Macs).
 */
@Composable
fun MacQuickSwitcherChip(
    activeMac: TrustedMacDevice?,
    trustedMacs: List<TrustedMacDevice>,
    connectedMacIds: Set<String>,
    onSelectMac: (TrustedMacDevice) -> Unit,
    onEditProfile: (TrustedMacDevice) -> Unit,
    onPairNewMac: () -> Unit
) {
    var expanded by remember { mutableStateOf(false) }

    Box {
        Surface(
            modifier = Modifier
                .testTag("mac_quick_switcher_chip")
                .clip(CircleShape)
                .clickable { expanded = true },
            shape = CircleShape,
            color = MaterialTheme.colorScheme.surfaceContainerHigh,
            border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(8.dp)
                        .clip(CircleShape)
                        .background(
                            if (activeMac != null) MaterialTheme.colorScheme.secondary
                            else MaterialTheme.colorScheme.outline
                        )
                )
                Text(
                    text = activeMac?.displayLabel ?: if (trustedMacs.isEmpty()) "Pair Mac" else "Select Mac",
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.widthIn(max = 124.dp)
                )
                if (connectedMacIds.size > 1) {
                    Text(
                        text = "+${connectedMacIds.size - 1}",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.primary,
                        fontWeight = FontWeight.Bold
                    )
                }
                Icon(
                    Icons.Default.ArrowDropDown,
                    contentDescription = "Switch active Mac",
                    modifier = Modifier.size(16.dp),
                    tint = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }

        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            modifier = Modifier.widthIn(min = 240.dp)
        ) {
            if (trustedMacs.isEmpty()) {
                DropdownMenuItem(
                    text = { Text("No paired Macs yet") },
                    enabled = false,
                    onClick = {}
                )
            } else {
                trustedMacs.forEach { mac ->
                    val isOnline = mac.deviceId in connectedMacIds
                    val isSelected = activeMac?.deviceId == mac.deviceId
                    DropdownMenuItem(
                        modifier = Modifier.testTag("mac_switcher_item_${mac.deviceId}"),
                        leadingIcon = {
                            Box(
                                modifier = Modifier
                                    .size(9.dp)
                                    .clip(CircleShape)
                                    .background(
                                        when {
                                            isSelected -> MaterialTheme.colorScheme.primary
                                            isOnline -> MaterialTheme.colorScheme.secondary
                                            else -> MaterialTheme.colorScheme.outlineVariant
                                        }
                                    )
                            )
                        },
                        text = {
                            Column {
                                Text(
                                    text = mac.displayLabel,
                                    fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Text(
                                    text = buildString {
                                        append(if (isOnline) "Connected" else "Saved")
                                        append(" · P${mac.connectionPriority}")
                                        mac.lastKnownIp?.let { append(" · $it") }
                                    },
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        },
                        trailingIcon = {
                            IconButton(
                                onClick = {
                                    expanded = false
                                    onEditProfile(mac)
                                },
                                modifier = Modifier.size(32.dp)
                            ) {
                                Icon(
                                    Icons.Default.Edit,
                                    contentDescription = "Edit ${mac.displayLabel} profile",
                                    modifier = Modifier.size(16.dp)
                                )
                            }
                        },
                        onClick = {
                            expanded = false
                            onSelectMac(mac)
                        }
                    )
                }
            }
            HorizontalDivider()
            DropdownMenuItem(
                leadingIcon = { Icon(Icons.Default.Add, contentDescription = null) },
                text = { Text("Pair Another Mac…") },
                onClick = {
                    expanded = false
                    onPairNewMac()
                }
            )
        }
    }
}

@Composable
fun EditHostProfileDialog(
    mac: TrustedMacDevice,
    onSave: (friendlyLabel: String, mdnsHostname: String, priority: Int) -> Unit,
    onDismiss: () -> Unit
) {
    var label by remember(mac.deviceId) { mutableStateOf(mac.friendlyLabel ?: mac.name) }
    var hostname by remember(mac.deviceId) { mutableStateOf(mac.mdnsHostname.orEmpty()) }
    var priorityText by remember(mac.deviceId) { mutableStateOf(mac.connectionPriority.toString()) }

    AlertDialog(
        onDismissRequest = onDismiss,
        icon = { Icon(Icons.Default.LaptopMac, contentDescription = null) },
        title = { Text("Edit Mac Profile") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedTextField(
                    value = label,
                    onValueChange = { label = it },
                    label = { Text("Friendly Label (e.g. Home Mac, Office Mac)") },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("host_profile_label_input")
                )
                OutlinedTextField(
                    value = hostname,
                    onValueChange = { hostname = it },
                    label = { Text("mDNS Hostname (optional)") },
                    placeholder = { Text("macbook-pro.local") },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("host_profile_mdns_input")
                )
                OutlinedTextField(
                    value = priorityText,
                    onValueChange = { priorityText = it.filter { ch -> ch.isDigit() }.take(3) },
                    label = { Text("Connection Priority (1 = highest)") },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("host_profile_priority_input")
                )
            }
        },
        confirmButton = {
            Button(
                modifier = Modifier.testTag("host_profile_save_button"),
                onClick = {
                    val prio = priorityText.toIntOrNull()?.coerceIn(1, 999) ?: 100
                    onSave(label.trim(), hostname.trim(), prio)
                }
            ) {
                Text("Save Profile")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        }
    )
}

/**
 * Floating BLE Proximity "Chipkao-Transfer" Overlay triggered when RSSI > -52 dBm sustained for 1.5s.
 */
@Composable
fun ChipkaoProximityOverlay(
    state: ProximityOverlayState,
    onConfirmHandoff: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier
) {
    AnimatedVisibility(
        visible = state !is ProximityOverlayState.Hidden,
        enter = slideInVertically(initialOffsetY = { it / 2 }) + fadeIn(),
        exit = slideOutVertically(targetOffsetY = { it / 2 }) + fadeOut(),
        modifier = modifier
    ) {
        Surface(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 12.dp)
                .testTag("chipkao_proximity_overlay"),
            shape = RoundedCornerShape(22.dp),
            color = MaterialTheme.colorScheme.primaryContainer,
            tonalElevation = 8.dp,
            shadowElevation = 10.dp,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.45f))
        ) {
            when (state) {
                is ProximityOverlayState.NearbyReady -> {
                    Column(
                        modifier = Modifier.padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Surface(
                                shape = CircleShape,
                                color = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.size(38.dp)
                            ) {
                                Box(contentAlignment = Alignment.Center) {
                                    Icon(
                                        Icons.Default.BluetoothSearching,
                                        contentDescription = "BLE Proximity Detected",
                                        tint = MaterialTheme.colorScheme.onPrimary,
                                        modifier = Modifier.size(20.dp)
                                    )
                                }
                            }
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = if (state.incomingFromMac) {
                                        "Chipkao-Transfer from ${state.peerName}"
                                    } else {
                                        "Tap to Send to ${state.peerName}"
                                    },
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.SemiBold,
                                    color = MaterialTheme.colorScheme.onPrimaryContainer
                                )
                                Text(
                                    text = "${state.payloadTitle} · Near-field ${state.smoothedRssiDbm} dBm · mTLS Wi-Fi",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onPrimaryContainer.copy(alpha = 0.85f),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            IconButton(
                                onClick = onDismiss,
                                modifier = Modifier.testTag("chipkao_dismiss_button")
                            ) {
                                Icon(
                                    Icons.Default.Close,
                                    contentDescription = "Dismiss proximity overlay",
                                    tint = MaterialTheme.colorScheme.onPrimaryContainer
                                )
                            }
                        }

                        Button(
                            onClick = onConfirmHandoff,
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 48.dp)
                                .testTag("chipkao_confirm_button")
                        ) {
                            Icon(Icons.Default.Bolt, contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(if (state.incomingFromMac) "Accept Handoff Now" else "1-Tap Send via Wi-Fi")
                        }
                    }
                }

                is ProximityOverlayState.HandingOff -> {
                    Row(
                        modifier = Modifier.padding(16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        CircularProgressIndicator(modifier = Modifier.size(24.dp), strokeWidth = 2.5.dp)
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                "Handing off to ${state.peerName}…",
                                style = MaterialTheme.typography.titleSmall,
                                color = MaterialTheme.colorScheme.onPrimaryContainer
                            )
                            Text(
                                state.payloadTitle,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onPrimaryContainer.copy(alpha = 0.8f)
                            )
                        }
                    }
                }

                is ProximityOverlayState.Completed -> {
                    Row(
                        modifier = Modifier.padding(16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(
                            Icons.Default.CheckCircle,
                            contentDescription = "Handoff completed",
                            tint = MaterialTheme.colorScheme.primary
                        )
                        Text(
                            state.message,
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = FontWeight.Medium,
                            color = MaterialTheme.colorScheme.onPrimaryContainer
                        )
                    }
                }

                ProximityOverlayState.Hidden -> Unit
            }
        }
    }
}

/**
 * Android Virtual Webcam Card (CameraX + Hardware H.264/NV12 to macOS CoreMediaIO Extension).
 */
@Composable
fun VirtualWebcamControlCard(
    state: WebcamStreamUiState,
    isMacConnected: Boolean,
    onStartStop: () -> Unit,
    onToggleFacing: () -> Unit,
    onSelectResolution: (WebcamResolutionPreset) -> Unit,
    onToggleMic: () -> Unit,
    onToggleTorch: () -> Unit
) {
    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("virtual_webcam_card"),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(
            width = if (state.isStreaming) 1.dp else 0.5.dp,
            color = if (state.isStreaming) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline
        )
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    imageVector = Icons.Default.Videocam,
                    contentDescription = "Virtual Webcam",
                    tint = if (state.isStreaming) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant
                )
                Spacer(Modifier.width(10.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text("macOS Virtual Webcam", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    Text(
                        text = if (state.isStreaming) {
                            "${state.resolutionPreset.id.uppercase()} · ${state.cameraFacing.replaceFirstChar { it.uppercase() }} · ${state.orientationDegrees}° · ${state.fps.toInt()} fps · ${state.bitrateKbps} kbps"
                        } else {
                            "Hardware H.264 CameraX stream for Zoom, Meet & Teams"
                        },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Button(
                    onClick = onStartStop,
                    enabled = isMacConnected || state.isStreaming,
                    modifier = Modifier.testTag("webcam_toggle_button"),
                    colors = if (state.isStreaming) {
                        ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error)
                    } else {
                        ButtonDefaults.buttonColors()
                    }
                ) {
                    Text(if (state.isStreaming) "Stop" else "Start")
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                FilterChip(
                    selected = state.resolutionPreset == WebcamResolutionPreset.HD_720P,
                    onClick = { onSelectResolution(WebcamResolutionPreset.HD_720P) },
                    label = { Text("720p") },
                    modifier = Modifier.testTag("webcam_res_720p")
                )
                FilterChip(
                    selected = state.resolutionPreset == WebcamResolutionPreset.FHD_1080P,
                    onClick = { onSelectResolution(WebcamResolutionPreset.FHD_1080P) },
                    label = { Text("1080p") },
                    modifier = Modifier.testTag("webcam_res_1080p")
                )
                Spacer(Modifier.weight(1f))
                IconButton(
                    onClick = onToggleFacing,
                    modifier = Modifier.testTag("webcam_switch_camera")
                ) {
                    Icon(Icons.Default.Cameraswitch, contentDescription = "Switch front or back camera")
                }
                IconButton(
                    onClick = onToggleMic,
                    modifier = Modifier.testTag("webcam_toggle_mic")
                ) {
                    Icon(
                        if (state.micMuted) Icons.Default.MicOff else Icons.Default.Mic,
                        contentDescription = if (state.micMuted) "Unmute virtual mic" else "Mute virtual mic"
                    )
                }
                IconButton(
                    onClick = onToggleTorch,
                    enabled = state.cameraFacing == "back",
                    modifier = Modifier.testTag("webcam_toggle_torch")
                ) {
                    Icon(
                        if (state.torchEnabled) Icons.Default.FlashlightOn else Icons.Default.FlashlightOff,
                        contentDescription = "Toggle camera flash"
                    )
                }
            }

            state.lastError?.let { err ->
                Text(
                    text = err,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.error
                )
            }
        }
    }
}

/**
 * Searchable Parallel Multi-Stream Chunked Transfer History backed by Room DB.
 */
@Composable
fun SearchableTransferHistorySection(
    context: Context,
    searchQuery: String,
    onSearchQueryChange: (String) -> Unit,
    records: List<TransferRecordEntity>,
    telemetryMap: Map<String, TransferTelemetry>,
    onPause: (String) -> Unit,
    onResumeOrRetry: (String) -> Unit,
    onOpenInFolder: (String) -> Unit,
    onDeleteRecord: (String) -> Unit
) {
    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("transfer_history_section"),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.History, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                Spacer(Modifier.width(8.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text("Chunked Transfer History", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "Parallel 4–6 stream SHA-256 verified transfers with resume",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            OutlinedTextField(
                value = searchQuery,
                onValueChange = onSearchQueryChange,
                placeholder = { Text("Search files, Macs, or status…") },
                leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                trailingIcon = {
                    if (searchQuery.isNotEmpty()) {
                        IconButton(onClick = { onSearchQueryChange("") }) {
                            Icon(Icons.Default.Clear, contentDescription = "Clear search")
                        }
                    }
                },
                singleLine = true,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("transfer_history_search_input")
            )

            if (records.isEmpty()) {
                Text(
                    text = if (searchQuery.isBlank()) {
                        "No chunked transfer history yet. Files over 5 MB automatically split into 2–4 MB SHA-256 verified chunks across 4–6 parallel streams."
                    } else {
                        "No transfers matching \"$searchQuery\"."
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            } else {
                records.forEach { rec ->
                    val live = telemetryMap[rec.transferId]
                    val speed = live?.speedBytesPerSec ?: rec.speedBytesPerSec
                    val eta = live?.etaSeconds ?: rec.etaSeconds
                    val verifiedChunks = live?.verifiedChunks ?: rec.verifiedChunks

                    Surface(
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("transfer_history_item_${rec.transferId}"),
                        shape = RoundedCornerShape(14.dp),
                        color = MaterialTheme.colorScheme.surfaceContainerHigh,
                        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outlineVariant)
                    ) {
                        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Icon(
                                    imageVector = if (rec.direction == "OUTBOUND") Icons.Default.Upload else Icons.Default.Download,
                                    contentDescription = rec.direction,
                                    tint = MaterialTheme.colorScheme.primary,
                                    modifier = Modifier.size(18.dp)
                                )
                                Spacer(Modifier.width(8.dp))
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = rec.fileName,
                                        style = MaterialTheme.typography.titleSmall,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                    Text(
                                        text = "${rec.peerName} · ${Formatter.formatShortFileSize(context, rec.totalBytes)} · $verifiedChunks/${rec.totalChunks} chunks",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                                StatusBadge(rec.status)
                            }

                            if (rec.status == TransferStatus.RUNNING || rec.status == TransferStatus.PAUSED) {
                                LinearProgressIndicator(
                                    progress = { rec.progressFraction },
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .height(6.dp)
                                        .clip(CircleShape)
                                )
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.SpaceBetween
                                ) {
                                    Text(
                                        text = if (speed > 0L) {
                                            "${Formatter.formatShortFileSize(context, speed)}/s · ${rec.parallelStreams} streams"
                                        } else {
                                            rec.errorMessage ?: "Paused"
                                        },
                                        style = MaterialTheme.typography.labelSmall,
                                        fontFamily = FontFamily.Monospace,
                                        color = MaterialTheme.colorScheme.primary
                                    )
                                    if (eta > 0L) {
                                        Text(
                                            text = "ETA ${eta}s",
                                            style = MaterialTheme.typography.labelSmall,
                                            fontFamily = FontFamily.Monospace,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                }
                            }

                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                when (rec.status) {
                                    TransferStatus.RUNNING -> {
                                        OutlinedButton(
                                            onClick = { onPause(rec.transferId) },
                                            modifier = Modifier.testTag("history_pause_${rec.transferId}")
                                        ) {
                                            Icon(Icons.Default.Pause, contentDescription = null, modifier = Modifier.size(16.dp))
                                            Spacer(Modifier.width(4.dp))
                                            Text("Pause")
                                        }
                                    }
                                    TransferStatus.PAUSED, TransferStatus.FAILED, TransferStatus.CANCELLED -> {
                                        Button(
                                            onClick = { onResumeOrRetry(rec.transferId) },
                                            modifier = Modifier.testTag("history_retry_${rec.transferId}")
                                        ) {
                                            Icon(Icons.Default.Refresh, contentDescription = null, modifier = Modifier.size(16.dp))
                                            Spacer(Modifier.width(4.dp))
                                            Text(if (rec.status == TransferStatus.PAUSED) "Resume" else "Retry")
                                        }
                                    }
                                    TransferStatus.COMPLETED -> {
                                        FilledTonalButton(
                                            onClick = { onOpenInFolder(rec.localPath) },
                                            modifier = Modifier.testTag("history_open_${rec.transferId}")
                                        ) {
                                            Icon(Icons.AutoMirrored.Filled.OpenInNew, contentDescription = null, modifier = Modifier.size(16.dp))
                                            Spacer(Modifier.width(4.dp))
                                            Text("Open in Folder")
                                        }
                                    }
                                }
                                Spacer(Modifier.weight(1f))
                                IconButton(
                                    onClick = { onDeleteRecord(rec.transferId) },
                                    modifier = Modifier.size(36.dp)
                                ) {
                                    Icon(
                                        Icons.Default.DeleteOutline,
                                        contentDescription = "Remove transfer record",
                                        modifier = Modifier.size(18.dp),
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun StatusBadge(status: String) {
    val containerColor = when (status) {
        TransferStatus.COMPLETED -> MaterialTheme.colorScheme.secondaryContainer
        TransferStatus.RUNNING -> MaterialTheme.colorScheme.primaryContainer
        TransferStatus.FAILED -> MaterialTheme.colorScheme.errorContainer
        else -> MaterialTheme.colorScheme.surfaceContainerHighest
    }
    Surface(shape = CircleShape, color = containerColor) {
        Text(
            text = status,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
            style = MaterialTheme.typography.labelSmall,
            fontFamily = FontFamily.Monospace
        )
    }
}
