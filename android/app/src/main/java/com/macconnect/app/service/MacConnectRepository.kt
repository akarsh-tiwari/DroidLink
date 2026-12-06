package com.macconnect.app.service

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import com.macconnect.app.network.DiscoveredMacPeer
import com.macconnect.app.network.DiscoveryMonitor
import com.macconnect.app.network.NetworkStateMonitor
import com.macconnect.app.network.PeerSessionManager
import com.macconnect.app.network.PendingMacPairingPrompt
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
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.util.concurrent.ConcurrentLinkedQueue

enum class ThemePreference { PURE_AMOLED, SYSTEM_ADAPTIVE, LIGHT }

data class AppSettings(
    val backgroundListenerEnabled: Boolean = true,
    val autoReconnectEnabled: Boolean = true,
    val wifiDirectFallbackEnabled: Boolean = true,
    val autoOpenReceivedEnabled: Boolean = false,
    val clipboardSyncEnabled: Boolean = true,
    val clipboardImageSyncEnabled: Boolean = true,
    val notificationSyncEnabled: Boolean = true,
    val callSyncEnabled: Boolean = true,
    val smsSyncEnabled: Boolean = true,
    val batterySyncEnabled: Boolean = true,
    val themePreference: ThemePreference = ThemePreference.PURE_AMOLED
)

data class ConnectionUiState(
    val isConnected: Boolean = false,
    val activeMac: TrustedMacDevice? = null,
    val isUsbTransport: Boolean = false,
    val isP2pFallback: Boolean = false,
    val e2eeActive: Boolean = false,
    val peerHost: String = "",
    val rttLatencyMs: Int? = null,
    val controlPort: Int = WireProtocol.DEFAULT_CONTROL_PORT,
    val transferPort: Int = WireProtocol.DEFAULT_TRANSFER_PORT,
    val sleepingIdle: Boolean = true,
    val lastStatusError: String? = null
)

class MacConnectRepository(context: Context) {
    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences("macconnect_prefs", Context.MODE_PRIVATE)
    private val errorGuard = CoroutineExceptionHandler { _, _ -> }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO + errorGuard)

    val integrityReport: IntegrityReport = RuntimeIntegrityGuard.evaluate(appContext)
    val identityStore = IdentityStore.fromAndroidKeystore(appContext)
    val sessionManager = PeerSessionManager(identityStore = identityStore)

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

    private val _batteryStatus = MutableStateFlow<BatteryStatusPayload?>(null)
    val batteryStatus: StateFlow<BatteryStatusPayload?> = _batteryStatus.asStateFlow()

    private val pendingShareUris = ConcurrentLinkedQueue<List<Uri>>()
    private val pendingShareTexts = ConcurrentLinkedQueue<String>()

    val clipboardBridge = ClipboardBridge(appContext) { clipPayload ->
        if (_settings.value.clipboardSyncEnabled) {
            sessionManager.sendEncryptedClipboard(clipPayload)
        }
    }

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
        tryAutoConnectDiscoveredMac(peers)
    }

    private val networkMonitor = NetworkStateMonitor(appContext) { available, isP2p ->
        _connectionState.update { it.copy(isP2pFallback = isP2p, sleepingIdle = false) }
        bindListenersOnActiveNetwork()
        if (available) {
            wakeAndReconnectIfNeeded()
        }
    }

    @Volatile private var monitoringStarted = false
    @Volatile private var socketsBound = false

    init {
        clipboardBridge.syncEnabled = _settings.value.clipboardSyncEnabled
        clipboardBridge.imageSyncEnabled = _settings.value.clipboardImageSyncEnabled
        wireCallbacks()
    }

    private fun wireCallbacks() {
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

            override fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {
                // Release MulticastLock immediately on session connect to achieve ~0% idle battery draw
                discoveryMonitor.suspendMulticastBrowse()
                _trustedMacs.value = identityStore.loadTrustedDevices()
                _connectionState.update {
                    it.copy(
                        isConnected = true,
                        activeMac = mac,
                        isUsbTransport = isUsb,
                        e2eeActive = sessionManager.hasE2eeSessionKey,
                        peerHost = peerHost,
                        sleepingIdle = false,
                        lastStatusError = null
                    )
                }
                callAndSmsMonitor.currentBatterySnapshot()?.let { bat ->
                    if (_settings.value.batterySyncEnabled) {
                        sessionManager.send(WireProtocol.MessageType.BATTERY_STATUS, bat)
                    }
                }
                flushPendingZeroOpenShares()
            }

            override fun onMacDisconnected() {
                _connectionState.update {
                    it.copy(
                        isConnected = false,
                        activeMac = null,
                        isUsbTransport = false,
                        e2eeActive = false,
                        peerHost = "",
                        rttLatencyMs = null
                    )
                }
                if (networkMonitor.isLocalLinkAvailable) {
                    discoveryMonitor.resumeMulticastBrowse()
                }
            }

            override fun onPairingApprovalNeeded(prompt: PendingMacPairingPrompt) {
                _pendingPairingPrompt.value = prompt
            }

            override fun onPairingFailed(reason: String) {
                _connectionState.update { it.copy(lastStatusError = reason) }
            }

            override fun onLatencyMeasured(rttMs: Int) {
                _connectionState.update { it.copy(rttLatencyMs = rttMs) }
            }

            override fun onClipboardReceived(payload: ClipboardUpdatePayload) {
                if (_settings.value.clipboardSyncEnabled) {
                    scope.launch(Dispatchers.Main) {
                        clipboardBridge.applyRemoteClipboard(payload)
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
                transferCoordinator.handleInboundOffer(offer)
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
                    try {
                        val openIntent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        appContext.startActivity(openIntent)
                    } catch (_: Exception) {
                    }
                }
            }

            override fun onTextShared(payload: TextSharePayload) {
                scope.launch(Dispatchers.Main) {
                    val hash = WireProtocol.sha256Hex(payload.text.toByteArray())
                    clipboardBridge.applyRemoteClipboard(
                        ClipboardUpdatePayload(
                            clipId = "share",
                            mimeType = "text/plain",
                            contentHash = hash,
                            textContent = payload.text,
                            imageBase64 = null
                        )
                    )
                }
            }
        }
    }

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

        scope.launch {
            var backoff = 0
            while (monitoringStarted) {
                kotlinx.coroutines.delay(7_000L)
                if (!_settings.value.autoReconnectEnabled || sessionManager.isConnected) {
                    backoff = 0
                    continue
                }
                val macs = identityStore.loadTrustedDevices()
                _trustedMacs.value = macs
                if (macs.isEmpty()) continue
                if (!tryAutoConnectDiscoveredMac(_discoveredMacs.value)) {
                    backoff = (backoff + 1).coerceAtMost(6)
                    if (backoff <= 2 || backoff % 2 == 0) {
                        sessionManager.tryReconnectTrustedMac(macs.first())
                    }
                }
            }
        }
    }

    fun stopEngine() {
        monitoringStarted = false
        networkMonitor.stop()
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
            it.copy(isConnected = false, activeMac = null, sleepingIdle = true, rttLatencyMs = null)
        }
    }

    fun wakeAndReconnectIfNeeded() {
        if (sessionManager.isConnected) return
        if (!networkMonitor.isLocalLinkAvailable && _settings.value.wifiDirectFallbackEnabled) {
            networkMonitor.activateWifiDirectFallbackIfRouterless()
        }
        if (!socketsBound) {
            bindListenersOnActiveNetwork()
            return
        }
        discoveryMonitor.resumeMulticastBrowse()
        val macs = identityStore.loadTrustedDevices()
        _trustedMacs.value = macs
        if (macs.isNotEmpty() && !tryAutoConnectDiscoveredMac(_discoveredMacs.value)) {
            sessionManager.tryReconnectTrustedMac(macs.first())
        }
    }

    private fun tryAutoConnectDiscoveredMac(peers: List<DiscoveredMacPeer>): Boolean {
        if (!_settings.value.autoReconnectEnabled || sessionManager.isConnected) return false
        val trustedIds = identityStore.loadTrustedDevices().map { it.deviceId }.toSet()
        val match = peers.firstOrNull { trustedIds.contains(it.deviceId) } ?: return false
        sessionManager.connectOrPairDiscoveredMac(match)
        return true
    }

    fun enqueueOrSendUris(uris: List<Uri>) {
        if (uris.isEmpty()) return
        if (sessionManager.isConnected) {
            shareUrisToMac(uris)
        } else {
            pendingShareUris.add(uris)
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
            val text = pendingShareTexts.poll() ?: break
            shareTextOrUrlToMac(text)
        }
    }

    fun pairWithQrString(raw: String): Boolean {
        val parsed = PairingUri.parse(raw) ?: run {
            _connectionState.update { it.copy(lastStatusError = "Invalid DroidLink QR code") }
            return false
        }
        if (!socketsBound) bindListenersOnActiveNetwork()
        _connectionState.update { it.copy(lastStatusError = null) }
        sessionManager.pairViaQrUri(parsed)
        return true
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
        _connectionState.update { it.copy(lastStatusError = null) }
        sessionManager.pairViaHostAndPin(host, port, cleanPin)
        return true
    }

    fun answerPairingPrompt(accept: Boolean) {
        val prompt = _pendingPairingPrompt.value ?: return
        _pendingPairingPrompt.value = null
        sessionManager.respondToPairingPrompt(prompt.promptId, accept)
        _trustedMacs.value = identityStore.loadTrustedDevices()
    }

    fun disconnectCurrentMac() {
        sessionManager.disconnectActive()
    }

    fun revokeTrustedMac(deviceId: String) {
        sessionManager.revokeAndDisconnect(deviceId)
        _trustedMacs.value = identityStore.loadTrustedDevices()
    }

    fun shareUrisToMac(uris: List<Uri>) {
        val mac = sessionManager.activeMac ?: run {
            _connectionState.update { it.copy(lastStatusError = "Waking connection to Mac…") }
            pendingShareUris.add(uris)
            wakeAndReconnectIfNeeded()
            return
        }
        val sender = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" }
        transferCoordinator.sendAndroidUris(
            context = appContext,
            uris = uris,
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
        } else {
            sessionManager.send(WireProtocol.MessageType.TEXT_SHARE, TextSharePayload(trimmed, null))
        }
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

    fun updateSettings(transform: (AppSettings) -> AppSettings) {
        val next = transform(_settings.value)
        _settings.value = next
        clipboardBridge.syncEnabled = next.clipboardSyncEnabled
        clipboardBridge.imageSyncEnabled = next.clipboardImageSyncEnabled
        saveSettings(next)
    }

    private fun loadSettings(): AppSettings {
        val themeName = prefs.getString("theme_pref", ThemePreference.PURE_AMOLED.name)
        val theme = ThemePreference.entries.firstOrNull { it.name == themeName } ?: ThemePreference.PURE_AMOLED
        return AppSettings(
            backgroundListenerEnabled = prefs.getBoolean("bg_listener", true),
            autoReconnectEnabled = prefs.getBoolean("auto_reconnect", true),
            wifiDirectFallbackEnabled = prefs.getBoolean("wifi_direct_p2p", true),
            autoOpenReceivedEnabled = prefs.getBoolean("auto_open_received", false),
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
}
