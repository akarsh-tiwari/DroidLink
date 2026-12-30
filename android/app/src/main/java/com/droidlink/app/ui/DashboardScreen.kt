package com.droidlink.app.ui

import android.Manifest
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Cast
import androidx.compose.material.icons.filled.DarkMode
import androidx.compose.material.icons.filled.Dashboard
import androidx.compose.material.icons.filled.FolderShared
import androidx.compose.material.icons.filled.LightMode
import androidx.compose.material.icons.filled.TouchApp
import androidx.compose.material.icons.filled.VerifiedUser
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.droidlink.app.connection.AndroidConnectionState
import com.droidlink.app.connection.AutoReconnectEngine
import com.droidlink.app.control.MediaAndRemoteModule
import com.droidlink.app.control.PresentationRemoteScreen
import com.droidlink.app.pairing.DeviceTrustStore
import com.droidlink.app.system.SystemSyncModule
import com.droidlink.app.transfer.ClipboardHistoryModule
import com.droidlink.app.transfer.FileAndFolderSyncModule
import com.macconnect.app.R
import com.macconnect.app.ui.LicenseAndCreditsCard
import com.macconnect.app.ui.OfflineLicenseActivationBentoCard
import com.macconnect.app.ui.WhatsNewSheet
import com.macconnect.app.ui.WhatsNewVersionStore
import java.util.Locale

private enum class AndroidDashboardTab(val label: String, val icon: ImageVector) {
    OVERVIEW("Overview", Icons.Default.Dashboard),
    FILES("Files", Icons.Default.FolderShared),
    MIRROR("Mirror", Icons.Default.Cast),
    CONTROL("Control", Icons.Default.TouchApp),
    SECURITY("Security", Icons.Default.VerifiedUser)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DashboardScreen(
    trustStore: DeviceTrustStore,
    reconnectEngine: AutoReconnectEngine,
    clipboardModule: ClipboardHistoryModule,
    fileSyncModule: FileAndFolderSyncModule,
    mediaAndRemoteModule: MediaAndRemoteModule,
    systemSyncModule: SystemSyncModule,
    onOpenQrScanner: () -> Unit
) {
    val context = LocalContext.current
    val connectionState by reconnectEngine.state.collectAsState()
    val pairedMacs by trustStore.pairedDevices.collectAsState()
    val macBattery by systemSyncModule.macBattery.collectAsState()
    val transfers by fileSyncModule.transfers.collectAsState()

    var selectedTab by remember { mutableIntStateOf(0) }
    var appearanceMode by remember { mutableStateOf(DroidLinkAppearanceMode.OBSIDIAN_DARK) }
    var quickLinkText by remember { mutableStateOf("") }
    var autoBackupEnabled by remember { mutableStateOf(fileSyncModule.autoPhotoBackupEnabled) }
    val whatsNewPrefs = remember(context) { context.getSharedPreferences("macconnect_prefs", Context.MODE_PRIVATE) }
    var showWhatsNew by remember {
        mutableStateOf(WhatsNewVersionStore.shouldShowOnLaunch(whatsNewPrefs))
    }

    val multiFilePicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenMultipleDocuments()
    ) { uris: List<Uri> ->
        uris.forEach { uri ->
            val (name, size) = queryFileMeta(context, uri)
            val mime = context.contentResolver.getType(uri) ?: "application/octet-stream"
            fileSyncModule.sendUriToMac(uri = uri, fileName = name, mimeType = mime, sizeBytes = size)
        }
    }

    DroidLinkTheme(mode = appearanceMode) {
        Scaffold(
            containerColor = MaterialTheme.colorScheme.background,
            topBar = {
                TopAppBar(
                    title = {
                        Column {
                            Text("DroidLink v3.1.0", style = MaterialTheme.typography.titleLarge)
                            Text(
                                text = connectionHeadline(connectionState),
                                style = MaterialTheme.typography.bodySmall,
                                color = connectionAccentColor(connectionState)
                            )
                        }
                    },
                    actions = {
                        val isLight = appearanceMode == DroidLinkAppearanceMode.ALABASTER_LIGHT
                        IconButton(
                            onClick = {
                                appearanceMode = if (isLight) DroidLinkAppearanceMode.OBSIDIAN_DARK else DroidLinkAppearanceMode.ALABASTER_LIGHT
                            },
                            modifier = Modifier.testTag("droidlink_theme_toggle")
                        ) {
                            Icon(
                                imageVector = if (isLight) Icons.Default.DarkMode else Icons.Default.LightMode,
                                contentDescription = if (isLight) "Switch to Obsidian Dark" else "Switch to Alabaster Light",
                                tint = MaterialTheme.colorScheme.primary
                            )
                        }
                        FilledTonalButton(
                            onClick = onOpenQrScanner,
                            modifier = Modifier
                                .padding(end = 12.dp)
                                .heightIn(min = 48.dp)
                                .testTag("droidlink_pair_mac_button")
                        ) {
                            Text(if (pairedMacs.isEmpty()) "Pair Mac" else "Re-Pair")
                        }
                    },
                    colors = TopAppBarDefaults.topAppBarColors(
                        containerColor = MaterialTheme.colorScheme.background
                    )
                )
            },
            bottomBar = {
                Column {
                    HorizontalDivider(thickness = 1.dp, color = MaterialTheme.colorScheme.outline)
                    NavigationBar(containerColor = MaterialTheme.colorScheme.surface) {
                        AndroidDashboardTab.entries.forEachIndexed { index, tab ->
                            NavigationBarItem(
                                selected = selectedTab == index,
                                onClick = { selectedTab = index },
                                modifier = Modifier.testTag("droidlink_tab_${tab.name.lowercase()}"),
                                icon = { Icon(tab.icon, contentDescription = tab.label) },
                                label = {
                                    Text(
                                        tab.label,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                            )
                        }
                    }
                }
            }
        ) { innerPadding ->
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding)
            ) {
                when (AndroidDashboardTab.entries[selectedTab]) {
                    AndroidDashboardTab.OVERVIEW -> {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxSize()
                                .padding(horizontal = 16.dp),
                            verticalArrangement = Arrangement.spacedBy(14.dp)
                        ) {
                            item {
                                Spacer(modifier = Modifier.height(4.dp))
                                MacHeroConnectionCard(
                                    state = connectionState,
                                    pairedMacName = pairedMacs.firstOrNull()?.deviceName,
                                    macBatteryPercent = macBattery?.levelPercent,
                                    macCharging = macBattery?.isCharging == true,
                                    onReconnect = { reconnectEngine.startReconnectLoop(resetBackoff = true) },
                                    onPair = onOpenQrScanner
                                )
                            }

                            item {
                                Card(
                                    shape = RoundedCornerShape(16.dp),
                                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
                                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                                ) {
                                    Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                        Text("Open Link or Text on Mac", style = MaterialTheme.typography.titleMedium)
                                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                                            OutlinedTextField(
                                                value = quickLinkText,
                                                onValueChange = { quickLinkText = it },
                                                modifier = Modifier.weight(1f),
                                                singleLine = true,
                                                placeholder = { Text("https://…") }
                                            )
                                            Button(
                                                enabled = quickLinkText.isNotBlank(),
                                                modifier = Modifier.heightIn(min = 48.dp),
                                                onClick = {
                                                    fileSyncModule.openLinkOnMac(quickLinkText.trim())
                                                    quickLinkText = ""
                                                }
                                            ) { Text("Open") }
                                        }
                                    }
                                }
                            }

                            item { AndroidClipboardHistoryCard(clipboardModule) }
                            item { Spacer(modifier = Modifier.height(12.dp)) }
                        }
                    }

                    AndroidDashboardTab.FILES -> {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxSize()
                                .padding(horizontal = 16.dp),
                            verticalArrangement = Arrangement.spacedBy(14.dp)
                        ) {
                            item {
                                Spacer(modifier = Modifier.height(4.dp))
                                AirDropRadarCard(
                                    isConnected = connectionState is AndroidConnectionState.Connected,
                                    targetName = pairedMacs.firstOrNull()?.deviceName ?: "No Mac Paired",
                                    onSendFiles = { multiFilePicker.launch(arrayOf("*/*")) }
                                )
                            }

                            item {
                                Card(
                                    shape = RoundedCornerShape(16.dp),
                                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
                                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                                ) {
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .padding(14.dp),
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Column(modifier = Modifier.weight(1f)) {
                                            Text("Auto Photo Backup (Wi-Fi)", style = MaterialTheme.typography.titleMedium)
                                            Text(
                                                text = "Silently backs up new photos to Mac ~/Pictures/DroidLink Backup",
                                                style = MaterialTheme.typography.bodySmall,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant
                                            )
                                        }
                                        Switch(
                                            checked = autoBackupEnabled,
                                            onCheckedChange = { enabled ->
                                                autoBackupEnabled = enabled
                                                fileSyncModule.autoPhotoBackupEnabled = enabled
                                                if (enabled) fileSyncModule.startAutoPhotoBackupObserver()
                                                else fileSyncModule.stopAutoPhotoBackupObserver()
                                            }
                                        )
                                    }
                                }
                            }

                            if (transfers.isNotEmpty()) {
                                item { Text("Recent Transfers", style = MaterialTheme.typography.titleMedium) }
                                items(transfers.take(8), key = { it.transferId }) { tx ->
                                    Card(
                                        shape = RoundedCornerShape(14.dp),
                                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
                                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                                    ) {
                                        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                                                Text(tx.fileName, style = MaterialTheme.typography.titleSmall)
                                                Text(tx.status, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                            }
                                            LinearProgressIndicator(
                                                progress = { (tx.bytesTransferred.toFloat() / tx.totalBytes.coerceAtLeast(1L)).coerceIn(0f, 1f) },
                                                modifier = Modifier.fillMaxWidth()
                                            )
                                            Text(
                                                text = String.format(Locale.US, "%.1f MB/s · SHA-256", tx.speedMBps),
                                                style = MaterialTheme.typography.bodySmall,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant
                                            )
                                        }
                                    }
                                }
                            }
                            item { Spacer(modifier = Modifier.height(12.dp)) }
                        }
                    }

                    AndroidDashboardTab.MIRROR -> {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxSize()
                                .padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            item {
                                Card(
                                    shape = RoundedCornerShape(18.dp),
                                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
                                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                                ) {
                                    Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                        Text("Mirror & AV Bridge", style = MaterialTheme.typography.titleLarge)
                                        Text(
                                            text = "Zero-ADB Screen Mirroring, Banking/Password Privacy Blackout Shield, CMIO Virtual Webcam, Native Virtual Mic, and Reverse Mac Audio operate over local mTLS 1.3.",
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                }
                            }
                            item { AndroidClipboardHistoryCard(clipboardModule) }
                        }
                    }

                    AndroidDashboardTab.CONTROL -> {
                        PresentationRemoteScreen(module = mediaAndRemoteModule)
                    }

                    AndroidDashboardTab.SECURITY -> {
                        PermissionManagerTab(onOpenWhatsNew = { showWhatsNew = true })
                    }
                }
            }
        }

        if (showWhatsNew) {
            WhatsNewSheet(onDismiss = {
                WhatsNewVersionStore.markSeen(whatsNewPrefs)
                showWhatsNew = false
            })
        }
    }
}

@Composable
private fun MacHeroConnectionCard(
    state: AndroidConnectionState,
    pairedMacName: String?,
    macBatteryPercent: Int?,
    macCharging: Boolean,
    onReconnect: () -> Unit,
    onPair: () -> Unit
) {
    val accent = connectionAccentColor(state)
    Card(
        shape = RoundedCornerShape(20.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(modifier = Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = pairedMacName ?: "No Mac Paired",
                        style = MaterialTheme.typography.headlineSmall
                    )
                    Text(
                        text = when (state) {
                            is AndroidConnectionState.Connected -> "${state.transport.uppercase()} • ${state.endpoint}"
                            is AndroidConnectionState.Probing -> "Reconnecting… (attempt ${state.attempt}, retry ${state.nextRetrySeconds}s)"
                            is AndroidConnectionState.PassiveStandby -> "Passive Eco Standby · 0 wakeups/min"
                            is AndroidConnectionState.Pairing -> "Pairing with ${state.targetName}…"
                            is AndroidConnectionState.RepairRequired -> state.reason
                            AndroidConnectionState.Disconnected -> "Searching for Mac over Wi-Fi & USB…"
                        },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }

                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = accent.copy(alpha = 0.14f)
                ) {
                    Text(
                        text = connectionHeadline(state),
                        color = accent,
                        style = MaterialTheme.typography.labelMedium,
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp)
                    )
                }
            }

            if (macBatteryPercent != null) {
                Text(
                    text = "Mac Battery: $macBatteryPercent%" + if (macCharging) " ⚡ Charging" else "",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                if (state !is AndroidConnectionState.Connected && pairedMacName != null) {
                    Button(modifier = Modifier.weight(1f).heightIn(min = 48.dp), onClick = onReconnect) {
                        Text("Reconnect Now")
                    }
                }
                OutlinedButton(modifier = Modifier.weight(1f).heightIn(min = 48.dp), onClick = onPair) {
                    Text(if (pairedMacName == null) "Scan Mac QR" else "Switch / Re-Pair")
                }
            }
        }
    }
}

@Composable
private fun AirDropRadarCard(
    isConnected: Boolean,
    targetName: String,
    onSendFiles: () -> Unit
) {
    val ringColor = MaterialTheme.colorScheme.outline.copy(alpha = 0.65f)
    val nodeColor = if (isConnected) DroidLinkColors.EmeraldDark else DroidLinkColors.CobaltDark

    Card(
        shape = RoundedCornerShape(20.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Box(modifier = Modifier.size(150.dp), contentAlignment = Alignment.Center) {
                Canvas(modifier = Modifier.fillMaxSize()) {
                    val center = Offset(size.width / 2f, size.height / 2f)
                    listOf(0.48f, 0.34f, 0.20f).forEach { factor ->
                        drawCircle(
                            color = ringColor,
                            radius = size.minDimension * factor,
                            center = center,
                            style = Stroke(width = 1.5f)
                        )
                    }
                    drawCircle(color = nodeColor.copy(alpha = 0.18f), radius = 26.dp.toPx(), center = center)
                    drawCircle(color = nodeColor, radius = 9.dp.toPx(), center = center)
                }
            }
            Text(
                text = if (isConnected) "AirDrop Ready → $targetName" else "Waiting for Mac on LAN/USB",
                style = MaterialTheme.typography.titleSmall
            )
            Button(
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                enabled = isConnected,
                onClick = onSendFiles
            ) {
                Text("Send Photos, Videos & Files")
            }
        }
    }
}

@Composable
private fun AndroidClipboardHistoryCard(module: ClipboardHistoryModule) {
    val history by module.history.collectAsState()
    var query by remember { mutableStateOf("") }
    val filtered = remember(history, query) { module.searchHistory(query) }

    Card(
        shape = RoundedCornerShape(18.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column {
                    Text("Universal Clipboard", style = MaterialTheme.typography.titleMedium)
                    Text("60s OTP auto-expire · mTLS 1.3", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                FilledTonalButton(
                    onClick = { module.pushCurrentClipboardToMac() },
                    modifier = Modifier.heightIn(min = 48.dp)
                ) {
                    Text("Push Now")
                }
            }

            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                modifier = Modifier.fillMaxWidth(),
                singleLine = true,
                placeholder = { Text("Search clipboard history…") }
            )

            filtered.take(6).forEach { item ->
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(10.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = item.text ?: "[Image • ${item.mimeType}]",
                                maxLines = 2,
                                style = MaterialTheme.typography.bodyMedium
                            )
                            Text(
                                text = item.sourceApp ?: "Synced",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                        Spacer(modifier = Modifier.width(8.dp))
                        OutlinedButton(
                            onClick = { module.copyFromHistory(item, alsoPushToMac = true) },
                            modifier = Modifier.heightIn(min = 48.dp)
                        ) {
                            Text("Copy")
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PermissionManagerTab(onOpenWhatsNew: () -> Unit = {}) {
    val context = LocalContext.current
    var refreshTick by remember { mutableIntStateOf(0) }

    val runtimeLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestMultiplePermissions()
    ) {
        refreshTick++
    }

    val runtimePermissions = remember {
        buildList {
            add(Manifest.permission.CAMERA)
            add(Manifest.permission.RECORD_AUDIO)
            add(Manifest.permission.READ_SMS)
            add(Manifest.permission.SEND_SMS)
            add(Manifest.permission.RECEIVE_SMS)
            add(Manifest.permission.READ_CONTACTS)
            add(Manifest.permission.READ_PHONE_STATE)
            add(Manifest.permission.CALL_PHONE)
            add(Manifest.permission.ANSWER_PHONE_CALLS)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                add(Manifest.permission.POST_NOTIFICATIONS)
                add(Manifest.permission.READ_MEDIA_IMAGES)
                add(Manifest.permission.READ_MEDIA_VIDEO)
            }
        }
    }

    val notifListenerGranted = remember(refreshTick) {
        val enabled = Settings.Secure.getString(context.contentResolver, "enabled_notification_listeners").orEmpty()
        enabled.contains(context.packageName)
    }

    val dndGranted = remember(refreshTick) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.isNotificationPolicyAccessGranted
    }

    val batteryOptIgnored = remember(refreshTick) {
        val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
        pm?.isIgnoringBatteryOptimizations(context.packageName) == true
    }

    val grantedRuntimeCount = remember(refreshTick) {
        runtimePermissions.count {
            ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
        }
    }

    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        item {
            Text("Security & Health Check", style = MaterialTheme.typography.titleLarge)
            Text(
                text = "Guided permissions, OEM battery optimization, and offline license verification.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }

        item {
            PermissionRowCard(
                title = "OEM Battery Optimization",
                subtitle = if (batteryOptIgnored) "Unrestricted background standby active" else "Tap to exclude DroidLink from OEM Doze kills",
                granted = batteryOptIgnored,
                onAction = {
                    val intent = Intent(
                        Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                        Uri.parse("package:${context.packageName}")
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    runCatching { context.startActivity(intent) }
                }
            )
        }

        item {
            PermissionRowCard(
                title = "Core Runtime Permissions",
                subtitle = "$grantedRuntimeCount / ${runtimePermissions.size} granted (SMS, Calls, Camera, Mic, Photos)",
                granted = grantedRuntimeCount == runtimePermissions.size,
                onAction = { runtimeLauncher.launch(runtimePermissions.toTypedArray()) }
            )
        }

        item {
            PermissionRowCard(
                title = "Notification Mirroring & Inline Reply",
                subtitle = "Required for NotificationSyncModule and Media Controls",
                granted = notifListenerGranted,
                onAction = {
                    context.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                }
            )
        }

        item {
            PermissionRowCard(
                title = "Do Not Disturb (DND) Sync",
                subtitle = "Allows two-way Focus / DND synchronization with Mac",
                granted = dndGranted,
                onAction = {
                    context.startActivity(Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS))
                }
            )
        }

        item {
            OfflineLicenseActivationBentoCard(context = context)
        }

        item {
            Card(
                shape = RoundedCornerShape(16.dp),
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(14.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = stringResource(R.string.whats_new_title, WhatsNewVersionStore.CURRENT_VERSION),
                            style = MaterialTheme.typography.titleMedium
                        )
                        Text(
                            text = stringResource(R.string.whats_new_card_summary),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    Spacer(modifier = Modifier.width(10.dp))
                    FilledTonalButton(
                        onClick = onOpenWhatsNew,
                        modifier = Modifier.heightIn(min = 48.dp)
                    ) { Text(stringResource(R.string.whats_new_open_cta)) }
                }
            }
        }

        item {
            LicenseAndCreditsCard()
        }
    }
}

@Composable
private fun PermissionRowCard(
    title: String,
    subtitle: String,
    granted: Boolean,
    onAction: () -> Unit
) {
    Card(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(14.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(title, style = MaterialTheme.typography.titleMedium)
                Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Spacer(modifier = Modifier.width(10.dp))
            if (granted) {
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = DroidLinkColors.EmeraldDark.copy(alpha = 0.15f)
                ) {
                    Text(
                        text = "Granted",
                        color = DroidLinkColors.EmeraldDark,
                        style = MaterialTheme.typography.labelMedium,
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp)
                    )
                }
            } else {
                Button(onClick = onAction, modifier = Modifier.heightIn(min = 48.dp)) { Text("Grant") }
            }
        }
    }
}

private fun connectionHeadline(state: AndroidConnectionState): String = when (state) {
    is AndroidConnectionState.Connected -> "Connected"
    is AndroidConnectionState.Probing -> "Reconnecting…"
    is AndroidConnectionState.PassiveStandby -> "Eco Standby"
    is AndroidConnectionState.Pairing -> "Pairing…"
    is AndroidConnectionState.RepairRequired -> "Re-Pair Required"
    AndroidConnectionState.Disconnected -> "Searching…"
}

private fun connectionAccentColor(state: AndroidConnectionState): Color = when (state) {
    is AndroidConnectionState.Connected -> DroidLinkColors.EmeraldDark
    is AndroidConnectionState.RepairRequired -> DroidLinkColors.Danger
    else -> DroidLinkColors.Amber
}

private fun queryFileMeta(context: Context, uri: Uri): Pair<String, Long> {
    var name = "shared_file"
    var size = 0L
    context.contentResolver.query(uri, null, null, null, null)?.use { c ->
        if (c.moveToFirst()) {
            val nameIdx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            val sizeIdx = c.getColumnIndex(OpenableColumns.SIZE)
            if (nameIdx >= 0) name = c.getString(nameIdx) ?: name
            if (sizeIdx >= 0) size = c.getLong(sizeIdx)
        }
    }
    return name to size
}
