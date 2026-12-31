package com.macconnect.app.service

import android.content.Context
import android.os.Build
import android.util.Log
import com.droidlink.app.audio.ReverseAudioPlayer
import com.droidlink.app.automation.ContextAutomationEngine
import com.droidlink.app.backup.ScheduledBackupModule
import com.droidlink.app.communication.NotificationSyncModule
import com.droidlink.app.communication.SmsAndCallModule
import com.droidlink.app.connection.AndroidConnectionState
import com.droidlink.app.connection.AutoReconnectEngine
import com.droidlink.app.control.FindMyMacModule
import com.droidlink.app.control.FindMyPhoneModule
import com.droidlink.app.control.MediaAndRemoteModule
import com.droidlink.app.diagnostics.DiagnosticsHealthModule
import com.droidlink.app.diagnostics.DiagnosticsTelemetrySnapshot
import com.droidlink.app.display.MacRemoteDesktopModule
import com.droidlink.app.display.SidecarDisplayModule
import com.droidlink.app.input.UniversalControlReceiver
import com.droidlink.app.input.VoiceDictationSender
import com.droidlink.app.input.WirelessTrackpadClient
import com.droidlink.app.installer.WirelessApkInstallerModule
import com.droidlink.app.mirror.DroidLinkAccessibilityService
import com.droidlink.app.mirror.SingleAppMirrorLauncher
import com.droidlink.app.mirror.ZeroAdbMirrorModule
import com.droidlink.app.network.MultiNetworkTransportManager
import com.droidlink.app.ocr.OnDeviceOcrModule
import com.droidlink.app.pairing.DeviceTrustStore
import com.droidlink.app.pairing.NearbyMacDiscoveryManager
import com.droidlink.app.pairing.PairedMacRecord
import com.droidlink.app.power.EcoPowerCoordinator
import com.droidlink.app.power.EcoPowerPolicy
import com.droidlink.app.productivity.ContinuityV3Module
import com.droidlink.app.productivity.QuickNotesModule
import com.droidlink.app.productivity.SmartOtpAndHandoffModule
import com.droidlink.app.productivity.db.DroidLinkProductivityDatabase
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.HostProfileSyncPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.proximity.BleProximityEngine
import com.droidlink.app.proximity.InstantHotspotController
import com.droidlink.app.proximity.ProximityAutoLockModule
import com.droidlink.app.proximity.ProximityHandoffPayloadDescriptor
import com.droidlink.app.proximity.ProximityPeerCandidate
import com.droidlink.app.scanner.DocumentScannerModule
import com.droidlink.app.security.PrivacyShieldEngine
import com.droidlink.app.security.RemoteAuthChallengeHandler
import com.droidlink.app.sync.OfflineQueueEngine
import com.droidlink.app.system.SystemSyncModule
import com.droidlink.app.system.VirtualAvBridge
import com.droidlink.app.transfer.BandwidthQosController
import com.droidlink.app.transfer.ClipboardHistoryModule
import com.droidlink.app.transfer.FileAndFolderSyncModule
import com.droidlink.app.transfer.ParallelChunkedTransferEngine
import com.droidlink.app.transfer.ScreenshotAutoPushModule
import com.droidlink.app.transfer.db.TransferDatabase
import com.droidlink.app.transfer.db.TransferHistoryRepository
import com.droidlink.app.ui.MacroDeckViewModel
import com.droidlink.app.update.GitHubAppUpdater
import com.droidlink.app.vfs.AndroidVfsModule
import com.droidlink.app.webcam.CameraXWebcamHardwareAdapter
import com.droidlink.app.webcam.WebcamLiveControlHandler
import com.macconnect.app.network.PeerSessionManager
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.security.TrustedMacDevice
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import kotlinx.serialization.KSerializer

/**
 * Bridges DroidLink v3.0.0 feature modules (Zero-ADB Screen Mirroring, Encrypted Virtual Webcam,
 * Wireless Trackpad, Reverse Audio, Native Virtual Mic, BLE Proximity Auto-Lock, BLE Chipkao-Transfer,
 * Parallel Multi-Stream Chunked Transfer with Room DB, Multi-Host Profiles, FastQRScanner,
 * and AutoReconnectEngine) onto the mutual-TLS 1.3 core.
 */
class DroidLinkV2Bridge(
    context: Context,
    private val identityStore: IdentityStore,
    private val sessionManager: PeerSessionManager,
    private val activeMacHostProvider: () -> String?,
    private val activeProximityPayloadProvider: () -> ProximityHandoffPayloadDescriptor = {
        ProximityHandoffPayloadDescriptor(
            kind = "clipboard",
            summaryTitle = "Active Clipboard / Share Payload"
        )
    },
    private val onProximityWifiHandoff: (peerDeviceId: String, payloadKind: String) -> Unit = { _, _ -> }
) {
    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    val trustStore = DeviceTrustStore(appContext)
    val discoveryManager = NearbyMacDiscoveryManager(appContext)
    val transferDatabase: TransferDatabase = TransferDatabase.getInstance(appContext)
    val transferHistoryRepository = TransferHistoryRepository(transferDatabase.transferHistoryDao())
    val productivityDatabase: DroidLinkProductivityDatabase = DroidLinkProductivityDatabase.getInstance(appContext)

    val reconnectEngine = AutoReconnectEngine(
        context = appContext,
        localDeviceId = identityStore.localDeviceId,
        localDeviceName = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" },
        localCertFingerprint = identityStore.certificateFingerprint,
        localCertPem = buildCertificatePem(identityStore),
        trustStore = trustStore,
        discoveryManager = discoveryManager,
        keyManagersProvider = { arrayOf(identityStore.createKeyManager()) }
    )

    private val _lastTransportError = MutableStateFlow<String?>(null)
    val lastTransportError: StateFlow<String?> = _lastTransportError.asStateFlow()

    @Volatile
    var onTransportDropped: ((type: String, reason: String) -> Unit)? = null

    val router = object : com.droidlink.app.protocol.DroidLinkTransportRouter {
        override val localDeviceId: String
            get() = identityStore.localDeviceId

        override suspend fun <T> send(
            type: String,
            payload: T,
            serializer: KSerializer<T>,
            targetDeviceId: String?
        ) {
            if (reconnectEngine.state.value is AndroidConnectionState.Connected) {
                _lastTransportError.value = null
                reconnectEngine.send(type, payload, serializer, targetDeviceId)
                return
            }
            if (sessionManager.isConnected) {
                _lastTransportError.value = null
                val frame = ProtocolCodec.encodeEnvelope(
                    type = type,
                    deviceId = localDeviceId,
                    targetDeviceId = targetDeviceId,
                    payload = payload,
                    serializer = serializer
                )
                sessionManager.sendRawJson(frame, targetDeviceId)
                return
            }
            val msg = "Not connected to Mac — action not sent"
            Log.w("DroidLinkV2Bridge", "$msg (dropped V2 envelope type=$type target=${targetDeviceId ?: "active"})")
            _lastTransportError.value = msg
            onTransportDropped?.invoke(type, msg)
        }
    }

    private fun resolveMacHost(): String? {
        val v2State = reconnectEngine.state.value
        if (v2State is AndroidConnectionState.Connected) {
            return v2State.endpoint.substringBefore(':')
        }
        return activeMacHostProvider()
    }

    /**
     * Returns ordered candidate Mac host IPs ranked strictly across the 4 Zero-Dev transports
     * (USB Tethering -> Direct Wi-Fi/Hotspot -> Mesh VPN -> P2P STUN/ICE) so data/media streams
     * immediately fall back from unavailable 127.0.0.1 ADB tunnels to direct LAN/VPN/USB IPs.
     */
    fun resolveMacCandidateHosts(): List<String> {
        val candidates = linkedSetOf<String>()
        resolveMacHost()?.trim()?.takeIf { it.isNotBlank() }?.let { candidates.add(it) }
        activeMacHostProvider()?.trim()?.takeIf { it.isNotBlank() }?.let { candidates.add(it) }
        sessionManager.activeMac?.lastKnownIp?.trim()?.takeIf { it.isNotBlank() }?.let { candidates.add(it) }
        discoveryManager.nearbyMacs.value.forEach { mac ->
            mac.ips.forEach { ip -> if (ip.isNotBlank()) candidates.add(ip.trim()) }
        }
        identityStore.loadTrustedDevices().forEach { mac ->
            mac.lastKnownIp?.trim()?.takeIf { it.isNotBlank() }?.let { candidates.add(it) }
        }
        return multiNetwork.rankedPeerHosts(candidates.toList())
            .filter { privacyShield.isHostPermitted(it) }
    }

    private val mTlsSocketFactoryProvider: () -> javax.net.ssl.SSLSocketFactory = {
        identityStore.createSslContext(requireAlreadyTrusted = true).first.socketFactory
    }

    private val mTlsServerSocketFactoryProvider: () -> javax.net.ssl.SSLServerSocketFactory = {
        identityStore.createSslContext(requireAlreadyTrusted = true).first.serverSocketFactory
    }

    val notificationSync = NotificationSyncModule(appContext, router)
    val smsAndCall = SmsAndCallModule(appContext, router)
    val mediaAndRemote = MediaAndRemoteModule(appContext, router)
    val findMyPhone = FindMyPhoneModule(appContext, router)
    val clipboardHistory = ClipboardHistoryModule(appContext, router)
    val fileAndFolderSync = FileAndFolderSyncModule(
        context = appContext,
        router = router,
        macHostProvider = { resolveMacHost() },
        socketFactoryProvider = mTlsSocketFactoryProvider,
        fallbackHostsProvider = { resolveMacCandidateHosts() }
    )
    val systemSync = SystemSyncModule(appContext, router)
    val virtualAvBridge = VirtualAvBridge(
        context = appContext,
        router = router,
        macHostProvider = { resolveMacHost() },
        sslSocketFactoryProvider = mTlsSocketFactoryProvider,
        fallbackHostsProvider = { resolveMacCandidateHosts() }
    )
    val zeroAdbMirror = ZeroAdbMirrorModule(
        context = appContext,
        router = router,
        macHostsProvider = { resolveMacCandidateHosts() }
    )
    val multiNetwork = MultiNetworkTransportManager(
        context = appContext,
        router = router
    )
    val bleProximity = BleProximityEngine(
        context = appContext,
        localFingerprintProvider = { identityStore.certificateFingerprint },
        pairedPeersProvider = {
            identityStore.loadTrustedDevices().map { mac ->
                ProximityPeerCandidate(
                    deviceId = mac.deviceId,
                    displayName = mac.displayLabel,
                    certFingerprint = mac.certFingerprint
                )
            }
        },
        activePayloadProvider = activeProximityPayloadProvider,
        router = router,
        onExecuteWifiHandoff = onProximityWifiHandoff
    )
    val parallelChunkedTransfer = ParallelChunkedTransferEngine(
        context = appContext,
        repository = transferHistoryRepository,
        router = router,
        sslSocketFactoryProvider = mTlsSocketFactoryProvider,
        sslServerSocketFactoryProvider = mTlsServerSocketFactoryProvider,
        peerHostProvider = { resolveMacHost() },
        fallbackHostsProvider = { resolveMacCandidateHosts() }
    )

    val trackpadClient = WirelessTrackpadClient(
        router = router,
        macHostProvider = { resolveMacHost() }
    )
    val reverseAudioPlayer = ReverseAudioPlayer(
        context = appContext,
        router = router
    )
    val proximityAutoLock = ProximityAutoLockModule(
        context = appContext,
        router = router,
        localFingerprintProvider = { identityStore.certificateFingerprint },
        activePeerFingerprintProvider = {
            sessionManager.activeMac?.certFingerprint
                ?: identityStore.loadTrustedDevices().firstOrNull()?.certFingerprint
        }
    )

    val findMyMac = FindMyMacModule(router = router)
    val screenshotAutoPush = ScreenshotAutoPushModule(
        context = appContext,
        router = router,
        onPushFullScreenshotFile = { file, mimeType ->
            val peer = sessionManager.activeMac
            val sender = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" }
            parallelChunkedTransfer.startOutboundFile(
                file = file,
                mimeType = mimeType,
                peerDeviceId = peer?.deviceId.orEmpty(),
                peerName = peer?.displayLabel ?: "Mac",
                senderName = sender
            )
        }
    )
    val quickNotes = QuickNotesModule(context = appContext, router = router)
    val macroDeck = MacroDeckViewModel(context = appContext, router = router)
    val continuityV3 = ContinuityV3Module(
        context = appContext,
        router = router,
        onAutoDndToggle = { enabled -> systemSync.setMacDnd(enabled) }
    )
    val scheduledBackup = ScheduledBackupModule(
        context = appContext,
        router = router,
        uploadViaChunkedEngine = { file, mimeType, relativePath ->
            val host = resolveMacHost()
            if (host.isNullOrBlank()) {
                false
            } else {
                val peer = sessionManager.activeMac
                val sender = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" }
                parallelChunkedTransfer.startOutboundFile(
                    file = file,
                    mimeType = mimeType,
                    peerDeviceId = peer?.deviceId.orEmpty(),
                    peerName = peer?.displayLabel ?: "Mac",
                    senderName = sender,
                    relativePath = relativePath
                )
                true
            }
        }
    )

    val offlineQueue = OfflineQueueEngine(
        dao = productivityDatabase.offlineQueueDao(),
        router = router,
        onDeliverQueuedFile = { file, _, mimeType, _, targetDeviceId ->
            val host = resolveMacHost()
            if (host.isNullOrBlank() || !file.exists()) {
                false
            } else {
                val peer = targetDeviceId?.let { identityStore.findTrustedById(it) } ?: sessionManager.activeMac
                val sender = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" }
                parallelChunkedTransfer.startOutboundFile(
                    file = file,
                    mimeType = mimeType,
                    peerDeviceId = peer?.deviceId.orEmpty(),
                    peerName = peer?.displayLabel ?: "Mac",
                    senderName = sender
                )
                true
            }
        }
    )

    val privacyShield = PrivacyShieldEngine(
        context = appContext,
        router = router,
        auditLogDao = productivityDatabase.securityAuditLogDao(),
        onRevokeTrustStores = { deviceId -> revokeDeviceFromBothTrustStores(deviceId) },
        onTerminateActiveSession = { deviceId, _ -> sessionManager.disconnectMac(deviceId) }
    )

    val smartOtpAndHandoff = SmartOtpAndHandoffModule(
        context = appContext,
        router = router,
        isConnectedProvider = { sessionManager.isConnected },
        offlineQueueEngineProvider = { offlineQueue },
        onSensitiveOtpBridged = { contentHash, ttlMs ->
            privacyShield.scheduleSensitiveClipboardAutoExpire(
                contentHash = contentHash,
                ttlMs = ttlMs,
                onExpired = { clipboardHistory.removeHistoryEntriesMatchingHash(contentHash) }
            )
        }
    )

    val ecoPower = EcoPowerCoordinator(
        context = appContext,
        router = router,
        onPolicyApplied = { policy -> applyEcoPowerPolicy(policy) }
    )

    val diagnostics = DiagnosticsHealthModule(
        context = appContext,
        router = router,
        telemetryProvider = { buildDiagnosticsTelemetry() }
    )

    val vfsModule = AndroidVfsModule(
        context = appContext,
        router = router,
        biometricGate = privacyShield.remoteFileBiometricGate
    )

    val wirelessApkInstaller = WirelessApkInstallerModule(
        context = appContext,
        router = router,
        resolveTransferredFile = { transferId ->
            transferHistoryRepository.getById(transferId)?.localPath
                ?.takeIf { it.isNotBlank() }
                ?.let { java.io.File(it) }
                ?.takeIf { it.exists() }
        }
    )

    val onDeviceOcr = OnDeviceOcrModule(
        context = appContext,
        router = router
    )

    val universalControlReceiver = UniversalControlReceiver(
        context = appContext,
        router = router,
        onCrossEdgeClipboardSync = {
            clipboardHistory.pushCurrentClipboardToMac(force = false)
        }
    )

    val sidecarDisplay = SidecarDisplayModule(
        context = appContext,
        router = router,
        socketFactoryProvider = mTlsSocketFactoryProvider,
        macHostsProvider = { resolveMacCandidateHosts() }
    )

    val macRemoteDesktop = MacRemoteDesktopModule(
        context = appContext,
        router = router,
        socketFactoryProvider = mTlsSocketFactoryProvider,
        macHostsProvider = { resolveMacCandidateHosts() },
        reverseAudioPlayer = reverseAudioPlayer,
        onAuditEvent = { eventType, actor, details ->
            privacyShield.recordAuditEvent(
                eventType = eventType,
                actor = actor,
                details = details
            )
        }
    )

    val instantHotspot = InstantHotspotController(
        context = appContext,
        localFingerprintProvider = { identityStore.certificateFingerprint },
        pairedPeersProvider = {
            identityStore.loadTrustedDevices().map { mac ->
                ProximityPeerCandidate(
                    deviceId = mac.deviceId,
                    displayName = mac.displayLabel,
                    certFingerprint = mac.certFingerprint
                )
            }
        },
        router = router,
        onRequestBleWindow = { durationMs ->
            bleProximity.requestOnDemandHotspotWindow(durationMs)
        }
    )

    val documentScanner = DocumentScannerModule(
        context = appContext,
        router = router,
        onStreamFileToMac = { file, mimeType, targetDeviceId, transferId ->
            val peer = targetDeviceId.takeIf { it.isNotBlank() }?.let { identityStore.findTrustedById(it) }
                ?: sessionManager.activeMac
            val sender = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" }
            parallelChunkedTransfer.startOutboundFile(
                file = file,
                mimeType = mimeType,
                peerDeviceId = peer?.deviceId.orEmpty(),
                peerName = peer?.displayLabel ?: "Mac",
                senderName = sender,
                existingTransferId = transferId
            )
        }
    )

    val contextAutomation = ContextAutomationEngine(
        context = appContext,
        router = router,
        isAndroidDndActiveProvider = { systemSync.isLocalDndEnabled() },
        onApplyDnd = { enabled, mode -> systemSync.applyExternalDnd(enabled, mode) }
    )

    val bandwidthQos = BandwidthQosController()

    val webcamLiveControl = WebcamLiveControlHandler(
        router = router,
        adapter = CameraXWebcamHardwareAdapter(
            streamerProvider = { virtualAvBridge.getCameraStreamer() },
            onStateSynced = { state ->
                virtualAvBridge.syncLiveControlUiState(
                    lensWire = state.activeLens.wireValue,
                    zoomRatio = state.zoomRatio,
                    torchEnabled = state.torchEnabled
                )
            }
        )
    )

    val voiceDictation = VoiceDictationSender(
        context = appContext,
        router = router
    )

    val remoteAuth = RemoteAuthChallengeHandler(
        context = appContext,
        router = router,
        privateKeyProvider = { identityStore.createKeyManager().getPrivateKey(null) },
        certificateFingerprintProvider = { identityStore.certificateFingerprint },
        onAuditEvent = { eventType, actor, details ->
            privacyShield.recordAuditEvent(
                eventType = eventType,
                actor = actor,
                details = details
            )
        }
    )

    val singleAppMirrorLauncher = SingleAppMirrorLauncher(
        context = appContext,
        router = router,
        isSensitivePackage = { pkg -> privacyShield.isSensitivePackage(pkg) },
        onRequestMirrorSession = { cfg, requestedBy ->
            zeroAdbMirror.requestMirrorFromSingleApp(
                config = cfg,
                requestedByDeviceId = requestedBy
            )
        },
        onAuditEvent = { eventType, actor, details ->
            privacyShield.recordAuditEvent(
                eventType = eventType,
                actor = actor,
                details = details
            )
        }
    )

    val githubUpdater = GitHubAppUpdater(
        context = appContext,
        lanOnlyStrictModeProvider = { privacyShield.state.value.lanOnlyStrictMode },
        onAuditEvent = { eventType, actor, details ->
            privacyShield.recordAuditEvent(
                eventType = eventType,
                actor = actor,
                details = details
            )
        }
    )

    private val modules: List<DroidLinkFeatureModule> = listOf(
        notificationSync,
        smsAndCall,
        mediaAndRemote,
        findMyPhone,
        findMyMac,
        clipboardHistory,
        fileAndFolderSync,
        systemSync,
        virtualAvBridge,
        zeroAdbMirror,
        multiNetwork,
        bleProximity,
        parallelChunkedTransfer,
        trackpadClient,
        reverseAudioPlayer,
        proximityAutoLock,
        screenshotAutoPush,
        quickNotes,
        continuityV3,
        scheduledBackup,
        ecoPower,
        privacyShield,
        smartOtpAndHandoff,
        diagnostics,
        vfsModule,
        wirelessApkInstaller,
        onDeviceOcr,
        universalControlReceiver,
        sidecarDisplay,
        macRemoteDesktop,
        instantHotspot,
        documentScanner,
        contextAutomation,
        webcamLiveControl,
        remoteAuth,
        singleAppMirrorLauncher,
        macroDeck
    )

    @Volatile
    private var started = false

    @Volatile
    private var cachedPendingOfflineCount = 0

    init {
        multiNetwork.lanOnlyStrictModeProvider = { privacyShield.state.value.lanOnlyStrictMode }
        modules.forEach { reconnectEngine.registerModule(it) }
        sessionManager.isHostAllowedPolicy = { host -> privacyShield.isHostPermitted(host) }
        clipboardHistory.shouldBlockClipboardForPrivacy = { privacyShield.shouldBlockClipboardSync() }
        clipboardHistory.onScheduleAutoExpire = { hash, onExpired ->
            privacyShield.scheduleSensitiveClipboardAutoExpire(contentHash = hash, onExpired = onExpired)
        }
        notificationSync.onNotificationContentObserved = { sender, appName, body ->
            continuityV3.inspectNotificationForOtp(sender = sender, appName = appName, body = body)
            smartOtpAndHandoff.onIncomingSms(sender = "$appName · $sender", body = body)
        }
        smsAndCall.onIncomingSmsObserved = { sender, body ->
            smartOtpAndHandoff.onIncomingSms(sender = sender, body = body)
        }
        smsAndCall.onCallStateObserved = { call ->
            contextAutomation.onCallStateObserved(call)
            val callActive = call.state == "ringing" || call.state == "offhook"
            bandwidthQos.setPhoneCallActive(callActive)
        }
        parallelChunkedTransfer.bandwidthQosController = bandwidthQos
        scope.launch {
            virtualAvBridge.isStreaming.collect { streaming ->
                bandwidthQos.setWebcamStreamActive(streaming)
            }
        }
        scope.launch {
            combine(
                zeroAdbMirror.streamState,
                macRemoteDesktop.state,
                sidecarDisplay.state
            ) { mirrorSt, remoteSt, sidecarSt ->
                mirrorSt.isActive || remoteSt.active || remoteSt.connecting || sidecarSt.active
            }.collect { anyDisplayStreamActive ->
                bandwidthQos.setScreenMirrorActive(anyDisplayStreamActive)
            }
        }
        scope.launch {
            contextAutomation.state.collect { autoState ->
                bandwidthQos.setConferenceCallActive(autoState.conferenceDndCurrentlyActive)
            }
        }
        systemSync.onBatteryObserved = { levelPercent, isCharging, isPowerSave ->
            contextAutomation.onBatteryObserved(levelPercent, isCharging, isPowerSave)
        }
        bleProximity.onVerifiedPeerRssi = { _, rssiDbm, nowMs ->
            proximityAutoLock.onLocalBleRssiSample(rssiDbm)
            ecoPower.onPeerBleRssiObserved(rssiDbm, nowMs)
        }
        bleProximity.onInstantHotspotWindowRequested = {
            instantHotspot.armOnDemandGattServer()
        }
        DroidLinkAccessibilityService.onForegroundPackageChanged = { pkg ->
            privacyShield.onForegroundPackageChanged(pkg)
        }
        DroidLinkAccessibilityService.onBackgroundClipboardCopyHint = { _ ->
            clipboardHistory.onAccessibilityCopyTrigger()
        }
        DroidLinkAccessibilityService.onBrowserUrlObserved = { url, _ ->
            smartOtpAndHandoff.onActiveBrowserUrlObserved(url)
        }
        clipboardHistory.onServeLocalFileHandle = { file, handle, transferId ->
            val peer = sessionManager.activeMac
            val sender = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" }
            parallelChunkedTransfer.startOutboundFile(
                file = file,
                mimeType = handle.mimeType,
                peerDeviceId = peer?.deviceId.orEmpty(),
                peerName = peer?.displayLabel ?: "Mac",
                senderName = sender,
                existingTransferId = transferId
            )
        }
        parallelChunkedTransfer.onInboundFileCompleted = { transferId, file, _ ->
            wirelessApkInstaller.onFileTransferCompleted(transferId, file)
            documentScanner.registerIncomingMarkupFile(file)
        }
        scope.launch {
            offlineQueue.observePendingCount().collect { count ->
                cachedPendingOfflineCount = count
            }
        }
        scope.launch {
            privacyShield.state.collect { shieldState ->
                githubUpdater.onStrictModeChanged(shieldState.lanOnlyStrictMode)
            }
        }
        syncTrustedFromIdentityStore()
    }

    fun start() {
        if (started) return
        started = true
        syncTrustedFromIdentityStore()
        multiNetwork.refreshLocalInterfaces(publishToPeer = true)
        // PeerSessionManager + DiscoveryMonitor own the single control WebSocket and UDP/NSD discovery;
        // do not start the separate v2 AutoReconnectEngine here or it competes on port 47921/47923 ([FIX-2]).
        ecoPower.startMonitoring()
        smsAndCall.startMonitoring()
        systemSync.startMonitoring()
        parallelChunkedTransfer.startServer()
        bleProximity.start()
        // Strictly gate media, MediaStore, and clipboard observers on live Mac connection ([OPT-3], [OPT-6], [FIX-5])
        onConnectionStateChanged(
            connected = sessionManager.isConnected,
            activeDeviceId = sessionManager.activeMac?.deviceId
        )
    }

    fun stop() {
        if (!started) return
        started = false
        ecoPower.stopMonitoring()
        smsAndCall.stopMonitoring()
        mediaAndRemote.stopMediaObserver()
        clipboardHistory.stopMonitoring()
        fileAndFolderSync.stopAutoPhotoBackupObserver()
        systemSync.stopMonitoring()
        screenshotAutoPush.stopMonitoring()
        virtualAvBridge.stopStreaming(notifyMac = false)
        zeroAdbMirror.stopMirroring()
        multiNetwork.release()
        continuityV3.stopAll()
        trackpadClient.stopSession(notifyMac = false)
        universalControlReceiver.onDisconnected()
        sidecarDisplay.stopSession(notifyMac = false)
        macRemoteDesktop.stopSession(notifyMac = false)
        voiceDictation.onDisconnected()
        bandwidthQos.clearAllAutomaticSignals()
        reverseAudioPlayer.stopStreaming(notifyMac = false)
        findMyPhone.stopRinging(notifyMac = false)
        instantHotspot.stopAll()
        bleProximity.stop()
        parallelChunkedTransfer.stopServer()
        githubUpdater.cancelDownload()
        reconnectEngine.stop()
    }

    /**
     * `[OPT-3]` `[OPT-6]` `[FEAT-12]` `[FEAT-19]` Synchronizes all background observers,
     * Eco Power state, and offline queue delivery with live Mac session state.
     */
    fun onConnectionStateChanged(connected: Boolean, activeDeviceId: String?) {
        ecoPower.updateConnectionState(connected)
        val allowObservers = connected && ecoPower.policy.value.backgroundObserversEnabled
        mediaAndRemote.onConnectionStateChanged(allowObservers)
        fileAndFolderSync.onConnectionStateChanged(allowObservers)
        screenshotAutoPush.onConnectionStateChanged(allowObservers)
        clipboardHistory.onConnectionStateChanged(connected && ecoPower.policy.value.clipboardBackgroundSyncEnabled)
        if (connected) {
            offlineQueue.onPeerReconnected(activeDeviceId)
            privacyShield.recordAuditEvent(
                eventType = "SESSION_CONNECTED",
                actor = activeDeviceId ?: "mac_peer",
                details = "Authenticated mTLS session active"
            )
        } else {
            universalControlReceiver.onDisconnected()
            sidecarDisplay.stopSession(notifyMac = false)
            macRemoteDesktop.stopSession(notifyMac = false)
            voiceDictation.onDisconnected()
            bandwidthQos.clearAllAutomaticSignals()
        }
    }

    private fun applyEcoPowerPolicy(policy: EcoPowerPolicy) {
        bleProximity.applyPowerMode(policy.blePowerMode)
        sessionManager.updateHeartbeatPolicy(
            intervalMs = policy.websocketPingIntervalMs,
            timeoutMs = policy.websocketPongTimeoutMs
        )
        reconnectEngine.updateHeartbeatInterval(policy.websocketPingIntervalMs)
        clipboardHistory.autoSyncEnabled = policy.clipboardBackgroundSyncEnabled
        val connected = sessionManager.isConnected
        val allowObservers = connected && policy.backgroundObserversEnabled
        mediaAndRemote.onConnectionStateChanged(allowObservers)
        fileAndFolderSync.onConnectionStateChanged(allowObservers)
        screenshotAutoPush.onConnectionStateChanged(allowObservers)
        clipboardHistory.onConnectionStateChanged(connected && policy.clipboardBackgroundSyncEnabled)
    }

    private fun buildDiagnosticsTelemetry(): DiagnosticsTelemetrySnapshot {
        val activeMac = sessionManager.activeMac
        val powerPolicy = ecoPower.policy.value
        val transport = when {
            !sessionManager.isConnected -> "Disconnected"
            sessionManager.isActiveUsb -> "USB"
            else -> "Wi-Fi / LAN"
        }
        return DiagnosticsTelemetrySnapshot(
            transportMode = transport,
            mtlsVerified = sessionManager.isConnected && activeMac != null,
            peerFingerprintPrefix = activeMac?.certFingerprint?.take(12).orEmpty(),
            rttMs = sessionManager.lastMeasuredRttMs?.toDouble(),
            ecoPowerState = powerPolicy.state.wireValue,
            ecoPowerProfile = powerPolicy.profile.wireValue,
            bleActive = bleProximity.isBleActive.value,
            pendingOfflineQueueCount = cachedPendingOfflineCount
        )
    }

    fun syncTrustedFromIdentityStore() {
        val trusted = identityStore.loadTrustedDevices()
        val trustedIds = trusted.map { it.deviceId }.toSet()
        trustStore.pairedDevices.value.forEach { existing ->
            if (existing.deviceId !in trustedIds) {
                trustStore.unpair(existing.deviceId)
            }
        }
        trusted.forEach { mac ->
            val existingPem = trustStore.getDevice(mac.deviceId)?.certPem.orEmpty()
            val resolvedPem = mac.certDERBase64
                ?.takeIf { it.isNotBlank() }
                ?.let { IdentityStore.pemString(it) }
                ?.takeIf { it.isNotBlank() }
                ?: existingPem
            trustStore.upsertPairedDevice(
                PairedMacRecord(
                    deviceId = mac.deviceId,
                    deviceName = mac.name,
                    deviceModel = mac.model,
                    platform = "macos",
                    certFingerprint = mac.certFingerprint,
                    certPem = resolvedPem,
                    lastKnownIp = mac.lastKnownIp,
                    mdnsHostname = mac.mdnsHostname,
                    friendlyLabel = mac.friendlyLabel,
                    connectionPriority = mac.connectionPriority,
                    wsPort = mac.controlPort,
                    filePort = mac.transferPort,
                    pairedAtMs = mac.pairedAtMs,
                    lastConnectedAtMs = mac.lastSeenAtMs
                ),
                replaceMatchingName = false
            )
        }
    }

    fun revokeDeviceFromBothTrustStores(deviceId: String) {
        identityStore.revokeTrustedDevice(deviceId)
        trustStore.unpair(deviceId)
    }

    fun clearBothTrustStores() {
        identityStore.clearAllTrustedDevices()
        trustStore.clearAll()
    }

    fun syncPairedMacToIdentityStore(record: PairedMacRecord) {
        val normalizedFp = DeviceTrustStore.normalizeFingerprint(record.certFingerprint)
        if (normalizedFp.isEmpty()) return
        identityStore.saveTrustedDevice(
            TrustedMacDevice(
                deviceId = record.deviceId,
                name = record.deviceName,
                model = record.deviceModel,
                certFingerprint = normalizedFp,
                lastKnownIp = record.lastKnownIp,
                controlPort = record.wsPort,
                transferPort = record.filePort,
                pairedAtMs = record.pairedAtMs,
                lastSeenAtMs = record.lastConnectedAtMs ?: System.currentTimeMillis(),
                friendlyLabel = record.friendlyLabel,
                mdnsHostname = record.mdnsHostname,
                connectionPriority = record.connectionPriority,
                certDERBase64 = IdentityStore.derBase64FromPem(record.certPem)
            )
        )
    }

    fun broadcastHostProfileUpdate(mac: TrustedMacDevice) {
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.HOST_PROFILE_SYNC,
                    payload = HostProfileSyncPayload(
                        deviceId = mac.deviceId,
                        friendlyLabel = mac.displayLabel,
                        mdnsHostname = mac.mdnsHostname,
                        connectionPriority = mac.connectionPriority
                    ),
                    serializer = HostProfileSyncPayload.serializer(),
                    targetDeviceId = mac.deviceId
                )
            }
        }
    }

    /**
     * `[FIX-2]` Routes compact `dl2://` QR codes through the single unified `PeerSessionManager`
     * control plane instead of launching a competing `AutoReconnectEngine` WebSocket.
     */
    fun pairWithCompactQr(rawQr: String): Boolean {
        return sessionManager.pairViaUnifiedUri(rawQr)
    }

    private fun buildCertificatePem(store: IdentityStore): String {
        val b64 = android.util.Base64.encodeToString(store.certificate.encoded, android.util.Base64.NO_WRAP)
        val chunked = b64.chunked(64).joinToString("\n")
        return "-----BEGIN CERTIFICATE-----\n$chunked\n-----END CERTIFICATE-----"
    }

    fun dispatchRawEnvelope(rawJson: String) {
        val envelope = runCatching {
            ProtocolCodec.json.decodeFromString(RawWireEnvelope.serializer(), rawJson)
        }.onFailure { err ->
            Log.e("DroidLinkV2Bridge", "Failed to decode incoming V2 wire envelope: ${err.message}", err)
        }.getOrNull() ?: return

        scope.launch {
            for (module in modules) {
                if (envelope.type in module.handledTypes) {
                    runCatching { module.handle(envelope) }.onFailure { err ->
                        Log.e(
                            "DroidLinkV2Bridge",
                            "Module ${module::class.java.simpleName} failed handling V2 envelope type=${envelope.type}: ${err.message}",
                            err
                        )
                    }
                }
            }
        }
    }
}
