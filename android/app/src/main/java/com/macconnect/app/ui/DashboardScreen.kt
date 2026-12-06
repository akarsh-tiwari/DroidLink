package com.macconnect.app.ui

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.text.format.Formatter
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.macconnect.app.network.DiscoveredMacPeer
import com.macconnect.app.network.PendingMacPairingPrompt
import com.macconnect.app.security.IntegrityReport
import com.macconnect.app.security.TrustedMacDevice
import com.macconnect.app.service.AppSettings
import com.macconnect.app.service.ConnectionUiState
import com.macconnect.app.service.MacConnectRepository
import com.macconnect.app.service.ThemePreference
import com.macconnect.app.transfer.TransferJob

private enum class NavSection(val title: String, val icon: ImageVector) {
    HUB("Hub", Icons.Default.Devices),
    TRANSFER("Transfer", Icons.Default.SwapHoriz),
    SETTINGS("Settings", Icons.Default.Tune),
    SECURITY("Security", Icons.Default.Security)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MacConnectDashboardScreen(repository: MacConnectRepository) {
    val context = LocalContext.current
    val connectionState by repository.connectionState.collectAsState()
    val discoveredMacs by repository.discoveredMacs.collectAsState()
    val trustedMacs by repository.trustedMacs.collectAsState()
    val pendingPrompt by repository.pendingPairingPrompt.collectAsState()
    val transferJobs by repository.transferJobs.collectAsState()
    val batteryStatus by repository.batteryStatus.collectAsState()
    val settings by repository.settings.collectAsState()

    var currentTab by remember { mutableStateOf(NavSection.HUB) }
    var showQrScanner by remember { mutableStateOf(false) }
    var showManualCodeDialog by remember { mutableStateOf(false) }
    var permissionRefreshTick by remember { mutableIntStateOf(0) }

    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner) {
        val obs = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                permissionRefreshTick++
                repository.callAndSmsMonitor.refreshPermissions()
            }
        }
        lifecycleOwner.lifecycle.addObserver(obs)
        onDispose { lifecycleOwner.lifecycle.removeObserver(obs) }
    }

    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) {
            repository.enqueueOrSendUris(uris)
            currentTab = NavSection.TRANSFER
        }
    }

    val multiPermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) {
        permissionRefreshTick++
        repository.callAndSmsMonitor.refreshPermissions()
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background
                ),
                title = {
                    Column {
                        Text(
                            "DROIDLINK",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.primary,
                            fontWeight = FontWeight.Bold
                        )
                        Text(
                            "Your Android. Your Mac. One Ecosystem.",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                },
                actions = {
                    IconButton(onClick = { showManualCodeDialog = true }) {
                        Icon(Icons.Default.Pin, contentDescription = "Pair with 6-Digit Code")
                    }
                    IconButton(onClick = { showQrScanner = true }) {
                        Icon(Icons.Default.QrCodeScanner, contentDescription = "Pair Mac QR")
                    }
                }
            )
        },
        bottomBar = {
            NavigationBar(containerColor = MaterialTheme.colorScheme.surfaceContainer) {
                NavSection.entries.forEach { tab ->
                    NavigationBarItem(
                        selected = currentTab == tab,
                        onClick = { currentTab = tab },
                        icon = { Icon(tab.icon, contentDescription = tab.title) },
                        label = { Text(tab.title) }
                    )
                }
            }
        }
    ) { innerPadding ->
        Box(modifier = Modifier.padding(innerPadding).fillMaxSize()) {
            when (currentTab) {
                NavSection.HUB -> HubTabContent(
                    context = context,
                    refreshKey = permissionRefreshTick,
                    connection = connectionState,
                    batteryPct = batteryStatus?.percent,
                    batteryCharging = batteryStatus?.isCharging == true,
                    discoveredMacs = discoveredMacs,
                    onScanQr = { showQrScanner = true },
                    onEnterCode = { showManualCodeDialog = true },
                    onPickFiles = { filePicker.launch(arrayOf("*/*")) },
                    onSyncClipboard = { repository.clipboardBridge.readAndSendCurrentClipboard(force = true) },
                    onConnectPeer = { repository.sessionManager.connectOrPairDiscoveredMac(it) },
                    onDisconnect = { repository.disconnectCurrentMac() }
                )
                NavSection.TRANSFER -> TransferTabContent(
                    context = context,
                    isConnected = connectionState.isConnected,
                    jobs = transferJobs,
                    onPickFiles = { filePicker.launch(arrayOf("*/*")) },
                    onSendTextOrUrl = { repository.enqueueOrSendText(it) },
                    onCancelJob = { repository.cancelTransfer(it) },
                    onRetryJob = { repository.retryTransfer(it) }
                )
                NavSection.SETTINGS -> SettingsAndPermissionsTab(
                    context = context,
                    refreshKey = permissionRefreshTick,
                    settings = settings,
                    onUpdateSettings = { repository.updateSettings(it) },
                    onRequestRuntimePermissions = { perms -> multiPermLauncher.launch(perms) }
                )
                NavSection.SECURITY -> SecurityAndDevicesTab(
                    integrity = repository.integrityReport,
                    localFingerprint = repository.identityStore.certificateFingerprint,
                    e2eeActive = connectionState.e2eeActive,
                    controlPort = connectionState.controlPort,
                    transferPort = connectionState.transferPort,
                    activeMacId = connectionState.activeMac?.deviceId,
                    trustedMacs = trustedMacs,
                    onScanQr = { showQrScanner = true },
                    onReconnect = { repository.sessionManager.tryReconnectTrustedMac(it) },
                    onDisconnect = { repository.disconnectCurrentMac() },
                    onRevoke = { repository.revokeTrustedMac(it.deviceId) }
                )
            }
        }
    }

    if (showQrScanner) {
        QrScannerSheet(
            onQrScanned = { rawUri ->
                showQrScanner = false
                repository.pairWithQrString(rawUri)
            },
            onDismiss = { showQrScanner = false }
        )
    }

    if (showManualCodeDialog) {
        ManualCodePairDialog(
            initialHost = discoveredMacs.firstOrNull()?.let { "${it.hostIp}:${it.controlPort}" }.orEmpty(),
            onPair = { hostPort, pin ->
                if (repository.pairWithManualCode(hostPort, pin)) {
                    showManualCodeDialog = false
                }
            },
            onDismiss = { showManualCodeDialog = false }
        )
    }

    pendingPrompt?.let { prompt ->
        PairingPinDialog(
            prompt = prompt,
            onAccept = { repository.answerPairingPrompt(true) },
            onDecline = { repository.answerPairingPrompt(false) }
        )
    }
}

@Composable
private fun HubTabContent(
    context: Context,
    refreshKey: Int,
    connection: ConnectionUiState,
    batteryPct: Int?,
    batteryCharging: Boolean,
    discoveredMacs: List<DiscoveredMacPeer>,
    onScanQr: () -> Unit,
    onEnterCode: () -> Unit,
    onPickFiles: () -> Unit,
    onSyncClipboard: () -> Unit,
    onConnectPeer: (DiscoveredMacPeer) -> Unit,
    onDisconnect: () -> Unit
) {
    val notifEnabled = remember(refreshKey) {
        NotificationManagerCompat.getEnabledListenerPackages(context).contains(context.packageName)
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        item {
            ConnectionHeroCard(
                connection = connection,
                batteryPct = batteryPct,
                batteryCharging = batteryCharging,
                onScanQr = onScanQr,
                onEnterCode = onEnterCode,
                onDisconnect = onDisconnect
            )
        }

        if (!notifEnabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            item {
                RestrictedSettingsHelperCard(context)
            }
        }

        connection.lastStatusError?.let { err ->
            item {
                Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer)) {
                    Text(
                        text = err,
                        modifier = Modifier.padding(14.dp),
                        color = MaterialTheme.colorScheme.onErrorContainer,
                        style = MaterialTheme.typography.bodyMedium
                    )
                }
            }
        }

        item {
            Text("Instant Actions (Zero-Open Ready)", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
        }

        item {
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                ActionTileCard(
                    modifier = Modifier.weight(1f),
                    title = "Instant Drop",
                    subtitle = "4-Lane TLS 1.3 to Mac",
                    icon = Icons.Default.UploadFile,
                    onClick = onPickFiles
                )
                ActionTileCard(
                    modifier = Modifier.weight(1f),
                    title = "Sync Clipboard",
                    subtitle = "X25519 + AES-256-GCM",
                    icon = Icons.Default.ContentPasteGo,
                    onClick = onSyncClipboard
                )
            }
        }

        item {
            Text("Nearby Macs on Bonjour (_droidlink._tcp)", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
        }

        if (discoveredMacs.isEmpty()) {
            item {
                OutlinedCard(
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Default.Bolt,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.primary
                        )
                        Text(
                            text = if (connection.isConnected) {
                                "Multicast browse suspended for 0% idle battery while connected."
                            } else {
                                "Doze-friendly passive listener active. Share from any app to wake transfer instantly."
                            },
                            style = MaterialTheme.typography.bodySmall
                        )
                    }
                }
            }
        } else {
            items(discoveredMacs, key = { it.deviceId }) { mac ->
                OutlinedCard(
                    modifier = Modifier.fillMaxWidth(),
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(Icons.Default.LaptopMac, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                        Spacer(Modifier.width(12.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(mac.name, fontWeight = FontWeight.SemiBold)
                            Text("${mac.hostIp}:${mac.controlPort} · ${mac.model}", style = MaterialTheme.typography.bodySmall)
                        }
                        Button(onClick = { onConnectPeer(mac) }) {
                            Text("Connect")
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ConnectionHeroCard(
    connection: ConnectionUiState,
    batteryPct: Int?,
    batteryCharging: Boolean,
    onScanQr: () -> Unit,
    onEnterCode: () -> Unit,
    onDisconnect: () -> Unit
) {
    val gradient = if (connection.isConnected) {
        Brush.linearGradient(listOf(Color(0xFF044E3A), Color(0xFF13388A)))
    } else {
        Brush.linearGradient(listOf(Color(0xFF0F172A), Color(0xFF05080F)))
    }

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(22.dp))
            .background(gradient)
            .padding(20.dp)
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(
                    modifier = Modifier
                        .size(10.dp)
                        .clip(CircleShape)
                        .background(if (connection.isConnected) Color(0xFF34D399) else Color(0xFF64748B))
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = when {
                        connection.isConnected && connection.isUsbTransport -> "CONNECTED · USB HIGH-SPEED"
                        connection.isConnected && connection.isP2pFallback -> "CONNECTED · WI-FI DIRECT P2P"
                        connection.isConnected -> "CONNECTED · TLS 1.3 + X25519 E2EE"
                        connection.sleepingIdle -> "EVENT-DRIVEN SLEEP · 0% IDLE DRAIN"
                        else -> "PASSIVE STANDBY · ZERO-OPEN READY"
                    },
                    color = Color.White.copy(alpha = 0.88f),
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.Bold
                )
            }

            Text(
                text = connection.activeMac?.name ?: "DroidLink Ready",
                color = Color.White,
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold
            )

            Text(
                text = if (connection.isConnected) {
                    buildString {
                        append("Mutual TLS 1.3 Pinned")
                        connection.rttLatencyMs?.let { append(" · $it ms RTT") }
                        batteryPct?.let { append(" · $it%${if (batteryCharging) " ⚡" else ""}") }
                    }
                } else {
                    "Scan your Mac’s QR code, enter the 6-digit code shown on Mac, or tap your discovered Mac below."
                },
                color = Color.White.copy(alpha = 0.82f),
                style = MaterialTheme.typography.bodyMedium
            )

            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                if (connection.isConnected) {
                    OutlinedButton(
                        onClick = onDisconnect,
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White)
                    ) {
                        Text("Disconnect")
                    }
                } else {
                    Button(
                        onClick = onScanQr,
                        colors = ButtonDefaults.buttonColors(containerColor = Color.White, contentColor = Color(0xFF090D16))
                    ) {
                        Icon(Icons.Default.QrCodeScanner, contentDescription = null)
                        Spacer(Modifier.width(6.dp))
                        Text("Scan QR")
                    }
                    OutlinedButton(
                        onClick = onEnterCode,
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = Color.White)
                    ) {
                        Icon(Icons.Default.Pin, contentDescription = null)
                        Spacer(Modifier.width(6.dp))
                        Text("6-Digit Code")
                    }
                }
            }
        }
    }
}

@Composable
private fun ActionTileCard(
    modifier: Modifier = Modifier,
    title: String,
    subtitle: String,
    icon: ImageVector,
    onClick: () -> Unit
) {
    OutlinedCard(
        onClick = onClick,
        modifier = modifier,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(icon, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
            Text(title, fontWeight = FontWeight.SemiBold)
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun TransferTabContent(
    context: Context,
    isConnected: Boolean,
    jobs: List<TransferJob>,
    onPickFiles: () -> Unit,
    onSendTextOrUrl: (String) -> Unit,
    onCancelJob: (TransferJob) -> Unit,
    onRetryJob: (TransferJob) -> Unit
) {
    var sharedInput by remember { mutableStateOf("") }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        item {
            OutlinedCard(
                modifier = Modifier.fillMaxWidth(),
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
            ) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text("Multi-Threaded Resumable Transfer", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                    Text(
                        "Streams 256 KB chunks across 4 parallel TLS 1.3 lanes with automatic byte-offset resume and SHA-256 verification. Saved automatically into Downloads/DroidLink.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Button(onClick = onPickFiles, modifier = Modifier.fillMaxWidth()) {
                        Icon(Icons.Default.AttachFile, contentDescription = null)
                        Spacer(Modifier.width(8.dp))
                        Text(if (isConnected) "Select Files to Send to Mac" else "Select Files (Auto-Wakes Mac Link)")
                    }
                }
            }
        }

        item {
            OutlinedCard(
                modifier = Modifier.fillMaxWidth(),
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
            ) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("Encrypted Link or Text Handoff", fontWeight = FontWeight.SemiBold)
                    OutlinedTextField(
                        value = sharedInput,
                        onValueChange = { sharedInput = it },
                        placeholder = { Text("https://... or text note for Mac") },
                        modifier = Modifier.fillMaxWidth()
                    )
                    Button(
                        onClick = {
                            onSendTextOrUrl(sharedInput)
                            sharedInput = ""
                        },
                        enabled = sharedInput.isNotBlank(),
                        modifier = Modifier.align(Alignment.End)
                    ) {
                        Text("Send to Mac")
                    }
                }
            }
        }

        item {
            Text("Smart Transfer Queue", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
        }

        if (jobs.isEmpty()) {
            item {
                Text(
                    "Queue idle. Share directly from Android Gallery or Files using “Send via DroidLink”!",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        } else {
            items(jobs, key = { it.sessionId }) { job ->
                OutlinedCard(
                    modifier = Modifier.fillMaxWidth(),
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(
                                text = if (job.isOutbound) "↑ To ${job.peerName}" else "↓ From ${job.peerName}",
                                fontWeight = FontWeight.Bold,
                                modifier = Modifier.weight(1f)
                            )
                            Text(Formatter.formatFileSize(context, job.totalBytes), style = MaterialTheme.typography.labelMedium)
                        }
                        Text(job.fileNames.joinToString(", "), maxLines = 2, style = MaterialTheme.typography.bodySmall)

                        when (job.state) {
                            TransferJob.State.WAITING, TransferJob.State.TRANSFERRING -> {
                                LinearProgressIndicator(progress = { job.progressFraction }, modifier = Modifier.fillMaxWidth())
                                val speedInfo = buildString {
                                    append("${Formatter.formatFileSize(context, job.transferredBytes)} / ${Formatter.formatFileSize(context, job.totalBytes)}")
                                    if (job.bytesPerSecond > 0L) {
                                        append(" · ${Formatter.formatFileSize(context, job.bytesPerSecond)}/s")
                                    }
                                    job.etaSeconds?.let { append(" · ETA ${it}s") }
                                }
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(speedInfo, style = MaterialTheme.typography.labelSmall, modifier = Modifier.weight(1f))
                                    TextButton(onClick = { onCancelJob(job) }) { Text("Cancel") }
                                }
                            }
                            TransferJob.State.COMPLETED -> {
                                Text(
                                    "✓ SHA-256 Verified · Saved in Downloads/DroidLink",
                                    color = MaterialTheme.colorScheme.primary,
                                    style = MaterialTheme.typography.labelMedium
                                )
                            }
                            TransferJob.State.CANCELLED -> {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text("Cancelled", style = MaterialTheme.typography.labelMedium, modifier = Modifier.weight(1f))
                                    if (job.canRetry) TextButton(onClick = { onRetryJob(job) }) { Text("Resume / Retry") }
                                }
                            }
                            TransferJob.State.FAILED -> {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(
                                        "Interrupted: ${job.errorReason ?: "Network drop"}",
                                        color = MaterialTheme.colorScheme.error,
                                        style = MaterialTheme.typography.labelMedium,
                                        modifier = Modifier.weight(1f)
                                    )
                                    if (job.canRetry) TextButton(onClick = { onRetryJob(job) }) { Text("Resume") }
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
private fun SettingsAndPermissionsTab(
    context: Context,
    refreshKey: Int,
    settings: AppSettings,
    onUpdateSettings: ((AppSettings) -> AppSettings) -> Unit,
    onRequestRuntimePermissions: (Array<String>) -> Unit
) {
    val notifListenerEnabled = remember(refreshKey) {
        NotificationManagerCompat.getEnabledListenerPackages(context).contains(context.packageName)
    }
    val postNotifGranted = remember(refreshKey) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        } else true
    }
    val callsGranted = remember(refreshKey) {
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED &&
                ContextCompat.checkSelfPermission(context, Manifest.permission.ANSWER_PHONE_CALLS) == PackageManager.PERMISSION_GRANTED
    }
    val smsGranted = remember(refreshKey) {
        ContextCompat.checkSelfPermission(context, Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED &&
                ContextCompat.checkSelfPermission(context, Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        item {
            Text("Display & Power Theme", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
        }

        item {
            OutlinedCard(
                modifier = Modifier.fillMaxWidth(),
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    listOf(
                        ThemePreference.PURE_AMOLED to "Pure AMOLED",
                        ThemePreference.SYSTEM_ADAPTIVE to "Adaptive",
                        ThemePreference.LIGHT to "Light"
                    ).forEach { (pref, label) ->
                        FilterChip(
                            selected = settings.themePreference == pref,
                            onClick = { onUpdateSettings { it.copy(themePreference = pref) } },
                            label = { Text(label) }
                        )
                    }
                }
            }
        }

        item {
            Text("Smart Transfer & Continuity", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
        }

        item {
            OutlinedCard(
                modifier = Modifier.fillMaxWidth(),
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
            ) {
                Column(modifier = Modifier.padding(12.dp)) {
                    SettingSwitchRow("Passive Background Listener (Doze-Safe)", settings.backgroundListenerEnabled) { v ->
                        onUpdateSettings { it.copy(backgroundListenerEnabled = v) }
                    }
                    SettingSwitchRow("Auto-Reconnect Trusted Macs", settings.autoReconnectEnabled) { v ->
                        onUpdateSettings { it.copy(autoReconnectEnabled = v) }
                    }
                    SettingSwitchRow("Wi-Fi Direct / P2P Routerless Fallback", settings.wifiDirectFallbackEnabled) { v ->
                        onUpdateSettings { it.copy(wifiDirectFallbackEnabled = v) }
                    }
                    SettingSwitchRow("Auto-Open Received Files & Links", settings.autoOpenReceivedEnabled) { v ->
                        onUpdateSettings { it.copy(autoOpenReceivedEnabled = v) }
                    }
                    SettingSwitchRow("Instant E2EE Clipboard Sync", settings.clipboardSyncEnabled) { v ->
                        onUpdateSettings { it.copy(clipboardSyncEnabled = v) }
                    }
                    SettingSwitchRow("Clipboard Image Sync (PNG)", settings.clipboardImageSyncEnabled) { v ->
                        onUpdateSettings { it.copy(clipboardImageSyncEnabled = v) }
                    }
                    SettingSwitchRow("Notification Mirroring", settings.notificationSyncEnabled) { v ->
                        onUpdateSettings { it.copy(notificationSyncEnabled = v) }
                    }
                    SettingSwitchRow("Battery & Thermal Telemetry", settings.batterySyncEnabled) { v ->
                        onUpdateSettings { it.copy(batterySyncEnabled = v) }
                    }
                    SettingSwitchRow("Call & SMS Continuity", settings.callSyncEnabled && settings.smsSyncEnabled) { v ->
                        onUpdateSettings { it.copy(callSyncEnabled = v, smsSyncEnabled = v) }
                    }
                }
            }
        }

        item {
            Spacer(Modifier.height(4.dp))
            Text("System Permissions", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
        }

        if (!notifListenerEnabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            item {
                RestrictedSettingsHelperCard(context)
            }
        }

        item {
            PermissionRowCard(
                title = "Notification Mirroring & Replies",
                subtitle = if (notifListenerEnabled) "Active" else "Tap Step 1 above first if Android greys out the toggle",
                granted = notifListenerEnabled,
                onGrant = {
                    context.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }
            )
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            item {
                PermissionRowCard(
                    title = "Active Transfer Speed Notification",
                    subtitle = if (postNotifGranted) "Granted" else "Shows live MB/s & ETA during active transfers only",
                    granted = postNotifGranted,
                    onGrant = { onRequestRuntimePermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS)) }
                )
            }
        }

        item {
            PermissionRowCard(
                title = "Incoming Call Continuity",
                subtitle = if (callsGranted) "Granted" else "Displays caller name & Answer/Decline on Mac",
                granted = callsGranted,
                onGrant = {
                    onRequestRuntimePermissions(
                        arrayOf(
                            Manifest.permission.READ_PHONE_STATE,
                            Manifest.permission.READ_CALL_LOG,
                            Manifest.permission.ANSWER_PHONE_CALLS,
                            Manifest.permission.READ_CONTACTS
                        )
                    )
                }
            )
        }

        item {
            PermissionRowCard(
                title = "SMS Inline Mac Replies",
                subtitle = if (smsGranted) "Granted" else "Relays SMS messages over E2EE TLS 1.3",
                granted = smsGranted,
                onGrant = {
                    onRequestRuntimePermissions(
                        arrayOf(
                            Manifest.permission.RECEIVE_SMS,
                            Manifest.permission.SEND_SMS,
                            Manifest.permission.READ_CONTACTS
                        )
                    )
                }
            )
        }
    }
}

@Composable
private fun PermissionRowCard(title: String, subtitle: String, granted: Boolean, onGrant: () -> Unit) {
    OutlinedCard(
        modifier = Modifier.fillMaxWidth(),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(14.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(
                imageVector = if (granted) Icons.Default.CheckCircle else Icons.Default.PrivacyTip,
                contentDescription = null,
                tint = if (granted) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.secondary
            )
            Spacer(Modifier.width(12.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(title, fontWeight = FontWeight.SemiBold)
                Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (!granted) {
                FilledTonalButton(onClick = onGrant) { Text("Enable") }
            }
        }
    }
}

@Composable
private fun SettingSwitchRow(label: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp, horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(label, modifier = Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}

@Composable
private fun SecurityAndDevicesTab(
    integrity: IntegrityReport,
    localFingerprint: String,
    e2eeActive: Boolean,
    controlPort: Int,
    transferPort: Int,
    activeMacId: String?,
    trustedMacs: List<TrustedMacDevice>,
    onScanQr: () -> Unit,
    onReconnect: (TrustedMacDevice) -> Unit,
    onDisconnect: () -> Unit,
    onRevoke: (TrustedMacDevice) -> Unit
) {
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        item {
            OutlinedCard(
                modifier = Modifier.fillMaxWidth(),
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
            ) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(
                            imageVector = if (integrity.passed) Icons.Default.Shield else Icons.Default.Warning,
                            contentDescription = null,
                            tint = if (integrity.passed) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.error
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(
                            text = if (integrity.passed) "Runtime Anti-Tamper & E2EE Verified" else "Integrity Alert",
                            fontWeight = FontWeight.Bold
                        )
                    }
                    Text(
                        "Transport: Mutual TLS 1.3 · Session: ${if (e2eeActive) "X25519 + AES-256-GCM Active" else "X25519 Ready"}",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.primary
                    )
                    Text("Hardware Keystore ECDSA P-256 Digest:", style = MaterialTheme.typography.labelSmall)
                    Text(
                        localFingerprint.chunked(4).take(8).joinToString(":"),
                        fontFamily = FontFamily.Monospace,
                        style = MaterialTheme.typography.bodySmall
                    )
                    Text(
                        "Ports: $controlPort (WSS) / $transferPort (TLS Stream) · Anti-Frida/Xposed Guard ON",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
        }

        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Trusted Mac Computers", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                Button(onClick = onScanQr) { Text("Pair New Mac") }
            }
        }

        if (trustedMacs.isEmpty()) {
            item {
                Text(
                    "No paired Macs yet. Scan your Mac’s DroidLink QR code or enter its 6-digit code once to establish permanent auto-trust.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        } else {
            items(trustedMacs, key = { it.deviceId }) { mac ->
                val isActive = mac.deviceId == activeMacId
                OutlinedCard(
                    modifier = Modifier.fillMaxWidth(),
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(
                                Icons.Default.VerifiedUser,
                                contentDescription = null,
                                tint = if (isActive) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline
                            )
                            Spacer(Modifier.width(8.dp))
                            Column(modifier = Modifier.weight(1f)) {
                                Text("${mac.name} (${mac.model})", fontWeight = FontWeight.Bold)
                                Text(
                                    "Pinned SHA-256: ${mac.certFingerprint.take(24)}…",
                                    fontFamily = FontFamily.Monospace,
                                    style = MaterialTheme.typography.labelSmall
                                )
                            }
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (isActive) {
                                OutlinedButton(onClick = onDisconnect) { Text("Disconnect") }
                            } else if (mac.lastKnownIp != null) {
                                FilledTonalButton(onClick = { onReconnect(mac) }) { Text("Wake & Connect") }
                            }
                            TextButton(
                                onClick = { onRevoke(mac) },
                                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)
                            ) {
                                Text("Revoke Trust")
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PairingPinDialog(
    prompt: PendingMacPairingPrompt,
    onAccept: () -> Unit,
    onDecline: () -> Unit
) {
    AlertDialog(
        onDismissRequest = onDecline,
        icon = { Icon(Icons.Default.Lock, contentDescription = null) },
        title = { Text("Trust “${prompt.deviceName}”?") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Text("Confirm that DroidLink on your Mac (${prompt.model}) displays this 6-digit PIN:")
                Text(
                    text = prompt.sasCode,
                    style = MaterialTheme.typography.headlineMedium,
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Bold
                )
            }
        },
        confirmButton = {
            Button(onClick = onAccept) { Text("Trust Permanently") }
        },
        dismissButton = {
            TextButton(onClick = onDecline) { Text("Decline") }
        }
    )
}

@Composable
private fun RestrictedSettingsHelperCard(context: Context) {
    OutlinedCard(
        modifier = Modifier.fillMaxWidth(),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.primary)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.LockOpen, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                Spacer(Modifier.width(8.dp))
                Text("Unlock Greyed-Out Notification Access (Android 13+)", fontWeight = FontWeight.Bold)
            }
            Text(
                "Android 13+ blocks Notification Access for sideloaded APKs until unlocked once:\n" +
                    "1. Tap “Step 1: Open App Info” → tap ⋮ (top-right corner) → tap “Allow restricted settings”.\n" +
                    "2. Tap “Step 2: Enable Notification Access” and turn DroidLink ON.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilledTonalButton(
                    onClick = {
                        val intent = Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.fromParts("package", context.packageName, null)
                        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(intent)
                    },
                    modifier = Modifier.weight(1f)
                ) {
                    Text("Step 1: App Info")
                }
                Button(
                    onClick = {
                        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(intent)
                    },
                    modifier = Modifier.weight(1f)
                ) {
                    Text("Step 2: Turn On")
                }
            }
        }
    }
}

@Composable
private fun ManualCodePairDialog(
    initialHost: String,
    onPair: (String, String) -> Unit,
    onDismiss: () -> Unit
) {
    var hostInput by remember(initialHost) { mutableStateOf(initialHost) }
    var codeInput by remember { mutableStateOf("") }

    AlertDialog(
        onDismissRequest = onDismiss,
        icon = { Icon(Icons.Default.Pin, contentDescription = null) },
        title = { Text("Pair with Mac 6-Digit Code") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(
                    "Open DroidLink on your Mac → Pair Android Device → enter the Mac IP:Port and 6-Digit Pairing Code shown on screen:",
                    style = MaterialTheme.typography.bodySmall
                )
                OutlinedTextField(
                    value = hostInput,
                    onValueChange = { hostInput = it },
                    label = { Text("Mac IP Address (or IP:Port)") },
                    placeholder = { Text("192.168.1.42:47921") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
                OutlinedTextField(
                    value = codeInput,
                    onValueChange = { codeInput = it.filter { ch -> ch.isLetterOrDigit() }.take(12) },
                    label = { Text("6-Digit Pairing Code") },
                    placeholder = { Text("482915") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
            }
        },
        confirmButton = {
            Button(
                onClick = { onPair(hostInput, codeInput) },
                enabled = hostInput.isNotBlank() && codeInput.length >= 6
            ) {
                Text("Pair Now")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        }
    )
}
