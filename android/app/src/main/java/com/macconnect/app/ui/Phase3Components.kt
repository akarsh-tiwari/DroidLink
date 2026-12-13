package com.macconnect.app.ui

import android.Manifest
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.Settings
import android.text.format.Formatter
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.droidlink.app.backup.ScheduledBackupStatus
import com.droidlink.app.control.FindMacState
import com.droidlink.app.protocol.ClipboardFileHandlePayload
import com.droidlink.app.protocol.InstalledAppInfo
import com.droidlink.app.protocol.PinnedSnippetItem
import com.droidlink.app.protocol.ScheduledBackupConfigPayload
import com.droidlink.app.protocol.StorageStatusPayload
import com.droidlink.app.system.DndSyncDirection
import java.util.Locale

/**
 * Phase 3 (#5): Confirmation dialog/banner when Mac initiates an outgoing call and
 * "Confirm Mac Dial Requests" is enabled on Android.
 */
@Composable
fun PendingMacDialConfirmationBanner(
    phoneNumber: String,
    onConfirm: () -> Unit,
    onCancel: () -> Unit
) {
    Surface(
        modifier = Modifier
            .fillMaxWidth()
            .testTag("pending_mac_dial_banner"),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.primaryContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.primary)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(Icons.Default.PhoneInTalk, contentDescription = "Incoming Mac dial request", tint = MaterialTheme.colorScheme.primary)
                Column(modifier = Modifier.weight(1f)) {
                    Text("Mac wants to place a call", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    Text(phoneNumber, style = MaterialTheme.typography.bodyMedium)
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Button(
                    onClick = onConfirm,
                    modifier = Modifier.weight(1f).testTag("confirm_mac_dial_button")
                ) {
                    Text("Call Now")
                }
                OutlinedButton(
                    onClick = onCancel,
                    modifier = Modifier.weight(1f).testTag("cancel_mac_dial_button")
                ) {
                    Text("Decline")
                }
            }
        }
    }
}

/**
 * Phase 3 (#13 & #18): Find My Mac + Shared Quick Notes quick-access row card on Continuity Hub.
 */
@Composable
fun FindMyMacAndNotesCard(
    findMacState: FindMacState,
    notesCount: Int,
    isMacConnected: Boolean,
    onRingMac: () -> Unit,
    onStopRingMac: () -> Unit,
    onOpenQuickNotes: () -> Unit
) {
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outlineVariant)
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Icon(Icons.Default.NotificationsActive, contentDescription = "Find My Mac", tint = MaterialTheme.colorScheme.primary)
                Column(modifier = Modifier.weight(1f)) {
                    Text("Find My Mac & Quick Notes", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    Text(
                        text = if (findMacState.isRinging) findMacState.statusText else "$notesCount synced note(s) • Ring Mac even if muted",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Button(
                    onClick = if (findMacState.isRinging) onStopRingMac else onRingMac,
                    enabled = isMacConnected || findMacState.isRinging,
                    modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("find_my_mac_button")
                ) {
                    Icon(
                        if (findMacState.isRinging) Icons.Default.Stop else Icons.Default.VolumeUp,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp)
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(if (findMacState.isRinging) "Stop Ringing" else "Ring My Mac")
                }
                FilledTonalButton(
                    onClick = onOpenQuickNotes,
                    modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("open_quick_notes_button")
                ) {
                    Icon(Icons.Default.EditNote, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Quick Notes")
                }
            }
        }
    }
}

/**
 * Phase 3 (#12): Universal Clipboard Pinned Snippets + Cross-Device File Copy-Paste Card.
 */
@Composable
fun PinnedClipboardAndFilePasteCard(
    context: Context,
    snippets: List<PinnedSnippetItem>,
    remoteFileHandle: ClipboardFileHandlePayload?,
    onAddSnippet: (title: String, text: String) -> Unit,
    onCopySnippet: (PinnedSnippetItem) -> Unit,
    onDeleteSnippet: (String) -> Unit,
    onPasteRemoteFile: (ClipboardFileHandlePayload) -> Unit
) {
    var search by remember { mutableStateOf("") }
    var showAddDialog by remember { mutableStateOf(false) }

    val filtered = remember(snippets, search) {
        val q = search.trim().lowercase()
        if (q.isEmpty()) snippets.take(5)
        else snippets.filter { it.title.lowercase().contains(q) || it.text.lowercase().contains(q) }.take(5)
    }

    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outlineVariant)
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.ContentPaste, contentDescription = "Pinned Snippets", tint = MaterialTheme.colorScheme.secondary)
                Spacer(Modifier.width(8.dp))
                Text(
                    "Pinned Clipboard & File Paste",
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f)
                )
                IconButton(
                    onClick = { showAddDialog = true },
                    modifier = Modifier.testTag("add_pinned_snippet_button")
                ) {
                    Icon(Icons.Default.Add, contentDescription = "Pin new snippet")
                }
            }

            if (remoteFileHandle != null) {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.55f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier.padding(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(Icons.Default.AttachFile, contentDescription = "Mac clipboard file")
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = remoteFileHandle.fileName,
                                style = MaterialTheme.typography.labelLarge,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            Text(
                                text = "Copied on Mac • ${Formatter.formatShortFileSize(context, remoteFileHandle.sizeBytes)}",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                        Button(
                            onClick = { onPasteRemoteFile(remoteFileHandle) },
                            modifier = Modifier.testTag("paste_mac_file_button")
                        ) {
                            Text("Paste File")
                        }
                    }
                }
            }

            if (snippets.size > 2) {
                OutlinedTextField(
                    value = search,
                    onValueChange = { search = it },
                    placeholder = { Text("Search pinned snippets…") },
                    singleLine = true,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth().testTag("pinned_snippet_search_input")
                )
            }

            if (filtered.isEmpty()) {
                Text(
                    text = "Pin reusable text, addresses, or code snippets to sync across Android & Mac.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            } else {
                filtered.forEach { item ->
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(item.title, style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(
                                item.text,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        IconButton(
                            onClick = { onCopySnippet(item) },
                            modifier = Modifier.testTag("copy_snippet_${item.snippetId}")
                        ) {
                            Icon(Icons.Default.ContentCopy, contentDescription = "Copy snippet")
                        }
                        IconButton(
                            onClick = { onDeleteSnippet(item.snippetId) },
                            modifier = Modifier.testTag("delete_snippet_${item.snippetId}")
                        ) {
                            Icon(Icons.Default.Close, contentDescription = "Unpin snippet")
                        }
                    }
                }
            }
        }
    }

    if (showAddDialog) {
        var snippetTitle by remember { mutableStateOf("") }
        var snippetText by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { showAddDialog = false },
            title = { Text("Pin Clipboard Snippet") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = snippetTitle,
                        onValueChange = { snippetTitle = it },
                        label = { Text("Label (optional)") },
                        singleLine = true
                    )
                    OutlinedTextField(
                        value = snippetText,
                        onValueChange = { snippetText = it },
                        label = { Text("Snippet text") },
                        minLines = 2
                    )
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        if (snippetText.isNotBlank()) {
                            onAddSnippet(snippetTitle, snippetText)
                            showAddDialog = false
                        }
                    },
                    modifier = Modifier.testTag("confirm_add_snippet_button")
                ) {
                    Text("Pin & Sync")
                }
            },
            dismissButton = {
                TextButton(onClick = { showAddDialog = false }) { Text("Cancel") }
            }
        )
    }
}

/**
 * Phase 3 (#8, #11, #16, #19): Productivity Sync Controls Card (DND Sync Direction, Low-Battery Alert &
 * Storage Telemetry, Screenshot Auto-Push, and Scheduled Nightly Auto-Backup).
 */
@Composable
fun Phase3ProductivityControlsCard(
    context: Context,
    dndDirection: DndSyncDirection,
    onSelectDndDirection: (DndSyncDirection) -> Unit,
    lowBatteryThreshold: Int,
    onSetLowBatteryThreshold: (Int) -> Unit,
    storageStatus: StorageStatusPayload?,
    onRefreshStorage: () -> Unit,
    screenshotEnabled: Boolean,
    screenshotAutoCopy: Boolean,
    onUpdateScreenshotConfig: (enabled: Boolean, autoCopy: Boolean) -> Unit,
    backupStatus: ScheduledBackupStatus,
    onUpdateBackupConfig: (ScheduledBackupConfigPayload) -> Unit,
    onRunBackupNow: () -> Unit,
    onRequestMediaPermission: () -> Unit
) {
    val nm = remember { context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager }
    val dndGranted = nm.isNotificationPolicyAccessGranted
    val hasMediaPerm = ContextCompat.checkSelfPermission(
        context,
        Manifest.permission.READ_MEDIA_IMAGES
    ) == PackageManager.PERMISSION_GRANTED

    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outlineVariant)
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text("Productivity & Automation", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)

            // #8 DND / Focus Sync Direction
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("DND / Focus Sync", style = MaterialTheme.typography.labelLarge, modifier = Modifier.weight(1f))
                    if (!dndGranted) {
                        TextButton(onClick = {
                            runCatching {
                                context.startActivity(
                                    Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS)
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                )
                            }
                        }) {
                            Text("Grant DND Access")
                        }
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    DndSyncDirection.entries.forEach { dir ->
                        FilterChip(
                            selected = dndDirection == dir,
                            onClick = { onSelectDndDirection(dir) },
                            label = { Text(dir.label, maxLines = 1) },
                            modifier = Modifier.testTag("dnd_dir_${dir.wireValue}")
                        )
                    }
                }
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            // #11 Low Battery Alert & Storage Telemetry
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        "Low-Battery Alert Threshold: $lowBatteryThreshold%",
                        style = MaterialTheme.typography.labelLarge,
                        modifier = Modifier.weight(1f)
                    )
                    IconButton(onClick = onRefreshStorage, modifier = Modifier.testTag("refresh_storage_button")) {
                        Icon(Icons.Default.Refresh, contentDescription = "Refresh storage stats")
                    }
                }
                Slider(
                    value = lowBatteryThreshold.toFloat(),
                    onValueChange = { onSetLowBatteryThreshold(it.toInt()) },
                    valueRange = 5f..35f,
                    steps = 5,
                    modifier = Modifier.testTag("low_battery_threshold_slider")
                )
                if (storageStatus != null) {
                    val usedStr = Formatter.formatShortFileSize(context, storageStatus.internalUsedBytes)
                    val totalStr = Formatter.formatShortFileSize(context, storageStatus.internalTotalBytes)
                    val mediaStr = Formatter.formatShortFileSize(context, storageStatus.photosMediaBytes)
                    Text(
                        text = "Storage: $usedStr / $totalStr • Media: $mediaStr • Battery: ${storageStatus.batteryHealth}",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            // #16 Screenshot Auto-Push
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text("Screenshot Auto-Push", style = MaterialTheme.typography.labelLarge)
                        Text(
                            "Instantly beam new screenshots to Mac preview toast",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    Switch(
                        checked = screenshotEnabled,
                        onCheckedChange = { enabled ->
                            if (enabled && !hasMediaPerm) onRequestMediaPermission()
                            onUpdateScreenshotConfig(enabled, screenshotAutoCopy)
                        },
                        modifier = Modifier.testTag("screenshot_autopush_switch")
                    )
                }
                if (screenshotEnabled) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Auto-copy screenshot to Mac clipboard", style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                        Switch(
                            checked = screenshotAutoCopy,
                            onCheckedChange = { onUpdateScreenshotConfig(screenshotEnabled, it) },
                            modifier = Modifier.testTag("screenshot_autocopy_switch")
                        )
                    }
                }
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            // #19 Scheduled Nightly Auto-Backup (WorkManager)
            val cfg = backupStatus.config
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text("Scheduled Nightly Backup (YYYY/MM)", style = MaterialTheme.typography.labelLarge)
                        Text(
                            text = String.format(
                                Locale.US,
                                "%02d:%02d – %02d:%02d • Wi-Fi + Charging • %d backed up",
                                cfg.windowStartHour,
                                cfg.windowStartMinute,
                                cfg.windowEndHour,
                                cfg.windowEndMinute,
                                backupStatus.backedUpCount
                            ),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    Switch(
                        checked = cfg.enabled,
                        onCheckedChange = { enabled ->
                            if (enabled && !hasMediaPerm) onRequestMediaPermission()
                            onUpdateBackupConfig(cfg.copy(enabled = enabled, wifiOnly = true, requiresCharging = true))
                        },
                        modifier = Modifier.testTag("scheduled_backup_switch")
                    )
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        onClick = onRunBackupNow,
                        enabled = !backupStatus.isRunning,
                        modifier = Modifier.testTag("run_backup_now_button")
                    ) {
                        Text(if (backupStatus.isRunning) "Backing up…" else "Back Up New Photos Now")
                    }
                }
            }
        }
    }
}

/**
 * Phase 3 (#4 & #5): Per-App Notification Filter & Mac Dialer Confirmation Card for Settings tab.
 */
@Composable
fun PerAppNotificationFilterAndDialerCard(
    context: Context,
    apps: List<InstalledAppInfo>,
    requireDialConfirmation: Boolean,
    onToggleAppAllowed: (packageName: String, allowed: Boolean) -> Unit,
    onRefreshApps: () -> Unit,
    onToggleRequireDialConfirmation: (Boolean) -> Unit,
    onRequestCallPermissions: () -> Unit
) {
    var search by remember { mutableStateOf("") }
    val filteredApps = remember(apps, search) {
        val q = search.trim().lowercase()
        val list = if (q.isEmpty()) apps else apps.filter {
            it.appName.lowercase().contains(q) || it.packageName.lowercase().contains(q)
        }
        list.take(15)
    }
    val hasCallLogPerm = ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CALL_LOG) == PackageManager.PERMISSION_GRANTED &&
        ContextCompat.checkSelfPermission(context, Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED

    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Mac Dialer & Call History", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                if (!hasCallLogPerm) {
                    TextButton(onClick = onRequestCallPermissions, modifier = Modifier.testTag("grant_dialer_permissions_button")) {
                        Text("Grant Permissions")
                    }
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Confirm on Android before Mac places call", style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                Switch(
                    checked = requireDialConfirmation,
                    onCheckedChange = onToggleRequireDialConfirmation,
                    modifier = Modifier.testTag("confirm_mac_dial_switch")
                )
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Per-App Notification Filter", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    Text(
                        "Synced bidirectionally with Mac Settings (${apps.count { !it.allowed }} muted)",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                IconButton(onClick = onRefreshApps, modifier = Modifier.testTag("refresh_installed_apps_button")) {
                    Icon(Icons.Default.Refresh, contentDescription = "Refresh installed apps")
                }
            }

            OutlinedTextField(
                value = search,
                onValueChange = { search = it },
                placeholder = { Text("Filter apps…") },
                singleLine = true,
                shape = RoundedCornerShape(12.dp),
                modifier = Modifier.fillMaxWidth().testTag("app_filter_search_input")
            )

            filteredApps.forEach { app ->
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(app.appName, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(app.packageName, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Switch(
                        checked = app.allowed,
                        onCheckedChange = { onToggleAppAllowed(app.packageName, it) },
                        modifier = Modifier.testTag("app_filter_switch_${app.packageName}")
                    )
                }
            }
        }
    }
}
