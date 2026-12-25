package com.macconnect.app.service

import android.content.Context
import android.os.Build
import com.droidlink.app.audio.ReverseAudioPlayer
import com.droidlink.app.backup.ScheduledBackupModule
import com.droidlink.app.communication.NotificationSyncModule
import com.droidlink.app.communication.SmsAndCallModule
import com.droidlink.app.connection.AndroidConnectionState
import com.droidlink.app.connection.AutoReconnectEngine
import com.droidlink.app.control.FindMyMacModule
import com.droidlink.app.control.FindMyPhoneModule
import com.droidlink.app.control.MediaAndRemoteModule
import com.droidlink.app.input.WirelessTrackpadClient
import com.droidlink.app.mirror.ZeroAdbMirrorModule
import com.droidlink.app.network.MultiNetworkTransportManager
import com.droidlink.app.pairing.DeviceTrustStore
import com.droidlink.app.pairing.NearbyMacDiscoveryManager
import com.droidlink.app.pairing.PairedMacRecord
import com.droidlink.app.productivity.ContinuityV3Module
import com.droidlink.app.productivity.QuickNotesModule
import com.droidlink.app.protocol.CompactQRPayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.HostProfileSyncPayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.proximity.BleProximityEngine
import com.droidlink.app.proximity.ProximityAutoLockModule
import com.droidlink.app.proximity.ProximityHandoffPayloadDescriptor
import com.droidlink.app.proximity.ProximityPeerCandidate
import com.droidlink.app.system.SystemSyncModule
import com.droidlink.app.system.VirtualAvBridge
import com.droidlink.app.transfer.ClipboardHistoryModule
import com.droidlink.app.transfer.FileAndFolderSyncModule
import com.droidlink.app.transfer.ParallelChunkedTransferEngine
import com.droidlink.app.transfer.ScreenshotAutoPushModule
import com.droidlink.app.transfer.db.TransferDatabase
import com.droidlink.app.transfer.db.TransferHistoryRepository
import com.macconnect.app.network.PeerSessionManager
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.security.TrustedMacDevice
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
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
                reconnectEngine.send(type, payload, serializer, targetDeviceId)
                return
            }
            if (sessionManager.isConnected) {
                val frame = ProtocolCodec.encodeEnvelope(
                    type = type,
                    deviceId = localDeviceId,
                    targetDeviceId = targetDeviceId,
                    payload = payload,
                    serializer = serializer
                )
                sessionManager.sendRawJson(frame, targetDeviceId)
            }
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
        scheduledBackup
    )

    @Volatile
    private var started = false

    init {
        modules.forEach { reconnectEngine.registerModule(it) }
        notificationSync.onNotificationContentObserved = { sender, appName, body ->
            continuityV3.inspectNotificationForOtp(sender = sender, appName = appName, body = body)
        }
        bleProximity.onVerifiedPeerRssi = { _, rssiDbm, _ ->
            proximityAutoLock.onLocalBleRssiSample(rssiDbm)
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
        syncTrustedFromIdentityStore()
    }

    fun start() {
        if (started) return
        started = true
        syncTrustedFromIdentityStore()
        multiNetwork.refreshLocalInterfaces(publishToPeer = true)
        // PeerSessionManager + DiscoveryMonitor own the single control WebSocket and UDP/NSD discovery;
        // do not start the separate v2 AutoReconnectEngine here or it competes on port 47921/47923.
        smsAndCall.startMonitoring()
        mediaAndRemote.startMediaObserver()
        clipboardHistory.startMonitoring()
        fileAndFolderSync.startAutoPhotoBackupObserver()
        systemSync.startMonitoring()
        screenshotAutoPush.startMonitoring()
        parallelChunkedTransfer.startServer()
        bleProximity.start()
    }

    fun stop() {
        if (!started) return
        started = false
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
        reverseAudioPlayer.stopStreaming(notifyMac = false)
        findMyPhone.stopRinging(notifyMac = false)
        bleProximity.stop()
        parallelChunkedTransfer.stopServer()
        reconnectEngine.stop()
    }

    fun syncTrustedFromIdentityStore() {
        val trusted = identityStore.loadTrustedDevices()
        trusted.forEach { mac ->
            trustStore.upsertPairedDevice(
                PairedMacRecord(
                    deviceId = mac.deviceId,
                    deviceName = mac.name,
                    deviceModel = mac.model,
                    platform = "macos",
                    certFingerprint = mac.certFingerprint,
                    certPem = "",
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
                connectionPriority = record.connectionPriority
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

    fun pairWithCompactQr(rawQr: String): Boolean {
        val compact = runCatching { CompactQRPayload.decodeURI(rawQr.trim()) }.getOrNull() ?: return false
        reconnectEngine.pairWithQR(compact) { success, _ ->
            if (success) {
                trustStore.getDevice(compact.id)?.let { syncPairedMacToIdentityStore(it) }
            }
        }
        return true
    }

    private fun buildCertificatePem(store: IdentityStore): String {
        val b64 = android.util.Base64.encodeToString(store.certificate.encoded, android.util.Base64.NO_WRAP)
        val chunked = b64.chunked(64).joinToString("\n")
        return "-----BEGIN CERTIFICATE-----\n$chunked\n-----END CERTIFICATE-----"
    }

    fun dispatchRawEnvelope(rawJson: String) {
        val envelope = runCatching {
            ProtocolCodec.json.decodeFromString(RawWireEnvelope.serializer(), rawJson)
        }.getOrNull() ?: return

        scope.launch {
            for (module in modules) {
                if (envelope.type in module.handledTypes) {
                    runCatching { module.handle(envelope) }
                }
            }
        }
    }
}
