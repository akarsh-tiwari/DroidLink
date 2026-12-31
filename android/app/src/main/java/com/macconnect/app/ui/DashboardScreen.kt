package com.macconnect.app.ui

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.text.format.Formatter
import android.util.Base64
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.droidlink.app.audio.AudioOutputRoute
import com.droidlink.app.audio.ReverseAudioUiState
import com.droidlink.app.display.MacRemoteDesktopLaunchCard
import com.droidlink.app.proximity.ProximityAutoLockUiState
import com.droidlink.app.proximity.ProximityLockPolicy
import com.droidlink.app.system.WebcamResolutionPreset
import com.droidlink.app.system.WebcamStreamUiState
import com.droidlink.app.transfer.TransferTelemetry
import com.droidlink.app.transfer.db.TransferRecordEntity
import com.droidlink.app.update.GitHubUpdaterSettingsCard
import com.droidlink.app.update.ReleaseNotesPreviewDialog
import com.droidlink.app.update.ReleaseUpdateInfo
import com.droidlink.app.update.UpdateAvailableOverviewBanner
import com.droidlink.app.update.UpdateUiState
import com.macconnect.app.BuildConfig
import com.macconnect.app.R
import com.macconnect.app.network.ConnectionLifecycleState
import com.macconnect.app.network.DiscoveredMacPeer
import com.macconnect.app.network.PendingMacPairingPrompt
import com.macconnect.app.security.IntegrityReport
import com.macconnect.app.security.TrustedMacDevice
import com.macconnect.app.service.AppSettings
import com.macconnect.app.service.ConnectionUiState
import com.macconnect.app.service.MacConnectRepository
import com.macconnect.app.service.ThemePreference
import androidx.compose.ui.platform.testTag
import com.droidlink.app.mirror.LaunchableAndroidApp
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.SingleAppMirrorLaunchPayload
import com.droidlink.app.protocol.UcStatePayload
import com.droidlink.app.ui.MacroDeckScreen
import com.macconnect.app.transfer.TransferCoordinator
import com.macconnect.app.transfer.TransferJob
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private enum class NavSection(val title: String, val icon: ImageVector, val testTag: String) {
    OVERVIEW("Overview", Icons.Default.Dashboard, "nav_tab_overview"),
    FILES_SYNC("Files", Icons.Default.FolderShared, "nav_tab_files"),
    MIRROR_AV("Mirror", Icons.Default.Cast, "nav_tab_mirror"),
    INPUT_CONTROL("Control", Icons.Default.TouchApp, "nav_tab_control"),
    SECURITY_HEALTH("Security", Icons.Default.VerifiedUser, "nav_tab_security")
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
    val showWhatsNew by repository.showWhatsNew.collectAsState()
    val webcamState by repository.webcamState.collectAsState()
    val mirrorState by repository.mirrorState.collectAsState()
    val mirrorAccessibilityReady by repository.mirrorAccessibilityReady.collectAsState()
    val pendingMirrorRequest by repository.pendingMirrorStartRequest.collectAsState()
    val multiNetworkState by repository.multiNetworkState.collectAsState()
    val continuityV3State by repository.continuityV3State.collectAsState()
    val wifiDirectCredentials by repository.wifiDirectCredentials.collectAsState()
    val wifiDirectError by repository.wifiDirectError.collectAsState()
    val reverseAudioState by repository.reverseAudioState.collectAsState()
    val proximityAutoLockState by repository.proximityAutoLockState.collectAsState()
    val proximityOverlayState by repository.proximityOverlayState.collectAsState()
    val isBleProximityActive by repository.isBleProximityActive.collectAsState()
    val chunkedTelemetry by repository.chunkedTelemetry.collectAsState()
    val findMacState by repository.findMacState.collectAsState()
    val quickNotes by repository.quickNotes.collectAsState()
    val pinnedSnippets by repository.pinnedSnippets.collectAsState()
    val remoteClipboardFile by repository.remoteClipboardFileHandle.collectAsState()
    val appFilters by repository.appNotificationFilters.collectAsState()
    val dndDirection by repository.dndSyncDirection.collectAsState()
    val lowBatteryThreshold by repository.lowBatteryThreshold.collectAsState()
    val storageStatus by repository.storageStatus.collectAsState()
    val screenshotConfig by repository.screenshotConfig.collectAsState()
    val scheduledBackupStatus by repository.scheduledBackupStatus.collectAsState()
    val requireDialConfirmation by repository.requireDialConfirmation.collectAsState()
    val pendingDialRequest by repository.pendingDialRequest.collectAsState()
    val pendingWidgetAction by repository.pendingWidgetAction.collectAsState()
    val ecoPowerPolicy by repository.ecoPowerState.collectAsState()
    val ecoPowerProfile by repository.ecoPowerProfile.collectAsState()
    val privacyShieldState by repository.privacyShieldState.collectAsState()
    val diagnosticsTelemetry by repository.diagnosticsTelemetry.collectAsState()
    val permissionHealth by repository.permissionHealth.collectAsState()
    val latestSmartOtp by repository.latestSmartOtp.collectAsState()
    val pendingOfflineQueueCount by repository.pendingOfflineQueueCount.collectAsState(initial = 0)
    val offlineQueueItems by remember {
        repository.v2Bridge.offlineQueue.observeActiveQueue()
    }.collectAsState(initial = emptyList())
    val securityAuditEntries by remember {
        repository.v2Bridge.privacyShield.observeAuditLog(80) ?: flowOf(emptyList())
    }.collectAsState(initial = emptyList())
    val qosStatus by repository.v2Bridge.bandwidthQos.status.collectAsState()
    val dictationState by repository.v2Bridge.voiceDictation.state.collectAsState()
    val universalControlState by repository.v2Bridge.universalControlReceiver.state.collectAsState()
    val mirrorAccessibilityWarning by repository.v2Bridge.zeroAdbMirror.accessibilityWarning.collectAsState()
    val macRemoteDesktopState by repository.v2Bridge.macRemoteDesktop.state.collectAsState()
    val sidecarDisplayState by repository.v2Bridge.sidecarDisplay.state.collectAsState()
    val activeMarkupSession by repository.v2Bridge.documentScanner.activeMarkupSession.collectAsState()
    val updaterState by repository.v2Bridge.githubUpdater.uiState.collectAsState()
    val updaterAutoCheck by repository.v2Bridge.githubUpdater.autoCheckEnabled.collectAsState()
    val updaterLastCheckedMs by repository.v2Bridge.githubUpdater.lastCheckedEpochMs.collectAsState()
    val updaterBannerDismissed by repository.v2Bridge.githubUpdater.bannerDismissedForSession.collectAsState()

    val uiScope = rememberCoroutineScope()

    var currentTab by remember { mutableStateOf(NavSection.OVERVIEW) }
    var showTrackpadScreen by remember { mutableStateOf(false) }
    var showQuickNotesScreen by remember { mutableStateOf(false) }
    var showMacroDeckScreen by remember { mutableStateOf(false) }
    var showSingleAppPicker by remember { mutableStateOf(false) }
    var launchableApps by remember { mutableStateOf<List<LaunchableAndroidApp>>(emptyList()) }
    var singleAppFilterQuery by remember { mutableStateOf("") }
    var ocrStatusBanner by remember { mutableStateOf<String?>(null) }
    var showQrScanner by remember { mutableStateOf(false) }
    var showManualCodeDialog by remember { mutableStateOf(false) }
    var showQuickShareSheet by remember { mutableStateOf(false) }
    var showResetConfirmDialog by remember { mutableStateOf(false) }
    var editingProfileMac by remember { mutableStateOf<TrustedMacDevice?>(null) }
    var previewingUpdateRelease by remember { mutableStateOf<ReleaseUpdateInfo?>(null) }
    var pendingUnverifiedOverviewInstall by remember { mutableStateOf<UpdateUiState.ReadyToInstall?>(null) }
    var showOverviewUnknownSourcesDialog by remember { mutableStateOf(false) }
    var historySearchQuery by remember { mutableStateOf("") }
    var permissionRefreshTick by remember { mutableIntStateOf(0) }

    val transferHistory by remember(historySearchQuery) {
        repository.observeTransferHistory(historySearchQuery)
    }.collectAsState(initial = emptyList())

    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner) {
        val obs = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                permissionRefreshTick++
                repository.callAndSmsMonitor.refreshPermissions()
                repository.broadcastPresenceNow()
                repository.refreshMultiNetwork()
                repository.v2Bridge.diagnostics.refreshSnapshot()
                repository.v2Bridge.githubUpdater.onAppForegrounded()
            }
        }
        lifecycleOwner.lifecycle.addObserver(obs)
        onDispose { lifecycleOwner.lifecycle.removeObserver(obs) }
    }

    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) {
            repository.enqueueOrSendUris(uris)
            currentTab = NavSection.FILES_SYNC
        }
    }

    val mediaPicker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) { uris ->
        if (uris.isNotEmpty()) {
            repository.enqueueOrSendUris(uris)
            currentTab = NavSection.FILES_SYNC
        }
    }

    val folderPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { treeUri ->
        if (treeUri != null) {
            repository.enqueueOrSendFolderTree(treeUri)
            currentTab = NavSection.FILES_SYNC
        }
    }

    val latestPhotoPermLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) {
            if (!repository.sendLatestPhotoOrScreenshotToMac()) {
                mediaPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
            }
        } else {
            mediaPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
        }
    }

    fun triggerLatestPhotoOneTap() {
        val perm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_IMAGES
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
        val hasPerm = ContextCompat.checkSelfPermission(context, perm) == PackageManager.PERMISSION_GRANTED
        if (hasPerm) {
            if (!repository.sendLatestPhotoOrScreenshotToMac()) {
                mediaPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
            }
        } else {
            latestPhotoPermLauncher.launch(perm)
        }
    }

    val multiPermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) {
        permissionRefreshTick++
        repository.callAndSmsMonitor.refreshPermissions()
        repository.restartBleProximity()
    }

    val webcamPermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { grants ->
        if (grants[Manifest.permission.CAMERA] == true) {
            repository.startVirtualWebcam()
        }
    }

    val micOnlyPermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            repository.startOrStopVirtualMicOnly()
        }
    }

    val dictationPermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            repository.v2Bridge.voiceDictation.startDictation(
                targetDeviceId = connectionState.activeMac?.deviceId
            )
        }
    }

    val docScannerPermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            repository.v2Bridge.documentScanner.launchScannerActivity()
        }
    }

    val ocrImagePicker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia()
    ) { uri ->
        if (uri != null) {
            ocrStatusBanner = context.getString(R.string.batch9_ocr_processing)
            uiScope.launch {
                val bitmap = withContext(Dispatchers.IO) {
                    runCatching {
                        context.contentResolver.openInputStream(uri)?.use { stream ->
                            BitmapFactory.decodeStream(stream)
                        }
                    }.getOrNull()
                }
                if (bitmap == null) {
                    ocrStatusBanner = context.getString(R.string.batch9_ocr_empty)
                    return@launch
                }
                val result = try {
                    repository.v2Bridge.onDeviceOcr.recognizeBitmap(bitmap)
                } finally {
                    bitmap.recycle()
                }
                val extracted = result.fullText.trim()
                if (extracted.isNotEmpty()) {
                    repository.v2Bridge.onDeviceOcr.copyExtractedTextToClipboard(extracted)
                    val preview = extracted.replace('\n', ' ').take(48)
                    ocrStatusBanner = context.getString(R.string.batch9_ocr_copied, extracted.length, preview)
                } else {
                    ocrStatusBanner = result.errorMessage ?: context.getString(R.string.batch9_ocr_empty)
                }
            }
        }
    }

    val mediaProjectionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        val data = result.data
        if (result.resultCode == Activity.RESULT_OK && data != null) {
            repository.startZeroAdbMirrorWithConsent(result.resultCode, data)
        }
    }

    fun requestZeroAdbMirrorConsent() {
        val mpm = context.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager ?: return
        mediaProjectionLauncher.launch(mpm.createScreenCaptureIntent())
    }

    fun triggerWebcamStartOrStop() {
        if (webcamState.isStreaming) {
            repository.stopVirtualWebcam()
        } else {
            val hasCam = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
            if (hasCam) {
                repository.startVirtualWebcam()
            } else {
                webcamPermLauncher.launch(arrayOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO))
            }
        }
    }

    fun triggerVirtualMicOnly() {
        if (webcamState.isStreaming && webcamState.isAudioOnly) {
            repository.startOrStopVirtualMicOnly()
        } else {
            val hasMic = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
            if (hasMic) {
                repository.startOrStopVirtualMicOnly()
            } else {
                micOnlyPermLauncher.launch(Manifest.permission.RECORD_AUDIO)
            }
        }
    }

    LaunchedEffect(pendingWidgetAction) {
        when (pendingWidgetAction) {
            com.droidlink.app.widget.DroidLinkWidgetStateStore.ACTION_SEND_FILE -> {
                repository.consumeWidgetAction()
                filePicker.launch(arrayOf("*/*"))
            }
            com.droidlink.app.tiles.ScreenMirrorTileService.ACTION_START_MIRROR -> {
                currentTab = NavSection.MIRROR_AV
                repository.consumeWidgetAction()
                requestZeroAdbMirrorConsent()
            }
        }
    }

    if (showTrackpadScreen) {
        WirelessTrackpadScreen(
            client = repository.trackpadClient,
            macName = connectionState.activeMac?.displayLabel ?: "Mac",
            onBack = { showTrackpadScreen = false }
        )
        return
    }

    if (showQuickNotesScreen) {
        QuickNotesScreen(
            notes = quickNotes,
            onUpsertNote = { id, title, body, pinned -> repository.upsertQuickNote(id, title, body, pinned) },
            onDeleteNote = { repository.deleteQuickNote(it) },
            onRequestSync = { repository.requestQuickNotesSync() },
            onBack = { showQuickNotesScreen = false },
            pendingOfflineCount = pendingOfflineQueueCount
        )
        return
    }

    if (showMacroDeckScreen) {
        BackHandler { showMacroDeckScreen = false }
        Scaffold(
            containerColor = MaterialTheme.colorScheme.background,
            topBar = {
                TopAppBar(
                    colors = TopAppBarDefaults.topAppBarColors(
                        containerColor = MaterialTheme.colorScheme.background
                    ),
                    navigationIcon = {
                        IconButton(
                            onClick = { showMacroDeckScreen = false },
                            modifier = Modifier.testTag("macro_deck_back_button")
                        ) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Filled.ArrowBack,
                                contentDescription = stringResource(R.string.batch9_back_cta)
                            )
                        }
                    },
                    title = {
                        Text(
                            text = stringResource(R.string.macro_deck_title),
                            style = MaterialTheme.typography.titleLarge,
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                )
            }
        ) { macroPad ->
            MacroDeckScreen(
                viewModel = repository.v2Bridge.macroDeck,
                modifier = Modifier
                    .padding(macroPad)
                    .fillMaxSize()
            )
        }
        return
    }

    val pendingInboundOffers = remember(transferJobs) {
        transferJobs.filter { !it.isOutbound && it.state == TransferJob.State.AWAITING_ACCEPTANCE }
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background
                ),
                title = {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            "DroidLink",
                            style = MaterialTheme.typography.titleLarge,
                            fontWeight = FontWeight.SemiBold
                        )
                        MacQuickSwitcherChip(
                            activeMac = connectionState.activeMac,
                            trustedMacs = trustedMacs,
                            connectedMacIds = connectionState.connectedMacIds,
                            onSelectMac = { repository.switchOrConnectMac(it) },
                            onEditProfile = { editingProfileMac = it },
                            onPairNewMac = { showQrScanner = true }
                        )
                    }
                },
                actions = {
                    val isLightTheme = settings.themePreference == ThemePreference.LIGHT
                    IconButton(
                        onClick = {
                            val next = if (isLightTheme) ThemePreference.OBSIDIAN_DARK else ThemePreference.LIGHT
                            repository.updateSettings { it.copy(themePreference = next) }
                        },
                        modifier = Modifier.testTag("theme_quick_toggle")
                    ) {
                        Icon(
                            imageVector = if (isLightTheme) Icons.Default.DarkMode else Icons.Default.LightMode,
                            contentDescription = if (isLightTheme) "Switch to Obsidian Dark Mode" else "Switch to Alabaster Light Mode",
                            tint = MaterialTheme.colorScheme.primary
                        )
                    }
                    IconButton(
                        onClick = { repository.broadcastPresenceNow() },
                        modifier = Modifier.testTag("topbar_refresh_nearby")
                    ) {
                        Icon(
                            Icons.Default.Refresh,
                            contentDescription = "Refresh Nearby",
                            tint = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    IconButton(
                        onClick = { showManualCodeDialog = true },
                        modifier = Modifier.testTag("topbar_manual_pin")
                    ) {
                        Icon(Icons.Default.Pin, contentDescription = "Pair with 6-Digit Code")
                    }
                    IconButton(
                        onClick = { showQrScanner = true },
                        modifier = Modifier.testTag("topbar_qr_scanner")
                    ) {
                        Icon(Icons.Default.QrCodeScanner, contentDescription = "Scan Mac QR")
                    }
                }
            )
        },
        bottomBar = {
            Column {
                HorizontalDivider(thickness = 1.dp, color = MaterialTheme.colorScheme.outline)
                NavigationBar(
                    containerColor = MaterialTheme.colorScheme.surfaceContainer,
                    tonalElevation = 0.dp
                ) {
                    NavSection.entries.forEach { tab ->
                        NavigationBarItem(
                            selected = currentTab == tab,
                            onClick = { currentTab = tab },
                            modifier = Modifier.testTag(tab.testTag),
                            icon = {
                                if (tab == NavSection.FILES_SYNC && pendingOfflineQueueCount > 0) {
                                    BadgedBox(
                                        badge = {
                                            Badge { Text(pendingOfflineQueueCount.toString()) }
                                        }
                                    ) {
                                        Icon(tab.icon, contentDescription = tab.title)
                                    }
                                } else {
                                    Icon(tab.icon, contentDescription = tab.title)
                                }
                            },
                            label = {
                                Text(
                                    tab.title,
                                    style = MaterialTheme.typography.labelSmall,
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
        Box(modifier = Modifier.padding(innerPadding).fillMaxSize()) {
            when (currentTab) {
                NavSection.OVERVIEW -> ContinuityHubContent(
                    context = context,
                    refreshKey = permissionRefreshTick,
                    connection = connectionState,
                    settings = settings,
                    batteryPct = batteryStatus?.percent,
                    batteryCharging = batteryStatus?.isCharging == true,
                    discoveredMacs = discoveredMacs,
                    trustedMacs = trustedMacs,
                    pendingOffers = pendingInboundOffers,
                    recentJobs = transferJobs.take(3),
                    onScanQr = { showQrScanner = true },
                    onEnterCode = { showManualCodeDialog = true },
                    onPickFiles = { filePicker.launch(arrayOf("*/*")) },
                    onPickFolder = { folderPicker.launch(null) },
                    onSendLatestPhoto = { triggerLatestPhotoOneTap() },
                    onSyncClipboard = { repository.sendClipboardNow() },
                    onTapConnectedNode = { showQuickShareSheet = true },
                    onConnectDiscovered = { repository.sessionManager.connectOrPairDiscoveredMac(it, userInitiated = true) },
                    onReconnectTrusted = { repository.sessionManager.tryReconnectTrustedMac(it, userInitiated = true) },
                    onDisconnect = { repository.disconnectCurrentMac() },
                    onAcceptOffer = { repository.acceptInboundTransfer(it) },
                    onDeclineOffer = { repository.declineInboundTransfer(it) },
                    onToggleAutoAccept = { enabled -> repository.updateSettings { it.copy(autoAcceptTrustedEnabled = enabled) } },
                    onCancelJob = { repository.cancelTransfer(it) },
                    onRetryJob = { repository.retryTransfer(it) },
                    onOpenSaved = { path -> TransferCoordinator.openSavedFile(context, path) },
                    webcamState = webcamState,
                    reverseAudioState = reverseAudioState,
                    proximityAutoLockState = proximityAutoLockState,
                    onOpenTrackpad = { showTrackpadScreen = true },
                    onToggleWebcam = { triggerWebcamStartOrStop() },
                    onToggleWebcamFacing = { repository.toggleWebcamFacing() },
                    onSelectWebcamResolution = { repository.setWebcamResolution(it) },
                    onToggleWebcamMic = { repository.toggleWebcamMicMute() },
                    onToggleWebcamTorch = { repository.toggleWebcamTorch() },
                    onToggleVirtualMicOnly = { triggerVirtualMicOnly() },
                    onToggleReverseAudio = { repository.startOrStopReverseAudio() },
                    onReverseAudioVolume = { repository.setReverseAudioVolume(it) },
                    onReverseAudioMute = { repository.toggleReverseAudioMute() },
                    onReverseAudioRoute = { repository.selectReverseAudioRoute(it) },
                    onUpdateProximityLockPolicy = { repository.updateProximityLockPolicy(it) },
                    bentoHeaderContent = {
                        pendingMirrorRequest?.let {
                            Surface(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .testTag("overview_pending_mirror_banner"),
                                shape = RoundedCornerShape(16.dp),
                                color = MaterialTheme.colorScheme.surfaceContainer,
                                border = BorderStroke(1.dp, MaterialTheme.colorScheme.primary)
                            ) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    Icon(
                                        imageVector = Icons.Default.Cast,
                                        contentDescription = stringResource(R.string.batch9_pending_mirror_title),
                                        tint = MaterialTheme.colorScheme.primary
                                    )
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = stringResource(R.string.batch9_pending_mirror_title),
                                            style = MaterialTheme.typography.titleSmall,
                                            fontWeight = FontWeight.SemiBold
                                        )
                                        Text(
                                            text = stringResource(R.string.batch9_pending_mirror_subtitle),
                                            style = MaterialTheme.typography.labelSmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                    TextButton(
                                        onClick = { repository.dismissMirrorRequest() },
                                        modifier = Modifier
                                            .heightIn(min = 48.dp)
                                            .testTag("overview_dismiss_mirror_button")
                                    ) {
                                        Text(stringResource(R.string.batch9_dismiss_cta))
                                    }
                                    Button(
                                        onClick = { requestZeroAdbMirrorConsent() },
                                        modifier = Modifier
                                            .heightIn(min = 48.dp)
                                            .testTag("overview_approve_mirror_button")
                                    ) {
                                        Text(stringResource(R.string.batch9_approve_cta))
                                    }
                                }
                            }
                        }
                        UpdateAvailableOverviewBanner(
                            state = updaterState,
                            dismissedForSession = updaterBannerDismissed,
                            onOpenPreview = { previewingUpdateRelease = it },
                            onDismissLater = { repository.v2Bridge.githubUpdater.dismissBannerForSession() },
                            onInstallReady = { ready ->
                                if (!repository.v2Bridge.githubUpdater.canRequestPackageInstalls()) {
                                    showOverviewUnknownSourcesDialog = true
                                } else if (!ready.verified) {
                                    pendingUnverifiedOverviewInstall = ready
                                } else {
                                    repository.v2Bridge.githubUpdater.launchApkInstaller(ready.file)
                                }
                            }
                        )
                        latestSmartOtp?.let { otp ->
                            Surface(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .testTag("smart_otp_overview_banner"),
                                shape = RoundedCornerShape(16.dp),
                                color = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.7f),
                                border = BorderStroke(1.dp, MaterialTheme.colorScheme.secondary)
                            ) {
                                Row(
                                    modifier = Modifier.fillMaxWidth().padding(12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    Icon(Icons.Default.Password, contentDescription = "Smart OTP", tint = MaterialTheme.colorScheme.secondary)
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = "OTP ${otp.code} · ${otp.sender}",
                                            style = MaterialTheme.typography.titleSmall,
                                            fontFamily = FontFamily.Monospace,
                                            fontWeight = FontWeight.Bold
                                        )
                                        Text(
                                            text = if (otp.isBankingOrUpi) "60s auto-expire · Banking shield" else "60s auto-expire · Sent to Mac",
                                            style = MaterialTheme.typography.labelSmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                    FilledTonalButton(
                                        onClick = { repository.sendClipboardNow() },
                                        modifier = Modifier.heightIn(min = 48.dp)
                                    ) {
                                        Text("Push")
                                    }
                                }
                            }
                        }
                        AndroidRttSparklineAndTransportCard(
                            connection = connectionState,
                            bleActive = isBleProximityActive,
                            onRefreshNetwork = { repository.refreshMultiNetwork() },
                            onProbeVpnP2p = { repository.probeStunP2p() },
                            multiNetworkState = multiNetworkState,
                            onTransportFeedback = { repository.flashNotice(it) }
                        )
                        ContinuityFloatingPillStrip(
                            proximityOverlayState = proximityOverlayState,
                            isBleProximityActive = isBleProximityActive,
                            screenshotConfig = screenshotConfig,
                            dndDirection = dndDirection,
                            isMacConnected = connectionState.isConnected,
                            onTriggerBleSend = {
                                if (proximityOverlayState is com.droidlink.app.proximity.ProximityOverlayState.NearbyReady) {
                                    repository.confirmProximityHandoff()
                                } else {
                                    filePicker.launch(arrayOf("*/*"))
                                }
                            },
                            onOpenLatestScreenshot = { triggerLatestPhotoOneTap() },
                            onCopyClipboard = { repository.sendClipboardNow() },
                            onCycleDndDirection = {
                                val dirs = com.droidlink.app.system.DndSyncDirection.entries
                                val next = dirs[(dirs.indexOf(dndDirection) + 1) % dirs.size]
                                repository.setDndSyncDirection(next)
                            }
                        )
                        Phase5BentoDashboardSection(
                            context = context,
                            connection = connectionState,
                            trustedMacs = trustedMacs,
                            webcamState = webcamState,
                            chunkedTelemetry = chunkedTelemetry,
                            batteryPct = batteryStatus?.percent,
                            batteryCharging = batteryStatus?.isCharging == true,
                            storageStatus = storageStatus,
                            findMacState = findMacState,
                            notesCount = quickNotes.size,
                            onSelectMac = { repository.switchOrConnectMac(it) },
                            onPairNewMac = { showQrScanner = true },
                            onOpenTrackpad = { showTrackpadScreen = true },
                            onSendFile = { filePicker.launch(arrayOf("*/*")) },
                            onOpenQuickNotes = { showQuickNotesScreen = true },
                            onRingOrStopMac = {
                                if (findMacState.isRinging) repository.stopRingingPairedMac()
                                else repository.ringPairedMac()
                            },
                            onToggleWebcam = { triggerWebcamStartOrStop() },
                            onRefreshStorage = { repository.refreshStorageStatus() },
                            qosStatus = qosStatus
                        )
                        EcoPowerControlBentoCard(
                            policy = ecoPowerPolicy,
                            activeProfile = ecoPowerProfile,
                            onSelectProfile = { repository.v2Bridge.ecoPower.setProfile(it) }
                        )
                        if (pendingOfflineQueueCount > 0) {
                            OfflineQueueStatusBentoCard(
                                pendingCount = pendingOfflineQueueCount,
                                queuedItems = offlineQueueItems,
                                isMacConnected = connectionState.isConnected,
                                onFlushNow = { repository.flushOfflineQueueNow() }
                            )
                        }
                    },
                    phase3Content = {
                        MultiNetworkTransportCard(
                            context = context,
                            state = multiNetworkState,
                            onRefresh = { repository.refreshMultiNetwork() },
                            onStartLocalHotspot = { repository.startLocalOnlyHotspot() },
                            onStopLocalHotspot = { repository.stopLocalOnlyHotspot() },
                            onProbeStun = { repository.probeStunP2p() }
                        )
                        WifiDirectFallbackQrCard(
                            context = context,
                            credentials = wifiDirectCredentials,
                            errorMessage = wifiDirectError,
                            onStartHotspot = { repository.startWifiDirectHotspot() },
                            onStopHotspot = { repository.stopWifiDirectHotspot() }
                        )
                        pendingDialRequest?.let { dialNum ->
                            PendingMacDialConfirmationBanner(
                                phoneNumber = dialNum,
                                onConfirm = { repository.confirmPendingDial() },
                                onCancel = { repository.cancelPendingDial() }
                            )
                        }
                    }
                )

                NavSection.FILES_SYNC -> AirDropTabContent(
                    context = context,
                    connection = connectionState,
                    settings = settings,
                    discoveredMacs = discoveredMacs,
                    trustedMacs = trustedMacs,
                    jobs = transferJobs,
                    historySearchQuery = historySearchQuery,
                    onHistorySearchQueryChange = { historySearchQuery = it },
                    transferHistory = transferHistory,
                    chunkedTelemetry = chunkedTelemetry,
                    onPauseChunked = { repository.pauseChunkedTransfer(it) },
                    onResumeOrRetryChunked = { repository.resumeOrRetryChunkedTransfer(it) },
                    onDeleteHistoryRecord = { repository.deleteHistoryRecord(it) },
                    onPickFiles = { filePicker.launch(arrayOf("*/*")) },
                    onPickMedia = { mediaPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)) },
                    onPickFolder = { folderPicker.launch(null) },
                    onSendLatestPhoto = { triggerLatestPhotoOneTap() },
                    onSendClipboard = { repository.sendClipboardNow() },
                    onSendTextOrUrl = { repository.enqueueOrSendText(it) },
                    onTapConnectedNode = { showQuickShareSheet = true },
                    onConnectDiscovered = { repository.sessionManager.connectOrPairDiscoveredMac(it, userInitiated = true) },
                    onReconnectTrusted = { repository.switchOrConnectMac(it) },
                    onAcceptOffer = { repository.acceptInboundTransfer(it) },
                    onDeclineOffer = { repository.declineInboundTransfer(it) },
                    onToggleAutoAccept = { enabled -> repository.updateSettings { it.copy(autoAcceptTrustedEnabled = enabled) } },
                    onCancelJob = { repository.cancelTransfer(it) },
                    onRetryJob = { repository.retryTransfer(it) },
                    onOpenSaved = { path -> TransferCoordinator.openSavedFile(context, path) },
                    filesSyncExtras = {
                        OfflineQueueStatusBentoCard(
                            pendingCount = pendingOfflineQueueCount,
                            queuedItems = offlineQueueItems,
                            isMacConnected = connectionState.isConnected,
                            onFlushNow = { repository.flushOfflineQueueNow() }
                        )
                        Phase3ProductivityControlsCard(
                            context = context,
                            dndDirection = dndDirection,
                            onSelectDndDirection = { repository.setDndSyncDirection(it) },
                            lowBatteryThreshold = lowBatteryThreshold,
                            onSetLowBatteryThreshold = { repository.setLowBatteryThreshold(it) },
                            storageStatus = storageStatus,
                            onRefreshStorage = { repository.refreshStorageStatus() },
                            screenshotEnabled = screenshotConfig.enabled,
                            screenshotAutoCopy = screenshotConfig.autoCopyToClipboard,
                            onUpdateScreenshotConfig = { en, copy -> repository.updateScreenshotConfig(en, copy) },
                            backupStatus = scheduledBackupStatus,
                            onUpdateBackupConfig = { repository.updateScheduledBackupConfig(it) },
                            onRunBackupNow = { repository.runScheduledBackupNow() },
                            onRequestMediaPermission = {
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                    multiPermLauncher.launch(arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO))
                                }
                            }
                        )
                    }
                )

                NavSection.MIRROR_AV -> LazyColumn(
                    modifier = Modifier.fillMaxSize().testTag("tab_mirror_av_list"),
                    contentPadding = PaddingValues(16.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp)
                ) {
                    item {
                        MirrorPrivacyBlackoutBanner(
                            privacyState = privacyShieldState,
                            onToggleShield = { repository.v2Bridge.privacyShield.setShieldEnabled(it) }
                        )
                    }
                    item {
                        RestrictedSettingsHelperCard(
                            context = context,
                            accessibilityReady = mirrorAccessibilityReady,
                            permissionRefreshTick = permissionRefreshTick
                        )
                    }
                    item {
                        ZeroAdbMirrorControlCard(
                            context = context,
                            mirrorState = mirrorState,
                            accessibilityReady = mirrorAccessibilityReady,
                            pendingRequest = pendingMirrorRequest,
                            isMacConnected = connectionState.isConnected,
                            onRequestStartMirror = { requestZeroAdbMirrorConsent() },
                            onStopMirror = { repository.stopZeroAdbMirror() },
                            onDismissPendingRequest = { repository.dismissMirrorRequest() },
                            onSelectFps = { fps -> repository.updateZeroAdbMirrorConfig(fps = fps) },
                            onToggleInternalAudio = { enabled -> repository.updateZeroAdbMirrorConfig(includeAudio = enabled) }
                        )
                    }
                    if (mirrorAccessibilityWarning && !mirrorAccessibilityReady) {
                        item {
                            Surface(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .testTag("mirror_accessibility_warning_card"),
                                shape = RoundedCornerShape(16.dp),
                                color = MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.55f),
                                border = BorderStroke(1.dp, MaterialTheme.colorScheme.error.copy(alpha = 0.6f))
                            ) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(14.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    Icon(
                                        imageVector = Icons.Default.AccessibilityNew,
                                        contentDescription = stringResource(R.string.batch10_mirror_accessibility_warning_title),
                                        tint = MaterialTheme.colorScheme.error
                                    )
                                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                        Text(
                                            text = stringResource(R.string.batch10_mirror_accessibility_warning_title),
                                            style = MaterialTheme.typography.titleSmall,
                                            fontWeight = FontWeight.SemiBold,
                                            color = MaterialTheme.colorScheme.onErrorContainer
                                        )
                                        Text(
                                            text = stringResource(R.string.batch10_mirror_accessibility_warning_body),
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onErrorContainer
                                        )
                                    }
                                    FilledTonalButton(
                                        onClick = {
                                            runCatching {
                                                context.startActivity(
                                                    Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                                )
                                            }
                                        },
                                        modifier = Modifier
                                            .heightIn(min = 48.dp)
                                            .testTag("mirror_open_accessibility_settings_button")
                                    ) {
                                        Text(stringResource(R.string.batch10_open_accessibility_cta))
                                    }
                                }
                            }
                        }
                    }
                    item {
                        MacRemoteDesktopLaunchCard(
                            state = macRemoteDesktopState,
                            isMacConnected = connectionState.isConnected,
                            macName = connectionState.activeMac?.displayLabel ?: "Mac",
                            onOpenRemoteDesktop = { _, _ -> },
                            onStopRemoteDesktop = {
                                repository.v2Bridge.macRemoteDesktop.stopSession(
                                    notifyMac = true,
                                    targetDeviceId = connectionState.activeMac?.deviceId
                                )
                            }
                        )
                    }
                    val mirrorRemoteDesktopAlert = listOfNotNull(
                        macRemoteDesktopState.errorMessage?.takeIf { it.isNotBlank() },
                        macRemoteDesktopState.fallbackGuidance?.takeIf { it.isNotBlank() }
                    ).distinct().joinToString("\n")
                    if (mirrorRemoteDesktopAlert.isNotBlank()) {
                        item {
                            MacRemoteDesktopWarningCard(
                                message = mirrorRemoteDesktopAlert,
                                modifier = Modifier.testTag("mirror_remote_desktop_warning_card")
                            )
                        }
                    }
                    item {
                        MirrorAvExtensionsBentoCard(
                            isMacConnected = connectionState.isConnected,
                            onTriggerQuickAction = { repository.triggerMacQuickAction(it) },
                            extendedDisplayActive = sidecarDisplayState.active,
                            onToggleExtendedDisplay = {
                                if (sidecarDisplayState.active) {
                                    repository.v2Bridge.sidecarDisplay.stopSession(notifyMac = true)
                                } else {
                                    repository.v2Bridge.sidecarDisplay.requestStartFromAndroid()
                                }
                            },
                            onOpenSingleAppMirrorPicker = {
                                singleAppFilterQuery = ""
                                uiScope.launch {
                                    launchableApps = withContext(Dispatchers.IO) {
                                        repository.v2Bridge.singleAppMirrorLauncher.queryLaunchableApps()
                                    }
                                    showSingleAppPicker = true
                                }
                            },
                            onPickImageForOcr = {
                                ocrImagePicker.launch(
                                    PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)
                                )
                            },
                            ocrStatusBanner = ocrStatusBanner
                        )
                    }
                    item {
                        VirtualWebcamControlCard(
                            state = webcamState,
                            isMacConnected = connectionState.isConnected,
                            onStartStop = { triggerWebcamStartOrStop() },
                            onToggleFacing = { repository.toggleWebcamFacing() },
                            onSelectResolution = { repository.setWebcamResolution(it) },
                            onToggleMic = { repository.toggleWebcamMicMute() },
                            onToggleTorch = { repository.toggleWebcamTorch() }
                        )
                    }
                    item {
                        VirtualMicStandaloneCard(
                            state = webcamState,
                            isMacConnected = connectionState.isConnected,
                            onStartStopMicOnly = { triggerVirtualMicOnly() },
                            onToggleMute = { repository.toggleWebcamMicMute() }
                        )
                    }
                    item {
                        ReverseAudioControlCard(
                            state = reverseAudioState,
                            isMacConnected = connectionState.isConnected,
                            onStartStop = { repository.startOrStopReverseAudio() },
                            onVolumeChange = { repository.setReverseAudioVolume(it) },
                            onToggleMute = { repository.toggleReverseAudioMute() },
                            onSelectRoute = { repository.selectReverseAudioRoute(it) }
                        )
                    }
                }

                NavSection.INPUT_CONTROL -> LazyColumn(
                    modifier = Modifier.fillMaxSize().testTag("tab_input_control_list"),
                    contentPadding = PaddingValues(16.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp)
                ) {
                    item {
                        WirelessTrackpadLaunchCard(
                            isMacConnected = connectionState.isConnected,
                            macName = connectionState.activeMac?.displayLabel ?: "Mac",
                            onOpenTrackpad = { showTrackpadScreen = true }
                        )
                    }
                    item {
                        MacRemoteDesktopLaunchCard(
                            state = macRemoteDesktopState,
                            isMacConnected = connectionState.isConnected,
                            macName = connectionState.activeMac?.displayLabel ?: "Mac",
                            onOpenRemoteDesktop = { _, _ -> },
                            onStopRemoteDesktop = {
                                repository.v2Bridge.macRemoteDesktop.stopSession(
                                    notifyMac = true,
                                    targetDeviceId = connectionState.activeMac?.deviceId
                                )
                            }
                        )
                    }
                    val controlRemoteDesktopAlert = listOfNotNull(
                        macRemoteDesktopState.errorMessage?.takeIf { it.isNotBlank() },
                        macRemoteDesktopState.fallbackGuidance?.takeIf { it.isNotBlank() }
                    ).distinct().joinToString("\n")
                    if (controlRemoteDesktopAlert.isNotBlank()) {
                        item {
                            MacRemoteDesktopWarningCard(
                                message = controlRemoteDesktopAlert,
                                modifier = Modifier.testTag("control_remote_desktop_warning_card")
                            )
                        }
                    }
                    item {
                        InputControlExtensionsCard(
                            isMacConnected = connectionState.isConnected,
                            onTriggerMacAction = { repository.triggerMacQuickAction(it) },
                            dictationState = dictationState,
                            onToggleDictation = {
                                if (dictationState.isListening) {
                                    repository.v2Bridge.voiceDictation.stopDictation("user_stopped")
                                } else {
                                    val granted = ContextCompat.checkSelfPermission(
                                        context,
                                        Manifest.permission.RECORD_AUDIO
                                    ) == PackageManager.PERMISSION_GRANTED
                                    if (granted) {
                                        repository.v2Bridge.voiceDictation.startDictation(
                                            targetDeviceId = connectionState.activeMac?.deviceId
                                        )
                                    } else {
                                        dictationPermLauncher.launch(Manifest.permission.RECORD_AUDIO)
                                    }
                                }
                            },
                            onLaunchDocScanner = {
                                val hasCam = ContextCompat.checkSelfPermission(
                                    context,
                                    Manifest.permission.CAMERA
                                ) == PackageManager.PERMISSION_GRANTED
                                if (hasCam) {
                                    repository.v2Bridge.documentScanner.launchScannerActivity()
                                } else {
                                    docScannerPermLauncher.launch(Manifest.permission.CAMERA)
                                }
                            },
                            hasActiveMarkupDoc = activeMarkupSession != null,
                            onLaunchPdfMarkup = {
                                repository.v2Bridge.documentScanner.launchMarkupActivity()
                            },
                            arrangedEdge = universalControlState.arrangedEdge,
                            onSelectUniversalControlEdge = { edge ->
                                if (!connectionState.isConnected) {
                                    repository.flashNotice("Connect to Mac first")
                                    return@InputControlExtensionsCard
                                }
                                uiScope.launch {
                                    runCatching {
                                        val ucSessionId = repository.v2Bridge.universalControlReceiver.state.value.sessionId
                                            ?: java.util.UUID.randomUUID().toString()
                                        repository.v2Bridge.router.send(
                                            type = MessageTypes.UC_STATE,
                                            payload = UcStatePayload(
                                                sessionId = ucSessionId,
                                                active = false,
                                                focusedDeviceId = repository.v2Bridge.router.localDeviceId,
                                                arrangedEdge = edge.lowercase()
                                            ),
                                            serializer = UcStatePayload.serializer(),
                                            targetDeviceId = connectionState.activeMac?.deviceId
                                        )
                                        repository.flashNotice("Synced Universal Control edge: $edge")
                                    }
                                }
                            },
                            onOpenMacroDeck = { showMacroDeckScreen = true }
                        )
                    }
                    item {
                        ContinuityV3Card(
                            state = continuityV3State,
                            isMacConnected = connectionState.isConnected,
                            onBroadcastHandoff = { repository.broadcastHandoffFromClipboard() },
                            onResumeIncomingHandoff = { repository.resumeIncomingHandoff() },
                            onDismissIncomingHandoff = { repository.dismissIncomingHandoff() },
                            onTriggerMacAction = { repository.triggerMacQuickAction(it) },
                            onToggleOtpBridge = { repository.setOtpBridgeEnabled(it) },
                            onStartFocus = { mins, phase, label ->
                                repository.startFocusSession(minutes = mins, phase = phase, label = label)
                            },
                            onToggleFocusPause = { repository.toggleFocusTimerPause() },
                            onResetFocus = { repository.resetFocusTimer() }
                        )
                    }
                    item {
                        FindMyMacAndNotesCard(
                            findMacState = findMacState,
                            notesCount = quickNotes.size,
                            isMacConnected = connectionState.isConnected,
                            onRingMac = { repository.ringPairedMac() },
                            onStopRingMac = { repository.stopRingingPairedMac() },
                            onOpenQuickNotes = { showQuickNotesScreen = true }
                        )
                    }
                    item {
                        PinnedClipboardAndFilePasteCard(
                            context = context,
                            snippets = pinnedSnippets,
                            remoteFileHandle = remoteClipboardFile,
                            onAddSnippet = { t, body -> repository.pinClipboardSnippet(t, body) },
                            onCopySnippet = { repository.copyPinnedSnippet(it) },
                            onDeleteSnippet = { repository.unpinClipboardSnippet(it) },
                            onPasteRemoteFile = { repository.pullRemoteClipboardFile(it) }
                        )
                    }
                    item {
                        ProximityAutoLockCard(
                            state = proximityAutoLockState,
                            onUpdatePolicy = { repository.updateProximityLockPolicy(it) }
                        )
                    }
                }

                NavSection.SECURITY_HEALTH -> SettingsAndPermissionsTab(
                    context = context,
                    refreshKey = permissionRefreshTick,
                    settings = settings,
                    accessibilityReady = mirrorAccessibilityReady,
                    onUpdateSettings = { repository.updateSettings(it) },
                    onRequestRuntimePermissions = { perms -> multiPermLauncher.launch(perms) },
                    onRequestResetTrust = { showResetConfirmDialog = true },
                    onOpenWhatsNew = { repository.openWhatsNew() },
                    phase3SettingsContent = {
                        Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                            PermissionAndOemBatteryHealthCard(
                                permissionHealth = permissionHealth,
                                diagnostics = diagnosticsTelemetry,
                                onRefreshHealth = { repository.v2Bridge.diagnostics.refreshSnapshot() },
                                onRemediateItem = { item ->
                                    runCatching {
                                        context.startActivity(repository.v2Bridge.diagnostics.buildRemediationIntent(item))
                                    }
                                },
                                onExportDiagnosticBundle = {
                                    val exportedName = runCatching {
                                        repository.v2Bridge.diagnostics.exportSanitizedBundleToFile().name
                                    }.getOrNull()
                                    if (exportedName != null) {
                                        repository.flashNotice("Exported $exportedName")
                                    } else {
                                        repository.flashNotice("Failed to export diagnostic bundle")
                                    }
                                    exportedName
                                }
                            )
                            PrivacyShieldAndAuditLogCard(
                                privacyState = privacyShieldState,
                                auditEntries = securityAuditEntries,
                                activeMac = connectionState.activeMac,
                                onToggleShield = { repository.v2Bridge.privacyShield.setShieldEnabled(it) },
                                onToggleLanOnly = { repository.v2Bridge.privacyShield.setLanOnlyStrictMode(it) },
                                onToggleBiometricFiles = { repository.v2Bridge.privacyShield.setRequireBiometricForRemoteFiles(it) },
                                onAddExcludedPackage = { repository.v2Bridge.privacyShield.addExcludedPackage(it) },
                                onRemoveExcludedPackage = { repository.v2Bridge.privacyShield.removeExcludedPackage(it) },
                                onVerifyAuditChain = { cb ->
                                    uiScope.launch {
                                        val ok = repository.v2Bridge.privacyShield.verifyAuditLogIntegrity()
                                        cb(ok)
                                    }
                                },
                                onRevokeActiveSession = { deviceId ->
                                    repository.revokeTrustedMac(deviceId)
                                }
                            )
                            GitHubUpdaterSettingsCard(
                                context = context,
                                currentVersion = repository.v2Bridge.githubUpdater.currentVersion,
                                state = updaterState,
                                autoCheckEnabled = updaterAutoCheck,
                                lastCheckedEpochMs = updaterLastCheckedMs,
                                canInstallPackages = remember(permissionRefreshTick) {
                                    repository.v2Bridge.githubUpdater.canRequestPackageInstalls()
                                },
                                onToggleAutoCheck = { repository.v2Bridge.githubUpdater.setAutoCheckEnabled(it) },
                                onCheckNow = { repository.v2Bridge.githubUpdater.triggerCheck(manual = true) },
                                onOpenReleaseNotes = { previewingUpdateRelease = it },
                                onDownloadRelease = { repository.v2Bridge.githubUpdater.startDownload(it) },
                                onCancelDownload = { repository.v2Bridge.githubUpdater.cancelDownload() },
                                onSkipVersion = { repository.v2Bridge.githubUpdater.skipVersion(it) },
                                onLater = { repository.v2Bridge.githubUpdater.dismissBannerForSession() },
                                onRequestInstallPermission = {
                                    runCatching {
                                        context.startActivity(
                                            repository.v2Bridge.githubUpdater.buildUnknownSourcesSettingsIntent()
                                        )
                                    }
                                },
                                onInstallApk = { ready ->
                                    repository.v2Bridge.githubUpdater.launchApkInstaller(ready.file)
                                }
                            )
                            OfflineLicenseActivationBentoCard(context = context)
                            PerAppNotificationFilterAndDialerCard(
                                context = context,
                                apps = appFilters,
                                requireDialConfirmation = requireDialConfirmation,
                                onToggleAppAllowed = { pkg, allowed -> repository.setAppNotificationAllowed(pkg, allowed) },
                                onRefreshApps = { repository.refreshInstalledApps() },
                                onToggleRequireDialConfirmation = { repository.setRequireDialConfirmation(it) },
                                onRequestCallPermissions = {
                                    multiPermLauncher.launch(
                                        arrayOf(
                                            Manifest.permission.READ_CALL_LOG,
                                            Manifest.permission.CALL_PHONE,
                                            Manifest.permission.READ_CONTACTS
                                        )
                                    )
                                }
                            )
                            Surface(
                                modifier = Modifier.fillMaxWidth(),
                                shape = RoundedCornerShape(16.dp),
                                color = MaterialTheme.colorScheme.surfaceContainer,
                                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                            ) {
                                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                        Icon(
                                            imageVector = if (repository.integrityReport.passed) Icons.Default.Shield else Icons.Default.Warning,
                                            contentDescription = null,
                                            tint = if (repository.integrityReport.passed) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.error
                                        )
                                        Text("Mutual TLS 1.3 & Paired Macs (${trustedMacs.size})", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                                    }
                                    Text(
                                        text = "Fingerprint: ${repository.identityStore.certificateFingerprint.chunked(4).take(6).joinToString(":")}",
                                        fontFamily = FontFamily.Monospace,
                                        style = MaterialTheme.typography.labelSmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                    trustedMacs.forEach { mac ->
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.SpaceBetween
                                        ) {
                                            Column(modifier = Modifier.weight(1f)) {
                                                Text(mac.displayLabel, style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold)
                                                Text(
                                                    text = if (mac.deviceId in connectionState.connectedMacIds) "Connected · mTLS Pinned" else "Trusted · P${mac.connectionPriority}",
                                                    style = MaterialTheme.typography.labelSmall,
                                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                                )
                                            }
                                            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                                TextButton(
                                                    onClick = { editingProfileMac = mac },
                                                    modifier = Modifier.heightIn(min = 48.dp)
                                                ) { Text("Edit") }
                                                TextButton(
                                                    onClick = { repository.revokeTrustedMac(mac.deviceId) },
                                                    modifier = Modifier.heightIn(min = 48.dp)
                                                ) { Text("Revoke", color = MaterialTheme.colorScheme.error) }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                )
            }

            AnimatedVisibility(
                visible = currentTab != NavSection.OVERVIEW && !connectionState.handoffNotice.isNullOrBlank(),
                enter = fadeIn(),
                exit = fadeOut(),
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(horizontal = 16.dp, vertical = 10.dp)
            ) {
                Surface(
                    modifier = Modifier.testTag("global_handoff_notice_banner"),
                    shape = CircleShape,
                    color = MaterialTheme.colorScheme.inverseSurface,
                    shadowElevation = 4.dp
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Default.Info,
                            contentDescription = "Status notice",
                            tint = MaterialTheme.colorScheme.inverseOnSurface,
                            modifier = Modifier.size(16.dp)
                        )
                        Text(
                            text = connectionState.handoffNotice.orEmpty(),
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.inverseOnSurface
                        )
                    }
                }
            }

            ChipkaoProximityOverlay(
                state = proximityOverlayState,
                onConfirmHandoff = { repository.confirmProximityHandoff() },
                onDismiss = { repository.dismissProximityOverlay() },
                modifier = Modifier.align(Alignment.BottomCenter)
            )
        }
    }

    editingProfileMac?.let { targetMac ->
        EditHostProfileDialog(
            mac = targetMac,
            onSave = { label, host, prio ->
                repository.updateMacHostProfile(targetMac.deviceId, label, host, prio)
                editingProfileMac = null
            },
            onDismiss = { editingProfileMac = null }
        )
    }

    if (showSingleAppPicker) {
        val filteredApps = remember(launchableApps, singleAppFilterQuery) {
            val q = singleAppFilterQuery.trim()
            if (q.isEmpty()) launchableApps
            else launchableApps.filter {
                it.appName.contains(q, ignoreCase = true) ||
                    it.packageName.contains(q, ignoreCase = true)
            }
        }
        AlertDialog(
            onDismissRequest = { showSingleAppPicker = false },
            title = {
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = stringResource(R.string.batch9_single_app_picker_title),
                        style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        text = stringResource(R.string.batch9_single_app_picker_subtitle),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            },
            text = {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 360.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    OutlinedTextField(
                        value = singleAppFilterQuery,
                        onValueChange = { singleAppFilterQuery = it },
                        placeholder = { Text(stringResource(R.string.batch9_single_app_search_placeholder)) },
                        singleLine = true,
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("single_app_picker_search")
                    )
                    if (filteredApps.isEmpty()) {
                        Text(
                            text = stringResource(R.string.batch9_single_app_empty),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(vertical = 12.dp)
                        )
                    } else {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f, fill = false),
                            verticalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            items(filteredApps, key = { it.packageName }) { app ->
                                Surface(
                                    onClick = {
                                        showSingleAppPicker = false
                                        uiScope.launch {
                                            repository.v2Bridge.singleAppMirrorLauncher.launchPackageForMirror(
                                                request = SingleAppMirrorLaunchPayload(
                                                    packageName = app.packageName,
                                                    activityName = app.activityName
                                                ),
                                                requesterDeviceId = connectionState.activeMac?.deviceId.orEmpty()
                                            )
                                        }
                                        requestZeroAdbMirrorConsent()
                                    },
                                    shape = RoundedCornerShape(12.dp),
                                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .heightIn(min = 48.dp)
                                        .testTag("single_app_row_${app.packageName}")
                                ) {
                                    Column(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .padding(horizontal = 12.dp, vertical = 10.dp)
                                    ) {
                                        Text(
                                            text = app.appName,
                                            style = MaterialTheme.typography.bodyMedium,
                                            fontWeight = FontWeight.Medium,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                        Text(
                                            text = app.packageName,
                                            style = MaterialTheme.typography.labelSmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = { showSingleAppPicker = false },
                    modifier = Modifier.heightIn(min = 48.dp)
                ) {
                    Text(stringResource(R.string.batch9_close_cta))
                }
            }
        )
    }

    if (showWhatsNew) {
        WhatsNewSheet(onDismiss = { repository.dismissWhatsNew() })
    }

    previewingUpdateRelease?.let { release ->
        ReleaseNotesPreviewDialog(
            release = release,
            onDownloadAndUpdate = {
                previewingUpdateRelease = null
                repository.v2Bridge.githubUpdater.startDownload(release)
            },
            onLater = {
                previewingUpdateRelease = null
                repository.v2Bridge.githubUpdater.dismissBannerForSession()
            },
            onSkipVersion = {
                previewingUpdateRelease = null
                repository.v2Bridge.githubUpdater.skipVersion(release.tagName)
            }
        )
    }

    if (showOverviewUnknownSourcesDialog) {
        AlertDialog(
            onDismissRequest = { showOverviewUnknownSourcesDialog = false },
            title = { Text(androidx.compose.ui.res.stringResource(com.macconnect.app.R.string.updater_unknown_sources_title)) },
            text = { Text(androidx.compose.ui.res.stringResource(com.macconnect.app.R.string.updater_unknown_sources_body)) },
            confirmButton = {
                Button(
                    onClick = {
                        showOverviewUnknownSourcesDialog = false
                        runCatching {
                            context.startActivity(
                                repository.v2Bridge.githubUpdater.buildUnknownSourcesSettingsIntent()
                            )
                        }
                    },
                    modifier = Modifier.heightIn(min = 48.dp)
                ) {
                    Text(androidx.compose.ui.res.stringResource(com.macconnect.app.R.string.updater_open_settings_cta))
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { showOverviewUnknownSourcesDialog = false },
                    modifier = Modifier.heightIn(min = 48.dp)
                ) {
                    Text(androidx.compose.ui.res.stringResource(com.macconnect.app.R.string.updater_cancel_cta))
                }
            }
        )
    }

    pendingUnverifiedOverviewInstall?.let { ready ->
        AlertDialog(
            onDismissRequest = { pendingUnverifiedOverviewInstall = null },
            title = { Text(androidx.compose.ui.res.stringResource(com.macconnect.app.R.string.updater_unverified_dialog_title)) },
            text = {
                Text(
                    androidx.compose.ui.res.stringResource(
                        com.macconnect.app.R.string.updater_unverified_dialog_body,
                        ready.release.tagName,
                        ready.sha256Hex
                    )
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        pendingUnverifiedOverviewInstall = null
                        repository.v2Bridge.githubUpdater.launchApkInstaller(ready.file)
                    },
                    modifier = Modifier.heightIn(min = 48.dp)
                ) {
                    Text(androidx.compose.ui.res.stringResource(com.macconnect.app.R.string.updater_install_anyway_cta))
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { pendingUnverifiedOverviewInstall = null },
                    modifier = Modifier.heightIn(min = 48.dp)
                ) {
                    Text(androidx.compose.ui.res.stringResource(com.macconnect.app.R.string.updater_cancel_cta))
                }
            }
        )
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

    if (showQuickShareSheet) {
        QuickDropPickerSheet(
            peerName = connectionState.activeMac?.name ?: "Mac",
            onPickPhotosVideos = {
                showQuickShareSheet = false
                mediaPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
            },
            onPickFiles = {
                showQuickShareSheet = false
                filePicker.launch(arrayOf("*/*"))
            },
            onPickFolder = {
                showQuickShareSheet = false
                folderPicker.launch(null)
            },
            onSendLatestPhoto = {
                showQuickShareSheet = false
                triggerLatestPhotoOneTap()
            },
            onSendClipboard = {
                showQuickShareSheet = false
                repository.sendClipboardNow()
            },
            onDismiss = { showQuickShareSheet = false }
        )
    }

    if (showResetConfirmDialog) {
        AlertDialog(
            onDismissRequest = { showResetConfirmDialog = false },
            icon = { Icon(Icons.Default.RestartAlt, contentDescription = null, tint = MaterialTheme.colorScheme.error) },
            title = { Text("Reset & Re-Pair?") },
            text = {
                Text("This cleanly removes all saved Mac certificates, force-closes active sockets, and prepares DroidLink for fresh pairing.")
            },
            confirmButton = {
                Button(
                    onClick = {
                        showResetConfirmDialog = false
                        repository.resetAndRePairAll()
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error)
                ) {
                    Text("Reset & Re-Pair")
                }
            },
            dismissButton = {
                TextButton(onClick = { showResetConfirmDialog = false }) { Text("Cancel") }
            }
        )
    }

    pendingPrompt?.let { prompt ->
        PairingPinDialog(
            prompt = prompt,
            onAccept = { repository.answerPairingPrompt(true) },
            onDecline = { repository.answerPairingPrompt(false) }
        )
    }

    proximityAutoLockState.pendingChallenge?.let { challenge ->
        ProximityUnlockChallengeDialog(
            challenge = challenge,
            onApprove = { verified -> repository.approveProximityUnlock(verified) },
            onDeny = { reason -> repository.denyProximityUnlock(reason) }
        )
    }
}

// MARK: - 1. Continuity Hub Tab

@Composable
private fun ContinuityHubContent(
    context: Context,
    refreshKey: Int,
    connection: ConnectionUiState,
    settings: AppSettings,
    batteryPct: Int?,
    batteryCharging: Boolean,
    discoveredMacs: List<DiscoveredMacPeer>,
    trustedMacs: List<TrustedMacDevice>,
    pendingOffers: List<TransferJob>,
    recentJobs: List<TransferJob>,
    onScanQr: () -> Unit,
    onEnterCode: () -> Unit,
    onPickFiles: () -> Unit,
    onPickFolder: () -> Unit,
    onSendLatestPhoto: () -> Unit,
    onSyncClipboard: () -> Unit,
    onTapConnectedNode: () -> Unit,
    onConnectDiscovered: (DiscoveredMacPeer) -> Unit,
    onReconnectTrusted: (TrustedMacDevice) -> Unit,
    onDisconnect: () -> Unit,
    onAcceptOffer: (TransferJob) -> Unit,
    onDeclineOffer: (TransferJob) -> Unit,
    onToggleAutoAccept: (Boolean) -> Unit,
    onCancelJob: (TransferJob) -> Unit,
    onRetryJob: (TransferJob) -> Unit,
    onOpenSaved: (String) -> Unit,
    webcamState: WebcamStreamUiState,
    reverseAudioState: ReverseAudioUiState,
    proximityAutoLockState: ProximityAutoLockUiState,
    onOpenTrackpad: () -> Unit,
    onToggleWebcam: () -> Unit,
    onToggleWebcamFacing: () -> Unit,
    onSelectWebcamResolution: (WebcamResolutionPreset) -> Unit,
    onToggleWebcamMic: () -> Unit,
    onToggleWebcamTorch: () -> Unit,
    onToggleVirtualMicOnly: () -> Unit,
    onToggleReverseAudio: () -> Unit,
    onReverseAudioVolume: (Float) -> Unit,
    onReverseAudioMute: () -> Unit,
    onReverseAudioRoute: (AudioOutputRoute) -> Unit,
    onUpdateProximityLockPolicy: ((ProximityLockPolicy) -> ProximityLockPolicy) -> Unit,
    bentoHeaderContent: @Composable ColumnScope.() -> Unit = {},
    phase3Content: @Composable ColumnScope.() -> Unit = {}
) {
    val notifEnabled = remember(refreshKey) {
        NotificationManagerCompat.getEnabledListenerPackages(context).contains(context.packageName)
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        // Incoming AirDrop-Style Transfer Banner / Approval Sheet
        items(pendingOffers, key = { "offer_${it.sessionId}" }) { offerJob ->
            IncomingAirDropBannerCard(
                context = context,
                job = offerJob,
                autoAcceptEnabled = settings.autoAcceptTrustedEnabled,
                onToggleAutoAccept = onToggleAutoAccept,
                onAccept = { onAcceptOffer(offerJob) },
                onDecline = { onDeclineOffer(offerJob) }
            )
        }

        // Front-and-center Mac Connection Hero Card
        item {
            MacConnectionHeroCard(
                connection = connection,
                hasTrustedMacs = trustedMacs.isNotEmpty(),
                batteryPct = batteryPct,
                batteryCharging = batteryCharging,
                onScanQr = onScanQr,
                onEnterCode = onEnterCode,
                onReconnectPrimary = {
                    discoveredMacs.firstOrNull()?.let(onConnectDiscovered)
                        ?: trustedMacs.firstOrNull()?.let(onReconnectTrusted)
                },
                onDisconnect = onDisconnect
            )
        }

        // Phase 5: Floating Pill Banners & Scannable Bento Continuity Cards
        item {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                bentoHeaderContent()
            }
        }

        // Transient Handoff Status Notice
        item {
            AnimatedVisibility(visible = connection.handoffNotice != null) {
                connection.handoffNotice?.let { msg ->
                    Surface(
                        shape = RoundedCornerShape(12.dp),
                        color = MaterialTheme.colorScheme.primaryContainer,
                        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.35f)),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Icon(
                                Icons.Default.CheckCircle,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.size(18.dp)
                            )
                            Text(
                                msg,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onPrimaryContainer,
                                fontWeight = FontWeight.Medium
                            )
                        }
                    }
                }
            }
        }

        connection.lastStatusError?.let { err ->
            item {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = MaterialTheme.colorScheme.errorContainer,
                    border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.error.copy(alpha = 0.4f)),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = err,
                        modifier = Modifier.padding(14.dp),
                        color = MaterialTheme.colorScheme.onErrorContainer,
                        style = MaterialTheme.typography.bodySmall
                    )
                }
            }
        }

        // Nearby AirDrop Radar with circular Mac/peer nodes
        item {
            AirDropRadarCard(
                connection = connection,
                discoveredMacs = discoveredMacs,
                trustedMacs = trustedMacs,
                onTapConnectedNode = onTapConnectedNode,
                onConnectDiscovered = onConnectDiscovered,
                onReconnectTrusted = onReconnectTrusted,
                onScanQr = onScanQr
            )
        }

        // 4 Classic Continuity Quick Actions (2x2 Grid)
        item {
            Text(
                "Continuity Actions",
                style = MaterialTheme.typography.titleSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }

        item {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    ContinuityActionTile(
                        modifier = Modifier.weight(1f),
                        title = "Send Files",
                        subtitle = "Photos, videos & docs",
                        icon = Icons.Default.UploadFile,
                        accent = MaterialTheme.colorScheme.primary,
                        onClick = onPickFiles
                    )
                    ContinuityActionTile(
                        modifier = Modifier.weight(1f),
                        title = "Sync Clipboard",
                        subtitle = "1-tap E2EE push",
                        icon = Icons.Default.ContentPasteGo,
                        accent = MaterialTheme.colorScheme.secondary,
                        onClick = onSyncClipboard
                    )
                }
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    ContinuityActionTile(
                        modifier = Modifier.weight(1f),
                        title = "Latest Photo",
                        subtitle = "Send newest capture",
                        icon = Icons.Default.PhotoLibrary,
                        accent = MaterialTheme.colorScheme.primary,
                        onClick = onSendLatestPhoto
                    )
                    ContinuityActionTile(
                        modifier = Modifier.weight(1f),
                        title = if (connection.isConnected) "Send Folder" else "Scan Mac QR",
                        subtitle = if (connection.isConnected) "Stream entire folder" else "Sub-second camera lock",
                        icon = if (connection.isConnected) Icons.Default.CreateNewFolder else Icons.Default.QrCodeScanner,
                        accent = MaterialTheme.colorScheme.primary,
                        onClick = if (connection.isConnected) onPickFolder else onScanQr
                    )
                }
            }
        }

        item {
            WirelessTrackpadLaunchCard(
                isMacConnected = connection.isConnected,
                macName = connection.activeMac?.displayLabel ?: "Mac",
                onOpenTrackpad = onOpenTrackpad
            )
        }

        item {
            ReverseAudioControlCard(
                state = reverseAudioState,
                isMacConnected = connection.isConnected,
                onStartStop = onToggleReverseAudio,
                onVolumeChange = onReverseAudioVolume,
                onToggleMute = onReverseAudioMute,
                onSelectRoute = onReverseAudioRoute
            )
        }

        item {
            VirtualMicStandaloneCard(
                state = webcamState,
                isMacConnected = connection.isConnected,
                onStartStopMicOnly = onToggleVirtualMicOnly,
                onToggleMute = onToggleWebcamMic
            )
        }

        item {
            VirtualWebcamControlCard(
                state = webcamState,
                isMacConnected = connection.isConnected,
                onStartStop = onToggleWebcam,
                onToggleFacing = onToggleWebcamFacing,
                onSelectResolution = onSelectWebcamResolution,
                onToggleMic = onToggleWebcamMic,
                onToggleTorch = onToggleWebcamTorch
            )
        }

        item {
            ProximityAutoLockCard(
                state = proximityAutoLockState,
                onUpdatePolicy = onUpdateProximityLockPolicy
            )
        }

        item {
            Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                phase3Content()
            }
        }

        if (!notifEnabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            item {
                RestrictedSettingsHelperCard(context)
            }
        }

        if (recentJobs.isNotEmpty()) {
            item {
                Text(
                    "Recent Transfers",
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            items(recentJobs, key = { "hub_${it.sessionId}" }) { job ->
                TransferJobCard(
                    context = context,
                    job = job,
                    onAccept = { onAcceptOffer(job) },
                    onDecline = { onDeclineOffer(job) },
                    onCancel = { onCancelJob(job) },
                    onRetry = { onRetryJob(job) },
                    onOpen = onOpenSaved
                )
            }
        }
    }
}

// MARK: - Classic Apple Continuity Hero Card

@Composable
private fun MacConnectionHeroCard(
    connection: ConnectionUiState,
    hasTrustedMacs: Boolean,
    batteryPct: Int?,
    batteryCharging: Boolean,
    onScanQr: () -> Unit,
    onEnterCode: () -> Unit,
    onReconnectPrimary: () -> Unit,
    onDisconnect: () -> Unit
) {
    val statusDotColor by animateColorAsState(
        targetValue = when {
            connection.isConnected -> MaterialTheme.colorScheme.secondary
            connection.trustResetRequired -> MaterialTheme.colorScheme.error
            connection.lifecycleState == ConnectionLifecycleState.HANDSHAKING ||
                    connection.lifecycleState == ConnectionLifecycleState.PROBING -> MaterialTheme.colorScheme.primary
            else -> MaterialTheme.colorScheme.tertiary
        },
        animationSpec = spring(stiffness = Spring.StiffnessMediumLow),
        label = "statusDot"
    )

    val statusText = when {
        connection.isConnected -> "Connected via ${connection.transportLabel}"
        connection.trustResetRequired -> "Trust Reset — Re-pair required"
        connection.lifecycleState == ConnectionLifecycleState.HANDSHAKING -> "Connecting…"
        connection.lifecycleState == ConnectionLifecycleState.PROBING || hasTrustedMacs -> "Reconnecting…"
        else -> "Searching nearby…"
    }

    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(20.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(
            width = 0.5.dp,
            color = if (connection.isConnected) {
                MaterialTheme.colorScheme.secondary.copy(alpha = 0.45f)
            } else {
                MaterialTheme.colorScheme.outline
            }
        )
    ) {
        Column(
            modifier = Modifier.padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Surface(
                    shape = CircleShape,
                    color = statusDotColor.copy(alpha = 0.14f)
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .size(7.dp)
                                .clip(CircleShape)
                                .background(statusDotColor)
                        )
                        AnimatedContent(targetState = statusText, label = "heroStatus") { label ->
                            Text(
                                text = label,
                                style = MaterialTheme.typography.labelMedium,
                                color = statusDotColor,
                                fontWeight = FontWeight.SemiBold
                            )
                        }
                    }
                }

                Spacer(Modifier.weight(1f))

                connection.rttLatencyMs?.let { rtt ->
                    Text(
                        "$rtt ms",
                        style = MaterialTheme.typography.labelMedium,
                        fontFamily = FontFamily.Monospace,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                Surface(
                    modifier = Modifier.size(52.dp),
                    shape = RoundedCornerShape(14.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                    border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Box(contentAlignment = Alignment.Center) {
                        Icon(
                            imageVector = Icons.Default.LaptopMac,
                            contentDescription = null,
                            tint = if (connection.isConnected) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(26.dp)
                        )
                    }
                }

                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = connection.activeMac?.name ?: "Mac Continuity",
                        style = MaterialTheme.typography.headlineSmall,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    Text(
                        text = if (connection.isConnected) {
                            buildString {
                                append("Pinned TLS 1.3 · X25519 E2EE")
                                batteryPct?.let { append(" · Phone $it%${if (batteryCharging) " ⚡" else ""}") }
                            }
                        } else if (hasTrustedMacs) {
                            "Auto-probing Bonjour, UDP beacon & last Mac IP…"
                        } else {
                            "Tap a nearby Mac below, scan QR, or enter 6-digit code."
                        },
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                if (connection.isConnected) {
                    OutlinedButton(
                        onClick = onDisconnect,
                        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
                    ) {
                        Text("Disconnect")
                    }
                } else {
                    Button(onClick = onScanQr) {
                        Icon(Icons.Default.QrCodeScanner, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("Scan QR")
                    }
                    OutlinedButton(
                        onClick = onEnterCode,
                        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
                    ) {
                        Icon(Icons.Default.Pin, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("6-Digit Code")
                    }
                    if (hasTrustedMacs) {
                        TextButton(onClick = onReconnectPrimary) {
                            Text("Reconnect")
                        }
                    }
                }
            }
        }
    }
}

// MARK: - AirDrop Nearby Device Radar & Circular Device Nodes

private data class MacRadarNode(
    val id: String,
    val name: String,
    val transportRing: String,
    val isConnected: Boolean,
    val isTrusted: Boolean,
    val discovered: DiscoveredMacPeer?,
    val trusted: TrustedMacDevice?
)

@Composable
private fun AirDropRadarCard(
    connection: ConnectionUiState,
    discoveredMacs: List<DiscoveredMacPeer>,
    trustedMacs: List<TrustedMacDevice>,
    onTapConnectedNode: () -> Unit,
    onConnectDiscovered: (DiscoveredMacPeer) -> Unit,
    onReconnectTrusted: (TrustedMacDevice) -> Unit,
    onScanQr: () -> Unit
) {
    val nodes = remember(connection, discoveredMacs, trustedMacs) {
        val list = mutableListOf<MacRadarNode>()
        val seen = HashSet<String>()
        if (connection.isConnected && connection.activeMac != null) {
            val active = connection.activeMac
            seen.add(active.deviceId)
            list.add(
                MacRadarNode(
                    id = active.deviceId,
                    name = active.name,
                    transportRing = connection.transportLabel,
                    isConnected = true,
                    isTrusted = true,
                    discovered = null,
                    trusted = active
                )
            )
        }
        for (peer in discoveredMacs) {
            if (!seen.add(peer.deviceId)) continue
            val trusted = trustedMacs.firstOrNull { it.deviceId == peer.deviceId }
            list.add(
                MacRadarNode(
                    id = peer.deviceId,
                    name = peer.name,
                    transportRing = peer.transportHint,
                    isConnected = false,
                    isTrusted = trusted != null,
                    discovered = peer,
                    trusted = trusted
                )
            )
        }
        for (mac in trustedMacs) {
            if (!seen.add(mac.deviceId)) continue
            list.add(
                MacRadarNode(
                    id = mac.deviceId,
                    name = mac.name,
                    transportRing = "Standby",
                    isConnected = false,
                    isTrusted = true,
                    discovered = null,
                    trusted = mac
                )
            )
        }
        list
    }

    val ringOutline = MaterialTheme.colorScheme.outline

    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    Icons.Default.WifiTethering,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(8.dp))
                Text("AirDrop Nearby Radar", style = MaterialTheme.typography.titleSmall)
                Spacer(Modifier.weight(1f))
                Text(
                    if (nodes.isEmpty()) "Scanning…" else "Tap device to drop",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(132.dp),
                contentAlignment = Alignment.Center
            ) {
                Canvas(modifier = Modifier.fillMaxSize()) {
                    val radii = listOf(42.dp.toPx(), 78.dp.toPx(), 116.dp.toPx())
                    radii.forEach { r ->
                        drawCircle(
                            color = ringOutline.copy(alpha = 0.55f),
                            radius = r,
                            center = center,
                            style = Stroke(width = 0.8.dp.toPx())
                        )
                    }
                }

                if (nodes.isEmpty()) {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Text(
                            "Searching local Wi-Fi & Hotspot…",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        FilledTonalButton(onClick = onScanQr) {
                            Text("Pair via QR Code")
                        }
                    }
                } else {
                    Row(
                        modifier = Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(22.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        nodes.forEach { node ->
                            val ringColor = when {
                                node.isConnected -> MaterialTheme.colorScheme.secondary
                                node.isTrusted -> MaterialTheme.colorScheme.primary
                                else -> MaterialTheme.colorScheme.tertiary
                            }
                            Column(
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(5.dp),
                                modifier = Modifier
                                    .clip(RoundedCornerShape(14.dp))
                                    .clickable {
                                        when {
                                            node.isConnected -> onTapConnectedNode()
                                            node.discovered != null -> onConnectDiscovered(node.discovered)
                                            node.trusted != null -> onReconnectTrusted(node.trusted)
                                        }
                                    }
                                    .padding(horizontal = 8.dp, vertical = 4.dp)
                            ) {
                                Surface(
                                    modifier = Modifier.size(62.dp),
                                    shape = CircleShape,
                                    color = ringColor.copy(alpha = 0.13f),
                                    border = BorderStroke(if (node.isConnected) 2.dp else 1.2.dp, ringColor)
                                ) {
                                    Box(contentAlignment = Alignment.Center) {
                                        Icon(
                                            Icons.Default.LaptopMac,
                                            contentDescription = node.name,
                                            tint = ringColor,
                                            modifier = Modifier.size(26.dp)
                                        )
                                    }
                                }
                                Text(
                                    text = node.name,
                                    style = MaterialTheme.typography.labelMedium,
                                    fontWeight = FontWeight.SemiBold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Surface(
                                    shape = CircleShape,
                                    color = ringColor.copy(alpha = 0.14f)
                                ) {
                                    Text(
                                        text = if (!node.isTrusted && node.discovered != null) "1-Tap Pair" else node.transportRing,
                                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
                                        style = MaterialTheme.typography.labelSmall,
                                        color = ringColor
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

// MARK: - Incoming AirDrop Approval Banner & Thumbnail Helper

@Composable
private fun IncomingAirDropBannerCard(
    context: Context,
    job: TransferJob,
    autoAcceptEnabled: Boolean,
    onToggleAutoAccept: (Boolean) -> Unit,
    onAccept: () -> Unit,
    onDecline: () -> Unit
) {
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.5f))
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                TransferThumbnailBox(job = job, sizeDp = 48)
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        "AirDrop from ${job.peerName}",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.primary,
                        fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        job.summaryTitle,
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    Text(
                        "${job.fileNames.size} ${if (job.fileNames.size == 1) "item" else "items"} · ${Formatter.formatFileSize(context, job.totalBytes)}",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(
                    "Auto-Accept from Trusted Devices",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f)
                )
                Switch(checked = autoAcceptEnabled, onCheckedChange = onToggleAutoAccept)
            }

            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
                OutlinedButton(
                    onClick = onDecline,
                    modifier = Modifier.weight(1f),
                    border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Text("Decline")
                }
                Button(
                    onClick = onAccept,
                    modifier = Modifier.weight(1f)
                ) {
                    Text("Accept")
                }
            }
        }
    }
}

@Composable
private fun TransferThumbnailBox(job: TransferJob, sizeDp: Int = 42) {
    val decodedBitmap = remember(job.previewBase64List.firstOrNull()) {
        job.previewBase64List.firstOrNull()?.let { b64 ->
            try {
                val bytes = Base64.decode(b64, Base64.DEFAULT)
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
            } catch (_: Exception) {
                null
            }
        }
    }

    val icon = remember(job.containsFolders, job.mimeTypes) {
        val mime = job.mimeTypes.firstOrNull().orEmpty().lowercase()
        when {
            job.containsFolders -> Icons.Default.Folder
            mime.startsWith("image/") -> Icons.Default.Image
            mime.startsWith("video/") -> Icons.Default.Videocam
            else -> Icons.Default.Description
        }
    }

    Surface(
        modifier = Modifier.size(sizeDp.dp),
        shape = RoundedCornerShape(11.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
    ) {
        if (decodedBitmap != null) {
            Image(
                bitmap = decodedBitmap,
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize()
            )
        } else {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size((sizeDp * 0.5f).dp)
                )
            }
        }
    }
}

@Composable
private fun ContinuityActionTile(
    modifier: Modifier = Modifier,
    title: String,
    subtitle: String,
    icon: ImageVector,
    accent: Color,
    onClick: () -> Unit
) {
    Surface(
        onClick = onClick,
        modifier = modifier,
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(
            modifier = Modifier.padding(15.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Surface(
                modifier = Modifier.size(36.dp),
                shape = RoundedCornerShape(10.dp),
                color = accent.copy(alpha = 0.13f)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(icon, contentDescription = null, tint = accent, modifier = Modifier.size(19.dp))
                }
            }
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, style = MaterialTheme.typography.titleSmall)
                Text(
                    subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

// MARK: - 2. AirDrop Sharing Tab

@Composable
private fun AirDropTabContent(
    context: Context,
    connection: ConnectionUiState,
    settings: AppSettings,
    discoveredMacs: List<DiscoveredMacPeer>,
    trustedMacs: List<TrustedMacDevice>,
    jobs: List<TransferJob>,
    historySearchQuery: String,
    onHistorySearchQueryChange: (String) -> Unit,
    transferHistory: List<TransferRecordEntity>,
    chunkedTelemetry: Map<String, TransferTelemetry>,
    onPauseChunked: (String) -> Unit,
    onResumeOrRetryChunked: (String) -> Unit,
    onDeleteHistoryRecord: (String) -> Unit,
    onPickFiles: () -> Unit,
    onPickMedia: () -> Unit,
    onPickFolder: () -> Unit,
    onSendLatestPhoto: () -> Unit,
    onSendClipboard: () -> Unit,
    onSendTextOrUrl: (String) -> Unit,
    onTapConnectedNode: () -> Unit,
    onConnectDiscovered: (DiscoveredMacPeer) -> Unit,
    onReconnectTrusted: (TrustedMacDevice) -> Unit,
    onAcceptOffer: (TransferJob) -> Unit,
    onDeclineOffer: (TransferJob) -> Unit,
    onToggleAutoAccept: (Boolean) -> Unit,
    onCancelJob: (TransferJob) -> Unit,
    onRetryJob: (TransferJob) -> Unit,
    onOpenSaved: (String) -> Unit,
    filesSyncExtras: @Composable ColumnScope.() -> Unit = {}
) {
    var sharedInput by remember { mutableStateOf("") }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        if (!connection.isConnected) {
            item {
                Surface(
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("files_disconnected_offline_banner"),
                    shape = RoundedCornerShape(16.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                    border = BorderStroke(1.dp, ContinuityTokens.AmberWarn.copy(alpha = 0.65f))
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Default.CloudOff,
                            contentDescription = stringResource(R.string.batch10_files_offline_banner_title),
                            tint = ContinuityTokens.AmberWarn
                        )
                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                text = stringResource(R.string.batch10_files_offline_banner_title),
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold
                            )
                            Text(
                                text = stringResource(R.string.batch10_files_offline_banner_body),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                }
            }
        }
        item {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                filesSyncExtras()
            }
        }
        item {
            AirDropRadarCard(
                connection = connection,
                discoveredMacs = discoveredMacs,
                trustedMacs = trustedMacs,
                onTapConnectedNode = onTapConnectedNode,
                onConnectDiscovered = onConnectDiscovered,
                onReconnectTrusted = onReconnectTrusted,
                onScanQr = {}
            )
        }

        // Rich Multi-Item, Media, Folder & 1-Tap Handoff Controls
        item {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(18.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
            ) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text("AirDrop Media, Files & Folders", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "4-lane parallel TLS 1.3 streaming with SHA-256 verification and byte-offset resume. Received items save to Downloads/DroidLink.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )

                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        Button(onClick = onPickMedia, modifier = Modifier.weight(1f)) {
                            Icon(Icons.Default.Image, contentDescription = null, modifier = Modifier.size(17.dp))
                            Spacer(Modifier.width(6.dp))
                            Text("Photos")
                        }
                        FilledTonalButton(onClick = onPickFiles, modifier = Modifier.weight(1f)) {
                            Icon(Icons.Default.AttachFile, contentDescription = null, modifier = Modifier.size(17.dp))
                            Spacer(Modifier.width(4.dp))
                            Text("Files")
                        }
                        FilledTonalButton(onClick = onPickFolder, modifier = Modifier.weight(1f)) {
                            Icon(Icons.Default.Folder, contentDescription = null, modifier = Modifier.size(17.dp))
                            Spacer(Modifier.width(4.dp))
                            Text("Folder")
                        }
                    }

                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        OutlinedButton(
                            onClick = onSendLatestPhoto,
                            modifier = Modifier.weight(1f),
                            border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
                        ) {
                            Text("Latest Photo")
                        }
                        OutlinedButton(
                            onClick = onSendClipboard,
                            modifier = Modifier.weight(1f),
                            border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
                        ) {
                            Text("Send Clipboard")
                        }
                    }
                }
            }
        }

        // Raw Text & Web Link Handoff
        item {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(18.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
            ) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("Web Link & Text Snippet Handoff", style = MaterialTheme.typography.titleSmall)
                    OutlinedTextField(
                        value = sharedInput,
                        onValueChange = { sharedInput = it },
                        placeholder = { Text("https://… or raw text snippet for Mac") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            "Auto-Accept from Trusted Macs",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.weight(1f)
                        )
                        Switch(
                            checked = settings.autoAcceptTrustedEnabled,
                            onCheckedChange = onToggleAutoAccept
                        )
                        Spacer(Modifier.width(12.dp))
                        Button(
                            onClick = {
                                onSendTextOrUrl(sharedInput)
                                sharedInput = ""
                            },
                            enabled = sharedInput.isNotBlank()
                        ) {
                            Text("Send")
                        }
                    }
                }
            }
        }

        item {
            Text(
                "Transfer Activity",
                style = MaterialTheme.typography.titleSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }

        if (jobs.isEmpty()) {
            item {
                Text(
                    "No transfers yet. Tap a Mac node above or share from any Android app via “Send via DroidLink”.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        } else {
            items(jobs, key = { it.sessionId }) { job ->
                TransferJobCard(
                    context = context,
                    job = job,
                    onAccept = { onAcceptOffer(job) },
                    onDecline = { onDeclineOffer(job) },
                    onCancel = { onCancelJob(job) },
                    onRetry = { onRetryJob(job) },
                    onOpen = onOpenSaved
                )
            }
        }

        item {
            SearchableTransferHistorySection(
                context = context,
                searchQuery = historySearchQuery,
                onSearchQueryChange = onHistorySearchQueryChange,
                records = transferHistory,
                telemetryMap = chunkedTelemetry,
                onPause = onPauseChunked,
                onResumeOrRetry = onResumeOrRetryChunked,
                onOpenInFolder = onOpenSaved,
                onDeleteRecord = onDeleteHistoryRecord
            )
        }
    }
}

@Composable
private fun TransferJobCard(
    context: Context,
    job: TransferJob,
    onAccept: () -> Unit,
    onDecline: () -> Unit,
    onCancel: () -> Unit,
    onRetry: () -> Unit,
    onOpen: (String) -> Unit
) {
    val animatedProgress by animateFloatAsState(
        targetValue = job.progressFraction,
        animationSpec = spring(stiffness = Spring.StiffnessLow),
        label = "xferProgress"
    )

    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                TransferThumbnailBox(job = job, sizeDp = 40)

                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = if (job.isOutbound) "Sending to ${job.peerName}" else "From ${job.peerName}",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Text(
                        text = job.fileNames.joinToString(", "),
                        style = MaterialTheme.typography.titleSmall,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }

                if (job.state == TransferJob.State.TRANSFERRING) {
                    CircularProgressIndicator(
                        progress = { animatedProgress },
                        modifier = Modifier.size(24.dp),
                        strokeWidth = 2.5.dp
                    )
                }

                Text(
                    Formatter.formatFileSize(context, job.totalBytes),
                    style = MaterialTheme.typography.labelMedium,
                    fontFamily = FontFamily.Monospace,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            when (job.state) {
                TransferJob.State.AWAITING_ACCEPTANCE -> {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        OutlinedButton(onClick = onDecline, modifier = Modifier.weight(1f)) { Text("Decline") }
                        Button(onClick = onAccept, modifier = Modifier.weight(1f)) { Text("Accept") }
                    }
                }

                TransferJob.State.WAITING, TransferJob.State.TRANSFERRING -> {
                    LinearProgressIndicator(
                        progress = { animatedProgress },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(5.dp)
                            .clip(CircleShape)
                    )
                    val speedLine = buildString {
                        append("${Formatter.formatFileSize(context, job.transferredBytes)} / ${Formatter.formatFileSize(context, job.totalBytes)}")
                        if (job.bytesPerSecond > 0L) {
                            val mbPerSec = job.bytesPerSecond.toDouble() / (1024.0 * 1024.0)
                            if (mbPerSec >= 1.0) {
                                append(" · %.1f MB/s".format(mbPerSec))
                            } else {
                                append(" · ${Formatter.formatFileSize(context, job.bytesPerSecond)}/s")
                            }
                        }
                        job.etaSeconds?.let { eta ->
                            if (eta > 0L) append(" · ${eta}s left")
                        }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            speedLine,
                            style = MaterialTheme.typography.labelMedium,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.weight(1f)
                        )
                        TextButton(onClick = onCancel) { Text("Cancel") }
                    }
                }

                TransferJob.State.COMPLETED -> {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            if (job.isOutbound) "✓ Delivered (SHA-256 Verified)" else "✓ Saved to Downloads/DroidLink",
                            color = MaterialTheme.colorScheme.secondary,
                            style = MaterialTheme.typography.labelMedium,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.weight(1f)
                        )
                        if (!job.isOutbound && job.savedPaths.isNotEmpty()) {
                            FilledTonalButton(
                                onClick = { onOpen(job.savedPaths.first()) },
                                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp)
                            ) {
                                Icon(Icons.AutoMirrored.Filled.OpenInNew, contentDescription = null, modifier = Modifier.size(15.dp))
                                Spacer(Modifier.width(5.dp))
                                Text("Open")
                            }
                        }
                    }
                }

                TransferJob.State.CANCELLED -> {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            "Cancelled",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.weight(1f)
                        )
                        if (job.canRetry) {
                            TextButton(onClick = onRetry) { Text("Retry") }
                        }
                    }
                }

                TransferJob.State.FAILED -> {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            job.errorReason ?: "Transfer interrupted",
                            color = MaterialTheme.colorScheme.error,
                            style = MaterialTheme.typography.labelMedium,
                            modifier = Modifier.weight(1f)
                        )
                        if (job.canRetry) {
                            TextButton(onClick = onRetry) { Text("Retry") }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Quick-Drop Action Sheet (when tapping a connected Mac node in AirDrop Radar)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun QuickDropPickerSheet(
    peerName: String,
    onPickPhotosVideos: () -> Unit,
    onPickFiles: () -> Unit,
    onPickFolder: () -> Unit,
    onSendLatestPhoto: () -> Unit,
    onSendClipboard: () -> Unit,
    onDismiss: () -> Unit
) {
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = MaterialTheme.colorScheme.surfaceContainer
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Text("AirDrop to $peerName", style = MaterialTheme.typography.titleLarge)
            Text(
                "Choose items to stream immediately over encrypted TLS 1.3",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )

            QuickSheetOptionRow(Icons.Default.Image, "Photos & Videos", "Multi-select gallery media", onPickPhotosVideos)
            QuickSheetOptionRow(Icons.Default.AttachFile, "Files & Documents", "Any file type with SHA-256 check", onPickFiles)
            QuickSheetOptionRow(Icons.Default.CreateNewFolder, "Entire Folder", "Preserves nested folder hierarchy", onPickFolder)
            QuickSheetOptionRow(Icons.Default.PhotoLibrary, "Send Latest Photo / Screenshot", "Instant 1-tap handoff", onSendLatestPhoto)
            QuickSheetOptionRow(Icons.Default.ContentPasteGo, "Send Current Clipboard", "Encrypted X25519 push", onSendClipboard)

            Spacer(Modifier.height(14.dp))
        }
    }
}

@Composable
private fun QuickSheetOptionRow(icon: ImageVector, title: String, subtitle: String, onClick: () -> Unit) {
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline),
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier.padding(14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Icon(icon, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
            Column(modifier = Modifier.weight(1f)) {
                Text(title, style = MaterialTheme.typography.titleSmall)
                Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

// MARK: - 3. Settings & Permissions Tab

@Composable
private fun SettingsAndPermissionsTab(
    context: Context,
    refreshKey: Int,
    settings: AppSettings,
    accessibilityReady: Boolean,
    onUpdateSettings: ((AppSettings) -> AppSettings) -> Unit,
    onRequestRuntimePermissions: (Array<String>) -> Unit,
    onRequestResetTrust: () -> Unit,
    onOpenWhatsNew: () -> Unit,
    phase3SettingsContent: @Composable () -> Unit = {}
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
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        item {
            Text("Appearance", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }

        item {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState())
                        .padding(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    listOf(
                        ThemePreference.OBSIDIAN_DARK to "Obsidian Dark",
                        ThemePreference.LIGHT to "Alabaster Light",
                        ThemePreference.PURE_AMOLED to "Pure AMOLED",
                        ThemePreference.SYSTEM_ADAPTIVE to "System Auto"
                    ).forEach { (pref, label) ->
                        FilterChip(
                            selected = settings.themePreference == pref,
                            onClick = { onUpdateSettings { it.copy(themePreference = pref) } },
                            label = { Text(label) },
                            modifier = Modifier
                                .heightIn(min = 48.dp)
                                .testTag("theme_pref_${pref.name.lowercase()}")
                        )
                    }
                }
            }
        }

        item {
            Text("AirDrop & Continuity", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }

        item {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
            ) {
                Column(modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp)) {
                    SettingSwitchRow("Auto-Reconnect Trusted Macs (mDNS + Cached IP)", settings.autoReconnectEnabled) { v ->
                        onUpdateSettings { it.copy(autoReconnectEnabled = v) }
                    }
                    SettingSwitchRow("Auto-Accept Incoming Files from Trusted Macs", settings.autoAcceptTrustedEnabled) { v ->
                        onUpdateSettings { it.copy(autoAcceptTrustedEnabled = v) }
                    }
                    SettingSwitchRow("Auto-Open Shared Web Links & Files", settings.autoOpenReceivedEnabled) { v ->
                        onUpdateSettings { it.copy(autoOpenReceivedEnabled = v) }
                    }
                    SettingSwitchRow("Passive Background Standby Service", settings.backgroundListenerEnabled) { v ->
                        onUpdateSettings { it.copy(backgroundListenerEnabled = v) }
                    }
                    SettingSwitchRow("Wi-Fi Direct Routerless Fallback", settings.wifiDirectFallbackEnabled) { v ->
                        onUpdateSettings { it.copy(wifiDirectFallbackEnabled = v) }
                    }
                    SettingSwitchRow("Universal E2EE Clipboard Sync", settings.clipboardSyncEnabled) { v ->
                        onUpdateSettings { it.copy(clipboardSyncEnabled = v) }
                    }
                    SettingSwitchRow("Include PNG Images in Clipboard", settings.clipboardImageSyncEnabled) { v ->
                        onUpdateSettings { it.copy(clipboardImageSyncEnabled = v) }
                    }
                    SettingSwitchRow("Mirror Android Notifications to Mac", settings.notificationSyncEnabled) { v ->
                        onUpdateSettings { it.copy(notificationSyncEnabled = v) }
                    }
                    SettingSwitchRow("Battery & Thermal Sync", settings.batterySyncEnabled) { v ->
                        onUpdateSettings { it.copy(batterySyncEnabled = v) }
                    }
                    SettingSwitchRow("Call & SMS Continuity", settings.callSyncEnabled && settings.smsSyncEnabled) { v ->
                        onUpdateSettings { it.copy(callSyncEnabled = v, smsSyncEnabled = v) }
                    }
                }
            }
        }

        item {
            phase3SettingsContent()
        }

        // Reset & Re-Pair Card
        item {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text("Reset & Re-Pair", style = MaterialTheme.typography.titleSmall)
                        Text(
                            "Wipes all pinned certificates and force-closes stale sockets cleanly.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    OutlinedButton(
                        onClick = onRequestResetTrust,
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.error.copy(alpha = 0.5f))
                    ) {
                        Text("Reset")
                    }
                }
            }
        }

        item {
            Text("System Permissions", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }

        if (!notifListenerEnabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            item { RestrictedSettingsHelperCard(context) }
        }

        item {
            PermissionRowCard(
                title = "Notification Mirroring & Inline Replies",
                subtitle = if (notifListenerEnabled) "Enabled" else "Required for Mac notification center sync",
                granted = notifListenerEnabled,
                onGrant = {
                    context.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }
            )
        }

        item {
            PermissionRowCard(
                title = stringResource(R.string.batch10_accessibility_perm_title),
                subtitle = if (accessibilityReady) {
                    stringResource(R.string.batch10_accessibility_perm_enabled)
                } else {
                    stringResource(R.string.batch10_accessibility_perm_disabled)
                },
                granted = accessibilityReady,
                onGrant = {
                    runCatching {
                        context.startActivity(
                            Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                    }
                },
                modifier = Modifier.testTag("settings_accessibility_permission_row")
            )
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            item {
                PermissionRowCard(
                    title = "Live Transfer Progress Notification",
                    subtitle = if (postNotifGranted) "Granted" else "Shows MB/s & ETA during active transfers",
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
                subtitle = if (smsGranted) "Granted" else "Relays SMS messages over pinned TLS 1.3",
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

        item {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            text = stringResource(R.string.whats_new_title, WhatsNewVersionStore.CURRENT_VERSION),
                            style = MaterialTheme.typography.titleSmall
                        )
                        Text(
                            text = stringResource(R.string.whats_new_card_summary),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    FilledTonalButton(
                        onClick = onOpenWhatsNew,
                        modifier = Modifier.heightIn(min = 48.dp)
                    ) {
                        Text(stringResource(R.string.whats_new_open_cta))
                    }
                }
            }
        }

        item {
            LicenseAndCreditsCard()
        }

        item {
            Text(
                "DroidLink v${BuildConfig.VERSION_NAME} (Build ${BuildConfig.VERSION_CODE}) · Zero Cloud · Local Pinned TLS 1.3",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = 4.dp, bottom = 12.dp)
            )
        }
    }
}

@Composable
private fun PermissionRowCard(
    title: String,
    subtitle: String,
    granted: Boolean,
    onGrant: () -> Unit,
    modifier: Modifier = Modifier
) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(14.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(
                imageVector = if (granted) Icons.Default.CheckCircle else Icons.Default.PrivacyTip,
                contentDescription = null,
                tint = if (granted) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.primary
            )
            Spacer(Modifier.width(12.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(title, style = MaterialTheme.typography.titleSmall)
                Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (!granted) {
                FilledTonalButton(
                    onClick = onGrant,
                    modifier = Modifier.heightIn(min = 48.dp)
                ) { Text("Enable") }
            }
        }
    }
}

@Composable
private fun MacRemoteDesktopWarningCard(
    message: String,
    modifier: Modifier = Modifier
) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.errorContainer.copy(alpha = 0.55f),
        border = BorderStroke(1.dp, ContinuityTokens.AmberWarn.copy(alpha = 0.7f))
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(14.dp),
            verticalAlignment = Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Icon(
                imageVector = Icons.Default.Warning,
                contentDescription = stringResource(R.string.batch10_remote_desktop_warning_title),
                tint = ContinuityTokens.AmberWarn,
                modifier = Modifier.padding(top = 2.dp)
            )
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(
                    text = stringResource(R.string.batch10_remote_desktop_warning_title),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onErrorContainer
                )
                Text(
                    text = message,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onErrorContainer
                )
            }
        }
    }
}

@Composable
private fun SettingSwitchRow(label: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(label, modifier = Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}

// MARK: - 4. Devices & Cryptographic Trust Tab

@Composable
private fun SecurityAndDevicesTab(
    integrity: IntegrityReport,
    localFingerprint: String,
    e2eeActive: Boolean,
    controlPort: Int,
    transferPort: Int,
    activeMacId: String?,
    connectedMacIds: Set<String>,
    trustedMacs: List<TrustedMacDevice>,
    discoveredMacs: List<DiscoveredMacPeer>,
    onScanQr: () -> Unit,
    onConnectDiscovered: (DiscoveredMacPeer) -> Unit,
    onReconnect: (TrustedMacDevice) -> Unit,
    onEditProfile: (TrustedMacDevice) -> Unit,
    onDisconnect: () -> Unit,
    onRevoke: (TrustedMacDevice) -> Unit,
    onResetAll: () -> Unit
) {
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        item {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
            ) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(
                            imageVector = if (integrity.passed) Icons.Default.Shield else Icons.Default.Warning,
                            contentDescription = null,
                            tint = if (integrity.passed) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.error
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(
                            text = if (integrity.passed) "Mutual TLS 1.3 & Hardware Keystore Active" else "Runtime Integrity Alert",
                            style = MaterialTheme.typography.titleSmall
                        )
                    }
                    Text(
                        "Session Cipher: ${if (e2eeActive) "X25519 + AES-256-GCM Active" else "X25519 Ready"} · v${BuildConfig.VERSION_NAME}",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.primary
                    )
                    Text(
                        localFingerprint.chunked(4).take(8).joinToString(":"),
                        fontFamily = FontFamily.Monospace,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Text(
                        "Ports: $controlPort (WSS) · $transferPort (TLS Stream) · 47923 (UDP Beacon)",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
        }

        if (discoveredMacs.isNotEmpty()) {
            item {
                Text(
                    "Nearby Discoverable Macs (Zero-QR 1-Tap Pairing)",
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            items(discoveredMacs, key = { "disc_${it.deviceId}" }) { mac ->
                val alreadyPaired = trustedMacs.any { it.deviceId == mac.deviceId }
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(14.dp),
                    color = MaterialTheme.colorScheme.surfaceContainer,
                    border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(Icons.Default.LaptopMac, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                        Spacer(Modifier.width(12.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(mac.name, style = MaterialTheme.typography.titleSmall)
                            Text(
                                "${mac.transportHint} · ${mac.hostIp}:${mac.controlPort}",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                        Button(onClick = { onConnectDiscovered(mac) }) {
                            Text(if (alreadyPaired) "Connect" else "1-Tap Pair")
                        }
                    }
                }
            }
        }

        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "Trusted Paired Macs",
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f)
                )
                if (trustedMacs.isNotEmpty()) {
                    TextButton(
                        onClick = onResetAll,
                        colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)
                    ) {
                        Text("Reset & Re-Pair")
                    }
                }
                Button(onClick = onScanQr) { Text("Scan QR") }
            }
        }

        if (trustedMacs.isEmpty()) {
            item {
                Text(
                    "No paired Macs stored yet. Tap a nearby Mac above or scan your Mac’s QR code once for automatic reconnection.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        } else {
            items(trustedMacs, key = { it.deviceId }) { mac ->
                val isActive = mac.deviceId == activeMacId
                Surface(
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(16.dp),
                    color = MaterialTheme.colorScheme.surfaceContainer,
                    border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(
                                Icons.Default.VerifiedUser,
                                contentDescription = null,
                                tint = if (isActive) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.onSurfaceVariant
                            )
                            Spacer(Modifier.width(10.dp))
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    "${mac.displayLabel} (${mac.model}) · P${mac.connectionPriority}",
                                    style = MaterialTheme.typography.titleSmall
                                )
                                Text(
                                    "SHA-256: ${mac.certFingerprint.take(20)}…${mac.lastKnownIp?.let { " · $it" }.orEmpty()}${mac.mdnsHostname?.let { " · $it" }.orEmpty()}",
                                    fontFamily = FontFamily.Monospace,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            val isConnectedHere = mac.deviceId in connectedMacIds
                            if (isActive) {
                                OutlinedButton(onClick = onDisconnect) { Text("Disconnect") }
                            } else if (isConnectedHere) {
                                Button(onClick = { onReconnect(mac) }) { Text("Switch") }
                            } else if (mac.lastKnownIp != null) {
                                FilledTonalButton(onClick = { onReconnect(mac) }) { Text("Connect") }
                            }
                            OutlinedButton(onClick = { onEditProfile(mac) }) { Text("Profile") }
                            TextButton(
                                onClick = { onRevoke(mac) },
                                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)
                            ) {
                                Text("Forget")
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
        icon = { Icon(Icons.Default.Lock, contentDescription = null, tint = MaterialTheme.colorScheme.primary) },
        title = { Text("Pair with “${prompt.deviceName}”?") },
        text = {
            Column(
                verticalArrangement = Arrangement.spacedBy(10.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Text("Confirm that DroidLink on your Mac (${prompt.model}) displays this 6-digit code:")
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                    border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Text(
                        text = prompt.sasCode,
                        modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
                        style = MaterialTheme.typography.headlineSmall,
                        fontFamily = FontFamily.Monospace,
                        fontWeight = FontWeight.Bold
                    )
                }
            }
        },
        confirmButton = {
            Button(onClick = onAccept) { Text("Trust & Pair") }
        },
        dismissButton = {
            TextButton(onClick = onDecline) { Text("Decline") }
        }
    )
}

@Composable
private fun RestrictedSettingsHelperCard(context: Context) {
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.primary.copy(alpha = 0.45f))
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.LockOpen, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                Spacer(Modifier.width(8.dp))
                Text("Enable Notification Sync (Android 13+)", style = MaterialTheme.typography.titleSmall)
            }
            Text(
                "1. Tap “App Info” → ⋮ (top-right) → “Allow restricted settings”.\n" +
                    "2. Tap “Notification Access” and switch DroidLink ON.",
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
                    Text("1. App Info")
                }
                Button(
                    onClick = {
                        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(intent)
                    },
                    modifier = Modifier.weight(1f)
                ) {
                    Text("2. Notification Access")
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
        title = { Text("Pair with 6-Digit Code") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(
                    "Enter the Mac IP:Port and 6-Digit Code shown in DroidLink on your Mac:",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                OutlinedTextField(
                    value = hostInput,
                    onValueChange = { hostInput = it },
                    label = { Text("Mac IP (or IP:Port)") },
                    placeholder = { Text("192.168.1.42:47921") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
                OutlinedTextField(
                    value = codeInput,
                    onValueChange = { codeInput = it.filter { ch -> ch.isLetterOrDigit() }.take(12) },
                    label = { Text("6-Digit Code") },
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
                Text("Pair")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        }
    )
}
