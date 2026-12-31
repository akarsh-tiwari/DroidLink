package com.macconnect.app.service

import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.MediaStore
import com.droidlink.app.audio.AudioOutputRoute
import com.droidlink.app.audio.ReverseAudioUiState
import com.droidlink.app.backup.ScheduledBackupStatus
import com.droidlink.app.connection.AndroidConnectionState
import com.droidlink.app.control.FindMacState
import com.droidlink.app.input.WirelessTrackpadClient
import com.droidlink.app.mirror.MirrorStreamUiState
import com.droidlink.app.mirror.PendingMirrorStartRequest
import com.droidlink.app.network.MultiNetworkUiState
import com.droidlink.app.productivity.ContinuityV3UiState
import com.droidlink.app.productivity.MacRemoteActionKind
import com.droidlink.app.protocol.ClipboardFileHandlePayload
import com.droidlink.app.protocol.InstalledAppInfo
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.PinnedSnippetItem
import com.droidlink.app.protocol.QuickNoteItem
import com.droidlink.app.protocol.ScheduledBackupConfigPayload
import com.droidlink.app.protocol.ScreenshotConfigPayload
import com.droidlink.app.protocol.StorageStatusPayload
import com.droidlink.app.proximity.ProximityAutoLockUiState
import com.droidlink.app.proximity.ProximityHandoffPayloadDescriptor
import com.droidlink.app.proximity.ProximityLockPolicy
import com.droidlink.app.proximity.ProximityOverlayState
import com.droidlink.app.system.DndSyncDirection
import com.droidlink.app.system.WebcamResolutionPreset
import com.droidlink.app.system.WebcamStreamUiState
import com.droidlink.app.transfer.ChunkTransferPlanner
import com.droidlink.app.transfer.TransferTelemetry
import com.droidlink.app.transfer.db.TransferRecordEntity
import com.droidlink.app.widget.DroidLinkWidgetSnapshot
import com.droidlink.app.widget.DroidLinkWidgetStateStore
import com.macconnect.app.network.ConnectionLifecycleState
import com.macconnect.app.network.DiscoveredMacPeer
import com.macconnect.app.network.DiscoveryMonitor
import com.macconnect.app.network.NetworkStateMonitor
import com.macconnect.app.network.PeerSessionManager
import com.macconnect.app.network.PendingMacPairingPrompt
import com.macconnect.app.network.WifiDirectCredentials
import com.macconnect.app.ui.WhatsNewVersionStore
import com.macconnect.app.protocol.*
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.security.IntegrityReport
import com.macconnect.app.security.RuntimeIntegrityGuard
import com.macconnect.app.security.TrustedMacDevice
import com.macconnect.app.sync.CallAndSmsMonitor
import com.macconnect.app.sync.ClipboardBridge
import com.macconnect.app.sync.MacConnectNotificationListener
import com.macconnect.app.transfer.TransferCoordinator
import com.macconnect.app.transfer.TransferJob
import com.macconnect.app.transfer.TransferNotificationController
import kotlinx.coroutines.flow.Flow
import java.io.File
import java.io.FileOutputStream
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.concurrent.ConcurrentLinkedQueue

enum class ThemePreference { OBSIDIAN_DARK, PURE_AMOLED, SYSTEM_ADAPTIVE, LIGHT }

data class AppSettings(
    val backgroundListenerEnabled: Boolean = true,
    val autoReconnectEnabled: Boolean = true,
    val autoAcceptTrustedEnabled: Boolean = true,
    val wifiDirectFallbackEnabled: Boolean = true,
    val autoOpenReceivedEnabled: Boolean = true,
    val clipboardSyncEnabled: Boolean = true,
    val clipboardImageSyncEnabled: Boolean = true,
    val notificationSyncEnabled: Boolean = true,
    val callSyncEnabled: Boolean = true,
    val smsSyncEnabled: Boolean = true,
    val batterySyncEnabled: Boolean = true,
    val themePreference: ThemePreference = ThemePreference.OBSIDIAN_DARK
)

data class ConnectionUiState(
    val isConnected: Boolean = false,
    val lifecycleState: ConnectionLifecycleState = ConnectionLifecycleState.DISCONNECTED,
    val activeMac: TrustedMacDevice? = null,
    val isUsbTransport: Boolean = false,
    val isP2pFallback: Boolean = false,
    val transportLabel: String = "Wi-Fi",
    val e2eeActive: Boolean = false,
    val peerHost: String = "",
    val rttLatencyMs: Int? = null,
    val controlPort: Int = WireProtocol.DEFAULT_CONTROL_PORT,
    val transferPort: Int = WireProtocol.DEFAULT_TRANSFER_PORT,
    val sleepingIdle: Boolean = false,
    val trustResetRequired: Boolean = false,
    val lastStatusError: String? = null,
    val handoffNotice: String? = null,
    val protocolVersion: Int = WireProtocol.VERSION,
    val negotiatedCapabilities: Set<String> = emptySet(),
    val connectedMacIds: Set<String> = emptySet()
)

class MacConnectRepository(
    context: Context,
    identityStoreOverride: IdentityStore? = null
) {
    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences("macconnect_prefs", Context.MODE_PRIVATE)
    private val wifiManager = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private val errorGuard = CoroutineExceptionHandler { _, _ -> }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO + errorGuard)

    val integrityReport: IntegrityReport = RuntimeIntegrityGuard.evaluate(appContext)
    val identityStore = identityStoreOverride ?: IdentityStore.fromAndroidKeystore(appContext)
    val sessionManager = PeerSessionManager(identityStore = identityStore)
    @Volatile internal var isConnectedOverrideForTest: (() -> Boolean)? = null
    @Volatile private var activeSharePayloadUris: List<Uri> = emptyList()
    val v2Bridge: DroidLinkV2Bridge by lazy {
        DroidLinkV2Bridge(
            context = appContext,
            identityStore = identityStore,
            sessionManager = sessionManager,
            activeMacHostProvider = { _connectionState.value.peerHost.ifBlank { null } },
            activeProximityPayloadProvider = { buildCurrentProximityDescriptor() },
            onProximityWifiHandoff = { peerDeviceId, payloadKind ->
                executeProximityWifiHandoff(peerDeviceId, payloadKind)
            }
        ).apply {
            onTransportDropped = { type, reason ->
                if (type !in BACKGROUND_TELEMETRY_V2_TYPES) {
                    val now = System.currentTimeMillis()
                    if (now - lastTransportDropNoticeMs >= 2_500L) {
                        lastTransportDropNoticeMs = now
                        flashNotice(reason)
                    }
                }
            }
        }
    }

    val webcamState: StateFlow<WebcamStreamUiState> get() = v2Bridge.virtualAvBridge.uiState
    val mirrorState: StateFlow<MirrorStreamUiState> get() = v2Bridge.zeroAdbMirror.streamState
    val mirrorAccessibilityReady: StateFlow<Boolean> get() = v2Bridge.zeroAdbMirror.accessibilityReady
    val pendingMirrorStartRequest: StateFlow<PendingMirrorStartRequest?> get() = v2Bridge.zeroAdbMirror.pendingStartRequest
    val multiNetworkState: StateFlow<MultiNetworkUiState> get() = v2Bridge.multiNetwork.state
    val continuityV3State: StateFlow<ContinuityV3UiState> get() = v2Bridge.continuityV3.uiState
    val wifiDirectCredentials: StateFlow<WifiDirectCredentials?> get() = networkMonitor.wifiDirectCredentials
    val wifiDirectError: StateFlow<String?> get() = networkMonitor.wifiDirectError
    val trackpadClient: WirelessTrackpadClient get() = v2Bridge.trackpadClient
    val reverseAudioState: StateFlow<ReverseAudioUiState> get() = v2Bridge.reverseAudioPlayer.uiState
    val proximityAutoLockState: StateFlow<ProximityAutoLockUiState> get() = v2Bridge.proximityAutoLock.uiState
    val proximityOverlayState: StateFlow<ProximityOverlayState> get() = v2Bridge.bleProximity.overlayState
    val isBleProximityActive: StateFlow<Boolean> get() = v2Bridge.bleProximity.isBleActive
    val chunkedTelemetry: StateFlow<Map<String, TransferTelemetry>> get() = v2Bridge.parallelChunkedTransfer.activeTelemetry
    val ecoPowerState get() = v2Bridge.ecoPower.policy
    val ecoPowerProfile get() = v2Bridge.ecoPower.profile
    val privacyShieldState get() = v2Bridge.privacyShield.state
    val diagnosticsTelemetry get() = v2Bridge.diagnostics.lastTelemetry
    val permissionHealth get() = v2Bridge.diagnostics.permissionHealth
    val latestSmartOtp get() = v2Bridge.smartOtpAndHandoff.latestOtp
    val pendingOfflineQueueCount get() = v2Bridge.offlineQueue.observePendingCount()
    fun observeTransferHistory(query: String = ""): Flow<List<TransferRecordEntity>> =
        v2Bridge.parallelChunkedTransfer.observeHistory(query)

    fun startZeroAdbMirrorWithConsent(resultCode: Int, resultData: Intent) {
        v2Bridge.zeroAdbMirror.startWithProjectionConsent(resultCode, resultData)
    }

    fun updateZeroAdbMirrorConfig(
        fps: Int? = null,
        bitrateBps: Int? = null,
        includeAudio: Boolean? = null
    ) {
        v2Bridge.zeroAdbMirror.updateLiveMirrorConfig(
            fps = fps,
            bitrateBps = bitrateBps,
            includeAudio = includeAudio
        )
    }

    fun stopZeroAdbMirror() {
        v2Bridge.zeroAdbMirror.stopMirroring()
    }

    fun dismissMirrorRequest() {
        v2Bridge.zeroAdbMirror.dismissPendingRequest()
    }

    fun refreshMultiNetwork() {
        v2Bridge.multiNetwork.refreshLocalInterfaces(publishToPeer = true)
    }

    fun startLocalOnlyHotspot() {
        v2Bridge.multiNetwork.startLocalOnlyHotspot()
    }

    fun stopLocalOnlyHotspot() {
        v2Bridge.multiNetwork.stopLocalOnlyHotspot()
    }

    fun probeStunP2p() {
        v2Bridge.multiNetwork.probeStunAndSignalP2p()
    }

    fun broadcastHandoffFromClipboard(): Boolean =
        v2Bridge.continuityV3.broadcastHandoffFromClipboard()

    fun resumeIncomingHandoff() {
        v2Bridge.continuityV3.resumeIncomingHandoff()
    }

    fun dismissIncomingHandoff() {
        v2Bridge.continuityV3.dismissIncomingHandoff()
    }

    fun triggerMacQuickAction(kind: MacRemoteActionKind) {
        v2Bridge.continuityV3.triggerMacAction(kind)
    }

    fun setOtpBridgeEnabled(enabled: Boolean) {
        v2Bridge.continuityV3.setOtpBridgeEnabled(enabled)
    }

    fun startFocusSession(minutes: Int = 25, phase: String = "focus", label: String = "Deep Focus") {
        v2Bridge.continuityV3.startFocusSession(durationMinutes = minutes, label = label, phase = phase)
    }

    fun toggleFocusTimerPause() {
        v2Bridge.continuityV3.toggleFocusTimerPause()
    }

    fun resetFocusTimer() {
        v2Bridge.continuityV3.resetFocusTimer()
    }

    fun startWifiDirectHotspot() {
        networkMonitor.startWifiDirectHotspot(forceWhenWifiConnected = true)
    }

    fun stopWifiDirectHotspot() {
        networkMonitor.stopWifiDirectFallback()
    }

    fun startOrStopVirtualMicOnly() {
        val st = v2Bridge.virtualAvBridge.uiState.value
        if (st.isStreaming && st.isAudioOnly) {
            v2Bridge.virtualAvBridge.stopStreaming(notifyMac = true)
        } else {
            v2Bridge.virtualAvBridge.startVirtualMicOnly()
        }
    }

    fun startOrStopReverseAudio() {
        if (v2Bridge.reverseAudioPlayer.uiState.value.isStreaming) {
            v2Bridge.reverseAudioPlayer.stopStreaming(notifyMac = true)
        } else {
            v2Bridge.reverseAudioPlayer.startStreaming()
        }
    }

    fun setReverseAudioVolume(volume: Float) = v2Bridge.reverseAudioPlayer.setVolume(volume)
    fun toggleReverseAudioMute() = v2Bridge.reverseAudioPlayer.setMuted(!v2Bridge.reverseAudioPlayer.uiState.value.isMuted)
    fun selectReverseAudioRoute(route: AudioOutputRoute) = v2Bridge.reverseAudioPlayer.selectOutputRoute(route)

    fun updateProximityLockPolicy(transform: (ProximityLockPolicy) -> ProximityLockPolicy) =
        v2Bridge.proximityAutoLock.updatePolicy(transform)

    fun approveProximityUnlock(biometricVerified: Boolean) =
        v2Bridge.proximityAutoLock.approvePendingChallenge(biometricVerified)

    fun denyProximityUnlock(reason: String) =
        v2Bridge.proximityAutoLock.denyPendingChallenge(reason)

    // Phase 3 StateFlows & Actions
    val findMacState: StateFlow<FindMacState> get() = v2Bridge.findMyMac.state
    val quickNotes: StateFlow<List<QuickNoteItem>> get() = v2Bridge.quickNotes.notes
    val pinnedSnippets: StateFlow<List<PinnedSnippetItem>> get() = v2Bridge.clipboardHistory.pinnedSnippets
    val remoteClipboardFileHandle: StateFlow<ClipboardFileHandlePayload?> get() = v2Bridge.clipboardHistory.remoteFileHandle
    val appNotificationFilters: StateFlow<List<InstalledAppInfo>> get() = v2Bridge.notificationSync.appFilters
    val dndSyncDirection: StateFlow<DndSyncDirection> get() = v2Bridge.systemSync.dndSyncDirection
    val lowBatteryThreshold: StateFlow<Int> get() = v2Bridge.systemSync.lowBatteryThreshold
    val storageStatus: StateFlow<StorageStatusPayload?> get() = v2Bridge.systemSync.storageStatus
    val screenshotConfig: StateFlow<ScreenshotConfigPayload> get() = v2Bridge.screenshotAutoPush.config
    val scheduledBackupStatus: StateFlow<ScheduledBackupStatus> get() = v2Bridge.scheduledBackup.status
    val requireDialConfirmation: StateFlow<Boolean> get() = v2Bridge.smsAndCall.requireDialConfirmation
    val pendingDialRequest: StateFlow<String?> get() = v2Bridge.smsAndCall.pendingDialRequest

    private val _pendingWidgetAction = MutableStateFlow<String?>(null)
    val pendingWidgetAction: StateFlow<String?> = _pendingWidgetAction.asStateFlow()

    fun dispatchWidgetAction(action: String) {
        _pendingWidgetAction.value = action
    }

    fun consumeWidgetAction() {
        _pendingWidgetAction.value = null
    }

    fun pushClipboardNow() {
        pushCurrentClipboardFromForeground()
    }

    /**
     * `[FIX-5]` Reliably pushes current Android clipboard from a focused Activity / Quick Tile
     * on Android 12–15, obeying Privacy Shield & `EXTRA_IS_SENSITIVE` filtering.
     */
    fun pushCurrentClipboardFromForeground(): Boolean {
        if (v2Bridge.privacyShield.shouldBlockClipboardSync()) return false
        return v2Bridge.clipboardHistory.pushCurrentClipboardToMac(force = true)
    }

    /**
     * `[FIX-5]` Pushes explicit plain text (e.g. from Share / Quick Tile prompt) across the
     * unified clipboard pipeline while respecting Privacy Shield.
     */
    fun pushPlainTextToClipboardBridge(text: String): Boolean {
        if (text.isBlank()) return false
        if (v2Bridge.privacyShield.shouldBlockClipboardSync()) return false
        return v2Bridge.clipboardHistory.pushPlainTextToMac(text)
    }

    /**
     * `[FEAT-19]` Feeds incoming SMS messages into Smart OTP Auto-Fill (with banking exclusion
     * and 60s auto-expire) and Continuity V3 OTP bridge.
     */
    fun onIncomingSmsForSmartOtp(sender: String, body: String) {
        v2Bridge.smartOtpAndHandoff.onIncomingSms(sender = sender, body = body)
        v2Bridge.continuityV3.inspectNotificationForOtp(sender = sender, appName = "SMS", body = body)
    }

    fun ringPairedMac() = v2Bridge.findMyMac.ringMac()
    fun stopRingingPairedMac() = v2Bridge.findMyMac.stopRingingMac()

    fun upsertQuickNote(noteId: String?, title: String, bodyMarkdown: String, isPinned: Boolean) {
        scope.launch {
            if (noteId == null) {
                v2Bridge.quickNotes.upsertLocalNote(title = title, bodyMarkdown = bodyMarkdown, isPinned = isPinned)
            } else {
                v2Bridge.quickNotes.upsertLocalNote(noteId = noteId, title = title, bodyMarkdown = bodyMarkdown, isPinned = isPinned)
            }
        }
    }

    fun deleteQuickNote(noteId: String) {
        scope.launch { v2Bridge.quickNotes.deleteLocalNote(noteId) }
    }

    fun requestQuickNotesSync() {
        scope.launch { v2Bridge.quickNotes.requestFullSync() }
    }

    fun pinClipboardSnippet(title: String, text: String) {
        scope.launch { v2Bridge.clipboardHistory.pinSnippet(title, text) }
    }

    fun unpinClipboardSnippet(snippetId: String) {
        scope.launch { v2Bridge.clipboardHistory.unpinSnippet(snippetId) }
    }

    fun copyPinnedSnippet(item: PinnedSnippetItem) = v2Bridge.clipboardHistory.copyPinnedSnippet(item, alsoPushToMac = true)

    fun pullRemoteClipboardFile(handle: ClipboardFileHandlePayload) {
        scope.launch { v2Bridge.clipboardHistory.requestPullRemoteFile(handle) }
    }

    fun setAppNotificationAllowed(packageName: String, allowed: Boolean) =
        v2Bridge.notificationSync.setAppAllowed(packageName, allowed, syncToPeer = true)

    fun refreshInstalledApps() {
        scope.launch { v2Bridge.notificationSync.refreshInstalledApps(includeIcons = false) }
    }

    fun setDndSyncDirection(direction: DndSyncDirection) = v2Bridge.systemSync.setDndSyncDirection(direction, syncToPeer = true)
    fun setLowBatteryThreshold(percent: Int) = v2Bridge.systemSync.setLowBatteryThreshold(percent)
    fun refreshStorageStatus() = v2Bridge.systemSync.refreshAndPushStorageStatus(includeMediaEstimate = true)

    fun updateScreenshotConfig(enabled: Boolean, autoCopyToClipboard: Boolean) =
        v2Bridge.screenshotAutoPush.updateConfig(enabled, autoCopyToClipboard, syncToPeer = true)

    fun updateScheduledBackupConfig(config: ScheduledBackupConfigPayload) =
        v2Bridge.scheduledBackup.updateConfig(config, syncToPeer = true)

    fun runScheduledBackupNow() {
        scope.launch { v2Bridge.scheduledBackup.runIncrementalBackupNow() }
    }

    fun setRequireDialConfirmation(enabled: Boolean) = v2Bridge.smsAndCall.setRequireDialConfirmation(enabled)
    fun confirmPendingDial() = v2Bridge.smsAndCall.confirmPendingDial()
    fun cancelPendingDial() = v2Bridge.smsAndCall.cancelPendingDial()

    fun flushOfflineQueueNow() {
        if (!sessionManager.isConnected && v2Bridge.reconnectEngine.state.value !is AndroidConnectionState.Connected) {
            flashNotice("Connect to your Mac first")
            return
        }
        val peerId = _connectionState.value.activeMac?.deviceId
        scope.launch {
            val summary = runCatching { v2Bridge.offlineQueue.flushDueItems(peerDeviceId = peerId) }.getOrNull()
            refreshGlanceWidgetSnapshot()
            val notice = when {
                summary == null -> "Offline queue flush failed"
                summary.delivered > 0 -> "Flushed ${summary.delivered} queued item(s) to Mac"
                summary.rescheduled > 0 || summary.deadLettered > 0 ->
                    "${summary.rescheduled} item(s) rescheduled (${summary.deadLettered} failed)"
                else -> "Offline queue is up to date"
            }
            flashNotice(notice)
        }
    }

    fun refreshGlanceWidgetSnapshot() {
        val conn = _connectionState.value
        val macBat = v2Bridge.systemSync.macBattery.value
        val macName = conn.activeMac?.displayLabel ?: _trustedMacs.value.firstOrNull()?.displayLabel ?: "No Mac Paired"
        val ecoLabel = v2Bridge.ecoPower.profile.value.displayLabel
        scope.launch {
            val pendingCount = runCatching { v2Bridge.offlineQueue.pendingCount() }.getOrDefault(0)
            DroidLinkWidgetStateStore.updateAndRefreshWidgets(
                appContext,
                DroidLinkWidgetSnapshot(
                    macName = macName,
                    isConnected = conn.isConnected,
                    transportLabel = conn.transportLabel,
                    macBatteryPercent = macBat?.levelPercent,
                    macBatteryCharging = macBat?.isCharging == true,
                    rttMs = conn.rttLatencyMs,
                    ecoProfileLabel = ecoLabel,
                    pendingOfflineQueueCount = pendingCount,
                    updatedAtMs = System.currentTimeMillis()
                )
            )
        }
    }

    private val _settings = MutableStateFlow(loadSettings())
    val settings: StateFlow<AppSettings> = _settings.asStateFlow()

    private val transferNotifications = TransferNotificationController(appContext)

    val transferCoordinator = TransferCoordinator(
        identityStore = identityStore,
        saveDirectoryProvider = { TransferCoordinator.defaultSaveDir(appContext) },
        onFileSavedCallback = { file ->
            TransferCoordinator.indexAndOptionallyOpen(
                context = appContext,
                file = file,
                autoOpen = _settings.value.autoOpenReceivedEnabled
            )
        }
    )

    private val _connectionState = MutableStateFlow(ConnectionUiState())
    val connectionState: StateFlow<ConnectionUiState> = _connectionState.asStateFlow()

    private val _discoveredMacs = MutableStateFlow<List<DiscoveredMacPeer>>(emptyList())
    val discoveredMacs: StateFlow<List<DiscoveredMacPeer>> = _discoveredMacs.asStateFlow()

    private val _trustedMacs = MutableStateFlow(identityStore.loadTrustedDevices())
    val trustedMacs: StateFlow<List<TrustedMacDevice>> = _trustedMacs.asStateFlow()

    private val _pendingPairingPrompt = MutableStateFlow<PendingMacPairingPrompt?>(null)
    val pendingPairingPrompt: StateFlow<PendingMacPairingPrompt?> = _pendingPairingPrompt.asStateFlow()

    private val _transferJobs = MutableStateFlow<List<TransferJob>>(emptyList())
    val transferJobs: StateFlow<List<TransferJob>> = _transferJobs.asStateFlow()

    private val _showWhatsNew = MutableStateFlow(WhatsNewVersionStore.shouldShowOnLaunch(prefs, CURRENT_RELEASE_VERSION))
    val showWhatsNew: StateFlow<Boolean> = _showWhatsNew.asStateFlow()

    private val _batteryStatus = MutableStateFlow<BatteryStatusPayload?>(null)
    val batteryStatus: StateFlow<BatteryStatusPayload?> = _batteryStatus.asStateFlow()

    private val pendingShareUris = ConcurrentLinkedQueue<List<Uri>>()
    private val pendingShareFolders = ConcurrentLinkedQueue<Uri>()
    private val pendingShareTexts = ConcurrentLinkedQueue<String>()

    val clipboardBridge = ClipboardBridge(
        context = appContext,
        onSendClipboard = { clipPayload ->
            if (_settings.value.clipboardSyncEnabled) {
                sessionManager.sendEncryptedClipboard(clipPayload)
            }
        },
        registerPrimaryClipListener = false
    )

    val callAndSmsMonitor = CallAndSmsMonitor(
        context = appContext,
        onBatteryChanged = { bat ->
            _batteryStatus.value = bat
            if (_settings.value.batterySyncEnabled && sessionManager.isConnected) {
                sessionManager.send(WireProtocol.MessageType.BATTERY_STATUS, bat)
            }
        },
        onCallEvent = { call ->
            if (_settings.value.callSyncEnabled && sessionManager.isConnected) {
                sessionManager.send(WireProtocol.MessageType.CALL_EVENT, call)
            }
        }
    )

    private val discoveryMonitor = DiscoveryMonitor(
        context = appContext,
        localDeviceId = identityStore.localDeviceId,
        localCertificateFingerprint = identityStore.certificateFingerprint
    ) { peers ->
        _discoveredMacs.value = peers
        reconnectBackoffIdx = 0
        tryAutoConnectDiscoveredMac(peers)
    }

    private val networkMonitor = NetworkStateMonitor(appContext) { available, isP2p ->
        _connectionState.update {
            it.copy(isP2pFallback = isP2p, sleepingIdle = false, transportLabel = detectTransportLabel(false, isP2p))
        }
        reconnectBackoffIdx = 0
        bindListenersOnActiveNetwork()
        if (available) {
            wakeAndReconnectIfNeeded()
            val sender = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" }
            v2Bridge.parallelChunkedTransfer.onNetworkRestored(sender)
        } else {
            v2Bridge.parallelChunkedTransfer.onNetworkDropped()
        }
    }

    @Volatile private var monitoringStarted = false
    @Volatile private var socketsBound = false
    @Volatile private var reconnectBackoffIdx = 0
    @Volatile private var lastTransportDropNoticeMs = 0L

    init {
        clipboardBridge.syncEnabled = _settings.value.clipboardSyncEnabled
        clipboardBridge.imageSyncEnabled = _settings.value.clipboardImageSyncEnabled
        // `[FIX-5]` Deduplicate clipboard listeners: ClipboardHistoryModule owns the single
        // OnPrimaryClipChangedListener while ClipboardBridge remains available for explicit push/apply.
        clipboardBridge.setListenerDelegatedToV2(true)
        clipboardBridge.shouldBlockForPrivacy = { v2Bridge.privacyShield.shouldBlockClipboardSync() }
        wireCallbacks()
    }

    private fun wireCallbacks() {
        transferCoordinator.fallbackHostsProvider = { v2Bridge.resolveMacCandidateHosts() }
        transferCoordinator.onListening = { port ->
            sessionManager.transferServerPort = port
            _connectionState.update { it.copy(transferPort = port) }
        }
        transferCoordinator.sendOffer = { offer ->
            sessionManager.send(WireProtocol.MessageType.TRANSFER_OFFER, offer)
        }
        transferCoordinator.sendDecision = { dec ->
            val msgType = if (dec.accepted) WireProtocol.MessageType.TRANSFER_ACCEPT else WireProtocol.MessageType.TRANSFER_REJECT
            sessionManager.send(msgType, dec)
        }
        transferCoordinator.sendCancel = { cancel ->
            sessionManager.send(WireProtocol.MessageType.TRANSFER_CANCEL, cancel)
        }
        transferCoordinator.sendComplete = { done ->
            sessionManager.send(WireProtocol.MessageType.TRANSFER_COMPLETE, done)
        }
        transferCoordinator.onJobUpdated = { job ->
            transferNotifications.updateForJob(job)
            _transferJobs.update { current ->
                val mutable = current.toMutableList()
                val idx = mutable.indexOfFirst { it.sessionId == job.sessionId }
                if (idx >= 0) mutable[idx] = job else mutable.add(0, job)
                mutable.take(40)
            }
        }

        sessionManager.events = object : PeerSessionManager.Events {
            override fun onListeningPortChanged(port: Int) {
                _connectionState.update { it.copy(controlPort = port) }
                discoveryMonitor.start(port, transferCoordinator.boundPort, browsePeers = !sessionManager.isConnected)
            }

            override fun onLifecycleStateChanged(state: ConnectionLifecycleState) {
                _connectionState.update { cur ->
                    cur.copy(
                        lifecycleState = if (cur.isConnected) ConnectionLifecycleState.CONNECTED else state
                    )
                }
            }

            override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                reconnectBackoffIdx = 0
                discoveryMonitor.onConnectionStateChanged(connected = true)
                _trustedMacs.value = identityStore.loadTrustedDevices()
                v2Bridge.syncTrustedFromIdentityStore()
                _connectionState.update {
                    it.copy(
                        isConnected = true,
                        lifecycleState = ConnectionLifecycleState.CONNECTED,
                        activeMac = mac,
                        isUsbTransport = isUsb,
                        transportLabel = detectTransportLabel(isUsb, it.isP2pFallback),
                        e2eeActive = sessionManager.hasE2eeSessionKey,
                        peerHost = peerHost,
                        sleepingIdle = false,
                        trustResetRequired = false,
                        lastStatusError = null
                    )
                }
                v2Bridge.onConnectionStateChanged(connected = true, activeDeviceId = mac.deviceId)
                callAndSmsMonitor.currentBatterySnapshot()?.let { bat ->
                    if (_settings.value.batterySyncEnabled) {
                        sessionManager.send(WireProtocol.MessageType.BATTERY_STATUS, bat)
                    }
                }
                refreshGlanceWidgetSnapshot()
                scope.launch {
                    v2Bridge.multiNetwork.refreshLocalInterfaces(publishToPeer = true)
                    v2Bridge.notificationSync.pushAllActiveNotifications(includeIcons = true)
                    v2Bridge.systemSync.pushCurrentBatteryAndDnd(targetDeviceId = mac.deviceId)
                    v2Bridge.macroDeck.requestRemoteDeckState()
                    v2Bridge.quickNotes.requestFullSync(mac.deviceId)
                    v2Bridge.clipboardHistory.syncAllPinnedSnippets(mac.deviceId)
                    v2Bridge.systemSync.refreshAndPushStorageStatus(includeMediaEstimate = true, targetDeviceId = mac.deviceId)
                }
                flushPendingZeroOpenShares()
            }

            override fun onConnectedMacsChanged(connectedMacs: List<TrustedMacDevice>, activeDeviceId: String?) {
                _connectionState.update {
                    it.copy(connectedMacIds = connectedMacs.map { m -> m.deviceId }.toSet())
                }
            }

            override fun onCapabilitiesNegotiated(deviceId: String, capabilities: NegotiatedSessionCapabilities) {
                if (sessionManager.activeMac?.deviceId == deviceId || _connectionState.value.activeMac?.deviceId == deviceId) {
                    _connectionState.update {
                        it.copy(
                            protocolVersion = capabilities.negotiatedVersion,
                            negotiatedCapabilities = capabilities.activeCapabilities
                        )
                    }
                }
            }

            override fun onMacDisconnected() {
                reconnectBackoffIdx = 0
                val trusted = identityStore.loadTrustedDevices()
                _trustedMacs.value = trusted
                val hasTrusted = trusted.isNotEmpty()
                val needsRepair = _connectionState.value.trustResetRequired
                val shouldAutoReconnect = hasTrusted && _settings.value.autoReconnectEnabled && !needsRepair
                _connectionState.update {
                    it.copy(
                        isConnected = false,
                        lifecycleState = if (shouldAutoReconnect) {
                            ConnectionLifecycleState.PROBING
                        } else {
                            ConnectionLifecycleState.DISCONNECTED
                        },
                        activeMac = null,
                        isUsbTransport = false,
                        e2eeActive = false,
                        peerHost = "",
                        rttLatencyMs = null,
                        connectedMacIds = emptySet()
                    )
                }
                v2Bridge.onConnectionStateChanged(connected = false, activeDeviceId = null)
                v2Bridge.parallelChunkedTransfer.onNetworkDropped()
                discoveryMonitor.onConnectionStateChanged(connected = false)
                if (monitoringStarted && shouldAutoReconnect) {
                    launchReconnectBackoffLoop()
                }
            }

            override fun onPairingApprovalNeeded(prompt: PendingMacPairingPrompt) {
                _pendingPairingPrompt.value = prompt
            }

            override fun onPairingFailed(reason: String) {
                _connectionState.update { it.copy(lastStatusError = reason) }
            }

            override fun onTrustResetRequired(reason: String) {
                reconnectLoopJob?.cancel()
                reconnectLoopJob = null
                _trustedMacs.value = identityStore.loadTrustedDevices()
                _connectionState.update {
                    it.copy(
                        isConnected = false,
                        lifecycleState = ConnectionLifecycleState.DISCONNECTED,
                        trustResetRequired = true,
                        lastStatusError = reason
                    )
                }
            }

            override fun onLatencyMeasured(rttMs: Int) {
                _connectionState.update { it.copy(rttLatencyMs = rttMs) }
            }

            override fun onClipboardReceived(payload: ClipboardUpdatePayload) {
                if (_settings.value.clipboardSyncEnabled) {
                    scope.launch(Dispatchers.Main) {
                        val applied = clipboardBridge.applyRemoteClipboard(payload)
                        if (applied) {
                            v2Bridge.clipboardHistory.recordExternalRemoteClip(
                                text = payload.textContent,
                                mimeType = payload.mimeType,
                                sourceApp = "Mac",
                                imageBase64 = payload.imageBase64
                            )
                        }
                    }
                }
            }

            override fun onNotificationReplyRequested(payload: NotificationReplyPayload) {
                MacConnectNotificationListener.sendInlineReplyFromMac(appContext, payload.notifKey, payload.replyText)
            }

            override fun onNotificationDismissRequested(notifKey: String) {
                MacConnectNotificationListener.dismissFromMac(notifKey)
            }

            override fun onCallActionRequested(payload: CallActionPayload) {
                callAndSmsMonitor.handleMacCallAction(payload)
            }

            override fun onSmsReplyRequested(payload: SmsReplyPayload) {
                callAndSmsMonitor.handleMacSmsReply(payload)
            }

            override fun onTransferOfferReceived(offer: TransferOfferPayload, peerHost: String) {
                transferCoordinator.handleInboundOffer(
                    offer = offer,
                    autoAcceptTrusted = _settings.value.autoAcceptTrustedEnabled
                )
            }

            override fun onTransferDecisionReceived(decision: TransferDecisionPayload) {
                transferCoordinator.handlePeerDecision(decision)
            }

            override fun onTransferCancelReceived(cancel: TransferCancelPayload) {
                transferCoordinator.handleRemoteCancel(cancel)
            }

            override fun onUrlShared(payload: UrlSharePayload) {
                val url = payload.url.trim()
                if (url.startsWith("https://") || url.startsWith("http://")) {
                    if (_settings.value.autoOpenReceivedEnabled) {
                        try {
                            val openIntent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            appContext.startActivity(openIntent)
                        } catch (_: Exception) {
                        }
                    } else {
                        scope.launch(Dispatchers.Main) {
                            val hash = WireProtocol.sha256Hex(url.toByteArray())
                            clipboardBridge.applyRemoteClipboard(
                                ClipboardUpdatePayload("url", "text/plain", hash, url, null)
                            )
                            flashNotice("Mac link copied to clipboard")
                        }
                    }
                }
            }

            override fun onTextShared(payload: TextSharePayload) {
                scope.launch(Dispatchers.Main) {
                    val hash = WireProtocol.sha256Hex(payload.text.toByteArray())
                    val applied = clipboardBridge.applyRemoteClipboard(
                        ClipboardUpdatePayload(
                            clipId = "share",
                            mimeType = "text/plain",
                            contentHash = hash,
                            textContent = payload.text,
                            imageBase64 = null
                        )
                    )
                    if (applied) {
                        v2Bridge.clipboardHistory.recordExternalRemoteClip(
                            text = payload.text,
                            mimeType = "text/plain",
                            sourceApp = "Mac"
                        )
                    }
                    flashNotice("Text received from Mac")
                }
            }

            override fun onV2EnvelopeReceived(rawJson: String) {
                v2Bridge.dispatchRawEnvelope(rawJson)
            }
        }
    }

    /**
     * Starts the Ultra-Low Battery Event-Driven Reconnect State Machine:
     * 1. Runs 15s burst discovery on launch / pairing / disconnect / network change (`[OPT-4]`).
     * 2. Probes paired Macs on the `[OPT-6]` schedule `2s → 4s → 8s → 20s → 60s → Passive Standby`,
     *    then parks cleanly in Passive Standby (`sleepingIdle = true`) with zero background polling
     *    until woken by network change, discovery beacon, share event, or user interaction.
     */
    fun startEventDrivenEngine() {
        if (!integrityReport.passed) {
            _connectionState.update { it.copy(lastStatusError = "Security check blocked tampered runtime") }
            return
        }
        if (monitoringStarted) {
            wakeAndReconnectIfNeeded()
            return
        }
        monitoringStarted = true
        networkMonitor.start()
        bindListenersOnActiveNetwork()
        v2Bridge.start()
        launchReconnectBackoffLoop()
    }

    private var reconnectLoopJob: kotlinx.coroutines.Job? = null

    private fun launchReconnectBackoffLoop() {
        reconnectLoopJob?.cancel()
        reconnectLoopJob = scope.launch {
            while (monitoringStarted) {
                if (!_settings.value.autoReconnectEnabled || sessionManager.isConnected || _connectionState.value.trustResetRequired) {
                    reconnectBackoffIdx = 0
                    return@launch
                }
                val macs = identityStore.loadTrustedDevices()
                _trustedMacs.value = macs
                if (macs.isEmpty()) {
                    _connectionState.update {
                        if (!it.isConnected) it.copy(lifecycleState = ConnectionLifecycleState.DISCONNECTED) else it
                    }
                    return@launch
                }

                // Exponential backoff: 2s -> 4s -> 8s -> 20s -> 60s (capped at 60s so peers auto-reconnect after long sleeps without QR re-scan).
                val waitMs = RECONNECT_BACKOFF_MS[reconnectBackoffIdx.coerceAtMost(RECONNECT_BACKOFF_MS.lastIndex)]
                delay(waitMs)
                if (!monitoringStarted || !_settings.value.autoReconnectEnabled || sessionManager.isConnected || _connectionState.value.trustResetRequired) {
                    reconnectBackoffIdx = 0
                    return@launch
                }

                _connectionState.update {
                    if (!it.isConnected && it.lifecycleState == ConnectionLifecycleState.DISCONNECTED) {
                        it.copy(lifecycleState = ConnectionLifecycleState.PROBING, sleepingIdle = false)
                    } else it
                }

                // Probe discovered mDNS/UDP peers, cached lastKnownIp endpoints, and USB loopback (:47931).
                tryAutoConnectDiscoveredMac(_discoveredMacs.value)
                for (mac in macs.take(3)) {
                    sessionManager.tryReconnectTrustedMac(mac, userInitiated = false)
                }
                sessionManager.tryReconnectUsbDirect(
                    expectedFingerprint = macs.first().certFingerprint,
                    userInitiated = false
                )
                reconnectBackoffIdx = (reconnectBackoffIdx + 1).coerceAtMost(RECONNECT_BACKOFF_MS.lastIndex)
            }
        }
    }

    fun stopEngine() {
        monitoringStarted = false
        reconnectLoopJob?.cancel()
        reconnectLoopJob = null
        networkMonitor.stop()
        v2Bridge.stop()
        suspendListenersForIdleSleep()
    }

    private fun bindListenersOnActiveNetwork() {
        if (!socketsBound) {
            socketsBound = true
            transferCoordinator.startServer()
            sessionManager.start()
            callAndSmsMonitor.start()
            discoveryMonitor.start(sessionManager.listeningPort, transferCoordinator.boundPort, browsePeers = true)
            _connectionState.update { it.copy(sleepingIdle = false) }
        }
        wakeAndReconnectIfNeeded()
    }

    private fun suspendListenersForIdleSleep() {
        socketsBound = false
        discoveryMonitor.stop()
        callAndSmsMonitor.stop()
        transferCoordinator.stop()
        sessionManager.stop()
        _connectionState.update {
            it.copy(
                isConnected = false,
                lifecycleState = ConnectionLifecycleState.DISCONNECTED,
                activeMac = null,
                sleepingIdle = true,
                rttLatencyMs = null
            )
        }
    }

    fun wakeAndReconnectIfNeeded() {
        reconnectBackoffIdx = 0
        if (sessionManager.isConnected) return
        if (!networkMonitor.isLocalLinkAvailable && _settings.value.wifiDirectFallbackEnabled) {
            networkMonitor.activateWifiDirectFallbackIfRouterless()
        }
        if (!socketsBound) {
            bindListenersOnActiveNetwork()
            return
        }
        discoveryMonitor.triggerBurstDiscovery("wake_reconnect")
        val macs = identityStore.loadTrustedDevices()
        _trustedMacs.value = macs
        if (macs.isNotEmpty() && !_connectionState.value.trustResetRequired) {
            _connectionState.update {
                if (!it.isConnected) it.copy(lifecycleState = ConnectionLifecycleState.PROBING, sleepingIdle = false) else it
            }
            tryAutoConnectDiscoveredMac(_discoveredMacs.value)
            sessionManager.tryReconnectTrustedMac(macs.first(), userInitiated = false)
            sessionManager.tryReconnectUsbDirect(
                expectedFingerprint = macs.first().certFingerprint,
                userInitiated = false
            )
            if (monitoringStarted) {
                launchReconnectBackoffLoop()
            }
        }
    }

    private fun tryAutoConnectDiscoveredMac(peers: List<DiscoveredMacPeer>): Boolean {
        if (!_settings.value.autoReconnectEnabled || sessionManager.isConnected) return false
        for (peer in peers) {
            val trusted = identityStore.findTrustedById(peer.deviceId) ?: continue
            val certMatches = peer.shortFingerprint.isEmpty() ||
                    trusted.certFingerprint.startsWith(peer.shortFingerprint, ignoreCase = true)
            if (certMatches) {
                sessionManager.connectOrPairDiscoveredMac(peer, userInitiated = false)
                return true
            }
        }
        return false
    }

    /**
     * Cleanly wipes all pinned Mac certificates across both trust stores (`[FIX-2]`),
     * force-closes sockets, and restarts discovery & listeners.
     */
    fun resetAndRePairAll() {
        sessionManager.resetAllTrustAndRestart()
        v2Bridge.clearBothTrustStores()
        _trustedMacs.value = emptyList()
        reconnectBackoffIdx = 0
        discoveryMonitor.start(sessionManager.listeningPort, transferCoordinator.boundPort, browsePeers = true)
        _connectionState.update {
            it.copy(
                isConnected = false,
                lifecycleState = ConnectionLifecycleState.DISCONNECTED,
                activeMac = null,
                trustResetRequired = false,
                lastStatusError = null
            )
        }
        flashNotice("Trust state wiped — ready to pair")
    }

    fun enqueueOrSendUris(uris: List<Uri>) {
        if (uris.isEmpty()) return
        if (sessionManager.isConnected) {
            shareUrisToMac(uris)
        } else {
            pendingShareUris.add(uris)
            flashNotice("Connecting to Mac to send ${uris.size} item(s)…")
            startEventDrivenEngine()
            wakeAndReconnectIfNeeded()
        }
    }

    fun enqueueOrSendFolderTree(treeUri: Uri) {
        if (sessionManager.isConnected) {
            shareFolderTreeToMac(treeUri)
        } else {
            pendingShareFolders.add(treeUri)
            flashNotice("Connecting to Mac to stream folder…")
            startEventDrivenEngine()
            wakeAndReconnectIfNeeded()
        }
    }

    fun enqueueOrSendText(raw: String) {
        if (raw.isBlank()) return
        if (sessionManager.isConnected) {
            shareTextOrUrlToMac(raw)
        } else {
            pendingShareTexts.add(raw)
            startEventDrivenEngine()
            wakeAndReconnectIfNeeded()
        }
    }

    private fun flushPendingZeroOpenShares() {
        while (true) {
            val batch = pendingShareUris.poll() ?: break
            shareUrisToMac(batch)
        }
        while (true) {
            val folder = pendingShareFolders.poll() ?: break
            shareFolderTreeToMac(folder)
        }
        while (true) {
            val text = pendingShareTexts.poll() ?: break
            shareTextOrUrlToMac(text)
        }
    }

    fun sendClipboardNow() {
        val connected = isConnectedOverrideForTest?.invoke() ?: (
            sessionManager.isConnected ||
                v2Bridge.reconnectEngine.state.value is AndroidConnectionState.Connected
            )
        if (!connected) {
            flashNotice("Connect to your Mac first")
            return
        }
        if (v2Bridge.privacyShield.shouldBlockClipboardSync() || v2Bridge.clipboardHistory.isCurrentClipboardSensitive()) {
            flashNotice("Blocked by Privacy Shield")
            return
        }
        val sent = pushCurrentClipboardFromForeground()
        if (sent) {
            flashNotice("Clipboard synced to Mac")
        } else {
            flashNotice("Clipboard is empty")
        }
    }

    /**
     * 1-Tap "Send Latest Photo / Screenshot": queries `MediaStore.Images` for the newest capture and streams it to Mac.
     * Returns `false` if media permission is missing or no photo exists so UI can request permission or fall back to picker.
     */
    fun sendLatestPhotoOrScreenshotToMac(): Boolean {
        val resolver = appContext.contentResolver
        val projection = arrayOf(MediaStore.Images.Media._ID, MediaStore.Images.Media.DISPLAY_NAME)
        val sortOrder = "${MediaStore.Images.Media.DATE_ADDED} DESC"
        val latestUri: Uri? = try {
            resolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, projection, null, null, sortOrder)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val id = cursor.getLong(0)
                    ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
                } else null
            }
        } catch (_: SecurityException) {
            null
        } catch (_: Exception) {
            null
        }
        if (latestUri == null) return false
        enqueueOrSendUris(listOf(latestUri))
        flashNotice("Sending latest photo to Mac…")
        return true
    }

    fun flashNotice(message: String) {
        _connectionState.update { it.copy(handoffNotice = message) }
        scope.launch {
            delay(3_000L)
            _connectionState.update { if (it.handoffNotice == message) it.copy(handoffNotice = null) else it }
        }
    }

    fun pairWithQrString(raw: String): Boolean {
        if (!socketsBound) bindListenersOnActiveNetwork()
        if (sessionManager.pairViaUnifiedUri(raw)) {
            _connectionState.update {
                it.copy(
                    trustResetRequired = false,
                    lastStatusError = null,
                    lifecycleState = ConnectionLifecycleState.HANDSHAKING
                )
            }
            return true
        }
        _connectionState.update { it.copy(lastStatusError = "Invalid DroidLink QR code") }
        return false
    }

    fun pairWithManualCode(rawHostPort: String, rawPin: String): Boolean {
        val (host, port) = InputGuard.parseHostAndPort(rawHostPort, WireProtocol.DEFAULT_CONTROL_PORT) ?: run {
            _connectionState.update { it.copy(lastStatusError = "Enter a valid local Mac IP (e.g. 192.168.1.42 or 192.168.1.42:47921)") }
            return false
        }
        val cleanPin = rawPin.filter { it.isLetterOrDigit() }
        if (cleanPin.length < 6) {
            _connectionState.update { it.copy(lastStatusError = "Enter the 6-digit pairing code shown on your Mac") }
            return false
        }
        if (!socketsBound) bindListenersOnActiveNetwork()
        _connectionState.update {
            it.copy(
                trustResetRequired = false,
                lastStatusError = null,
                lifecycleState = ConnectionLifecycleState.HANDSHAKING
            )
        }
        sessionManager.pairViaHostAndPin(host, port, cleanPin)
        return true
    }

    fun answerPairingPrompt(accept: Boolean) {
        val prompt = _pendingPairingPrompt.value ?: return
        _pendingPairingPrompt.value = null
        sessionManager.respondToPairingPrompt(prompt.promptId, accept)
        _trustedMacs.value = identityStore.loadTrustedDevices()
        v2Bridge.syncTrustedFromIdentityStore()
    }

    fun disconnectCurrentMac() {
        sessionManager.disconnectActive()
    }

    fun revokeTrustedMac(deviceId: String) {
        // Send pair_revoke exactly once synchronously before tearing down the socket,
        // then run Privacy Shield audit/biometric/trust cleanup with notifyPeer = false.
        sessionManager.revokeAndDisconnect(deviceId, notifyPeer = true)
        v2Bridge.privacyShield.revokeRemoteSession(
            deviceId = deviceId,
            reason = "Revoked from Android",
            notifyPeer = false
        )
        v2Bridge.revokeDeviceFromBothTrustStores(deviceId)
        _trustedMacs.value = identityStore.loadTrustedDevices()
    }

    fun shareUrisToMac(uris: List<Uri>) {
        activeSharePayloadUris = uris
        val mac = sessionManager.activeMac ?: run {
            pendingShareUris.add(uris)
            wakeAndReconnectIfNeeded()
            return
        }
        val sender = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" }
        val supportsParallel = sessionManager.activeNegotiatedCapabilities
            .supports(WireProtocol.Capabilities.PARALLEL_CHUNKED_TRANSFER_V2)

        val smallUris = mutableListOf<Uri>()
        for (uri in uris) {
            val size = queryUriSize(uri)
            if (supportsParallel && size > ChunkTransferPlanner.CHUNKED_THRESHOLD_BYTES) {
                scope.launch {
                    val staged = stageUriToTempFile(uri)
                    if (staged != null) {
                        val mime = appContext.contentResolver.getType(uri) ?: "application/octet-stream"
                        v2Bridge.parallelChunkedTransfer.startOutboundFile(
                            file = staged,
                            mimeType = mime,
                            peerDeviceId = mac.deviceId,
                            peerName = mac.displayLabel,
                            senderName = sender
                        )
                    }
                }
            } else {
                smallUris.add(uri)
            }
        }
        if (smallUris.isNotEmpty()) {
            transferCoordinator.sendAndroidUris(
                context = appContext,
                uris = smallUris,
                peerName = mac.displayLabel,
                peerHost = sessionManager.activePeerHost,
                senderLabel = sender
            )
        }
    }

    fun switchOrConnectMac(mac: TrustedMacDevice, keepOtherSessions: Boolean = true) {
        if (sessionManager.switchActiveMac(mac.deviceId)) {
            flashNotice("Switched to ${mac.displayLabel}")
            return
        }
        val discovered = _discoveredMacs.value.firstOrNull { it.deviceId == mac.deviceId }
        if (discovered != null) {
            sessionManager.connectOrPairDiscoveredMac(discovered, userInitiated = true)
            flashNotice("Connecting to ${mac.displayLabel}…")
        } else {
            sessionManager.connectToTrustedMac(mac, keepOtherSessions = keepOtherSessions)
            flashNotice("Dialing ${mac.displayLabel}…")
        }
    }

    fun updateMacHostProfile(
        deviceId: String,
        friendlyLabel: String?,
        mdnsHostname: String?,
        connectionPriority: Int
    ) {
        val updated = identityStore.updateHostProfile(
            deviceId = deviceId,
            friendlyLabel = friendlyLabel,
            mdnsHostname = mdnsHostname,
            connectionPriority = connectionPriority
        )
        v2Bridge.trustStore.updateProfile(deviceId, friendlyLabel, mdnsHostname, connectionPriority)
        _trustedMacs.value = identityStore.loadTrustedDevices()
        if (updated != null) {
            if (_connectionState.value.activeMac?.deviceId == deviceId) {
                _connectionState.update { it.copy(activeMac = updated) }
            }
            v2Bridge.broadcastHostProfileUpdate(updated)
            flashNotice("Saved profile for ${updated.displayLabel}")
        }
    }

    fun disconnectMac(deviceId: String) {
        sessionManager.disconnectMac(deviceId)
    }

    // Virtual Webcam Controls
    fun startVirtualWebcam() {
        v2Bridge.virtualAvBridge.startFromAndroidUi()
    }

    fun stopVirtualWebcam() {
        v2Bridge.virtualAvBridge.stopStreaming(notifyMac = true)
    }

    fun toggleWebcamFacing() {
        v2Bridge.virtualAvBridge.toggleCameraFacing()
    }

    fun setWebcamResolution(preset: WebcamResolutionPreset) {
        v2Bridge.virtualAvBridge.setResolutionPreset(preset)
    }

    fun toggleWebcamMicMute() {
        val next = !v2Bridge.virtualAvBridge.uiState.value.micMuted
        v2Bridge.virtualAvBridge.setMicMuted(next)
    }

    fun toggleWebcamTorch() {
        val next = !v2Bridge.virtualAvBridge.uiState.value.torchEnabled
        v2Bridge.virtualAvBridge.setTorchEnabled(next)
    }

    // BLE Proximity Chipkao-Transfer Controls
    fun confirmProximityHandoff() {
        v2Bridge.bleProximity.confirmOverlayHandoff()
    }

    fun dismissProximityOverlay() {
        v2Bridge.bleProximity.dismissOverlay()
    }

    fun restartBleProximity() {
        v2Bridge.bleProximity.stop()
        v2Bridge.bleProximity.start()
    }

    // Parallel Chunked Transfer & History Controls
    fun pauseChunkedTransfer(transferId: String) {
        v2Bridge.parallelChunkedTransfer.pauseTransfer(transferId)
    }

    fun resumeOrRetryChunkedTransfer(transferId: String) {
        val sender = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" }
        v2Bridge.parallelChunkedTransfer.resumeOrRetryTransfer(transferId, sender)
    }

    fun deleteHistoryRecord(transferId: String) {
        scope.launch {
            v2Bridge.transferHistoryRepository.deleteRecord(transferId)
        }
    }

    private fun buildCurrentProximityDescriptor(): ProximityHandoffPayloadDescriptor {
        val staged = activeSharePayloadUris
        return if (staged.isNotEmpty()) {
            val total = staged.sumOf { queryUriSize(it) }
            ProximityHandoffPayloadDescriptor(
                kind = "file",
                summaryTitle = if (staged.size == 1) "Active File" else "${staged.size} Selected Files",
                itemCount = staged.size,
                totalBytes = total
            )
        } else {
            ProximityHandoffPayloadDescriptor(
                kind = "photo",
                summaryTitle = "Latest Photo / Clipboard",
                itemCount = 1,
                totalBytes = 0L
            )
        }
    }

    private fun executeProximityWifiHandoff(peerDeviceId: String, payloadKind: String) {
        if (sessionManager.activeMac?.deviceId != peerDeviceId) {
            identityStore.findTrustedById(peerDeviceId)?.let { switchOrConnectMac(it) }
        }
        val staged = activeSharePayloadUris
        when {
            staged.isNotEmpty() -> {
                shareUrisToMac(staged)
                activeSharePayloadUris = emptyList()
            }
            payloadKind == "photo" -> {
                if (!sendLatestPhotoOrScreenshotToMac()) {
                    sendClipboardNow()
                }
            }
            else -> sendClipboardNow()
        }
    }

    private fun queryUriSize(uri: Uri): Long {
        return runCatching {
            appContext.contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: 0L
        }.getOrDefault(0L)
    }

    private fun stageUriToTempFile(uri: Uri): File? {
        return runCatching {
            val name = appContext.contentResolver.query(
                uri,
                arrayOf(android.provider.OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            } ?: "file_${System.currentTimeMillis()}.bin"
            val safeName = name.replace(Regex("[/\\\\:*?\"<>|]"), "_")
            val stageDir = File(appContext.cacheDir, "chunked_outbound").apply { mkdirs() }
            val outFile = File(stageDir, safeName)
            appContext.contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(outFile).use { output ->
                    input.copyTo(output, bufferSize = 64 * 1024)
                }
            } ?: return null
            outFile
        }.getOrNull()
    }

    fun shareFolderTreeToMac(treeUri: Uri) {
        val mac = sessionManager.activeMac ?: run {
            pendingShareFolders.add(treeUri)
            wakeAndReconnectIfNeeded()
            return
        }
        val sender = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" }
        transferCoordinator.sendAndroidFolderTree(
            context = appContext,
            treeUri = treeUri,
            peerName = mac.name,
            peerHost = sessionManager.activePeerHost,
            senderLabel = sender
        )
    }

    fun shareTextOrUrlToMac(raw: String) {
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || !sessionManager.isConnected) return
        if (trimmed.startsWith("https://") || trimmed.startsWith("http://")) {
            sessionManager.send(WireProtocol.MessageType.URL_SHARE, UrlSharePayload(trimmed, null))
            flashNotice("Link opened on Mac")
        } else {
            sessionManager.send(WireProtocol.MessageType.TEXT_SHARE, TextSharePayload(trimmed, null))
            flashNotice("Text copied to Mac clipboard")
        }
    }

    fun acceptInboundTransfer(job: TransferJob) {
        transferCoordinator.acceptInboundSession(job.sessionId)
    }

    fun declineInboundTransfer(job: TransferJob) {
        transferCoordinator.declineInboundSession(job.sessionId)
    }

    fun retryTransfer(job: TransferJob) {
        if (!job.canRetry) return
        val mac = sessionManager.activeMac ?: return
        val sender = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" }
        transferCoordinator.startOutboundSources(job.retrySources, mac.name, sessionManager.activePeerHost, sender)
    }

    fun cancelTransfer(job: TransferJob) {
        transferCoordinator.cancelSession(job.sessionId)
    }

    fun cancelTransferById(sessionId: String) {
        transferCoordinator.cancelSession(sessionId)
    }

    fun sendNotificationPosted(payload: NotificationPostPayload) {
        if (_settings.value.notificationSyncEnabled && sessionManager.isConnected) {
            sessionManager.send(WireProtocol.MessageType.NOTIFICATION_POST, payload)
        }
    }

    fun sendNotificationDismissed(payload: NotificationDismissPayload) {
        if (_settings.value.notificationSyncEnabled && sessionManager.isConnected) {
            sessionManager.send(WireProtocol.MessageType.NOTIFICATION_DISMISS, payload)
        }
    }

    fun sendSmsReceived(payload: SmsEventPayload) {
        if (_settings.value.smsSyncEnabled && sessionManager.isConnected) {
            sessionManager.send(WireProtocol.MessageType.SMS_EVENT, payload)
        }
    }

    fun broadcastPresenceNow() {
        discoveryMonitor.broadcastNow()
        wakeAndReconnectIfNeeded()
    }

    @Suppress("DEPRECATION")
    private fun detectTransportLabel(isUsb: Boolean, isP2p: Boolean): String {
        if (isUsb) return "USB"
        if (isP2p) return "Wi-Fi Direct"
        try {
            val ifaces = NetworkInterface.getNetworkInterfaces()
            while (ifaces != null && ifaces.hasMoreElements()) {
                val iface = ifaces.nextElement()
                if (iface.isUp && !iface.isLoopback && (iface.name.startsWith("ap") || iface.name.contains("swlan"))) {
                    if (iface.inetAddresses.toList().any { it is Inet4Address && InputGuard.isLocalPeerIpv4(it.hostAddress.orEmpty()) }) {
                        return "Hotspot"
                    }
                }
            }
            val freq = wifiManager?.connectionInfo?.frequency ?: 0
            if (freq >= 4900) return "Wi-Fi 5GHz"
            if (freq in 2400..2500) return "Wi-Fi 2.4GHz"
        } catch (_: Exception) {
        }
        return "Wi-Fi"
    }

    fun updateSettings(transform: (AppSettings) -> AppSettings) {
        val next = transform(_settings.value)
        _settings.value = next
        clipboardBridge.syncEnabled = next.clipboardSyncEnabled
        clipboardBridge.imageSyncEnabled = next.clipboardImageSyncEnabled
        saveSettings(next)
    }

    private fun loadSettings(): AppSettings {
        val themeName = prefs.getString("theme_pref", ThemePreference.OBSIDIAN_DARK.name)
        val theme = ThemePreference.entries.firstOrNull { it.name == themeName } ?: ThemePreference.OBSIDIAN_DARK
        return AppSettings(
            backgroundListenerEnabled = prefs.getBoolean("bg_listener", true),
            autoReconnectEnabled = prefs.getBoolean("auto_reconnect", true),
            autoAcceptTrustedEnabled = prefs.getBoolean("auto_accept_trusted", true),
            wifiDirectFallbackEnabled = prefs.getBoolean("wifi_direct_p2p", true),
            autoOpenReceivedEnabled = prefs.getBoolean("auto_open_received", true),
            clipboardSyncEnabled = prefs.getBoolean("clipboard_sync", true),
            clipboardImageSyncEnabled = prefs.getBoolean("clipboard_img_sync", true),
            notificationSyncEnabled = prefs.getBoolean("notif_sync", true),
            callSyncEnabled = prefs.getBoolean("call_sync", true),
            smsSyncEnabled = prefs.getBoolean("sms_sync", true),
            batterySyncEnabled = prefs.getBoolean("battery_sync", true),
            themePreference = theme
        )
    }

    private fun saveSettings(s: AppSettings) {
        prefs.edit()
            .putBoolean("bg_listener", s.backgroundListenerEnabled)
            .putBoolean("auto_reconnect", s.autoReconnectEnabled)
            .putBoolean("auto_accept_trusted", s.autoAcceptTrustedEnabled)
            .putBoolean("wifi_direct_p2p", s.wifiDirectFallbackEnabled)
            .putBoolean("auto_open_received", s.autoOpenReceivedEnabled)
            .putBoolean("clipboard_sync", s.clipboardSyncEnabled)
            .putBoolean("clipboard_img_sync", s.clipboardImageSyncEnabled)
            .putBoolean("notif_sync", s.notificationSyncEnabled)
            .putBoolean("call_sync", s.callSyncEnabled)
            .putBoolean("sms_sync", s.smsSyncEnabled)
            .putBoolean("battery_sync", s.batterySyncEnabled)
            .putString("theme_pref", s.themePreference.name)
            .apply()
    }

    fun openWhatsNew() {
        _showWhatsNew.value = true
    }

    fun dismissWhatsNew() {
        WhatsNewVersionStore.markSeen(prefs, CURRENT_RELEASE_VERSION)
        _showWhatsNew.value = false
    }

    companion object {
        private const val KEY_LAST_SEEN_VERSION = WhatsNewVersionStore.KEY_LAST_SEEN_VERSION
        private const val CURRENT_RELEASE_VERSION = WhatsNewVersionStore.CURRENT_VERSION
        val RECONNECT_BACKOFF_MS: LongArray = longArrayOf(2_000L, 4_000L, 8_000L, 20_000L, 60_000L)
        private val BACKGROUND_TELEMETRY_V2_TYPES: Set<String> = setOf(
            MessageTypes.BATTERY_STATUS,
            MessageTypes.DND_STATE,
            MessageTypes.STORAGE_STATUS_RESPONSE,
            MessageTypes.NETWORK_ENDPOINTS,
            MessageTypes.NOTIFICATION_POST,
            MessageTypes.NOTIFICATION_DISMISS,
            MessageTypes.MEDIA_STATE,
            MessageTypes.MIRROR_STATUS,
            MessageTypes.PROXIMITY_LOCK_STATUS
        )
    }
}
