package com.macconnect.app.service

import android.content.Context
import android.os.Build
import com.droidlink.app.communication.NotificationSyncModule
import com.droidlink.app.communication.SmsAndCallModule
import com.droidlink.app.connection.AndroidConnectionState
import com.droidlink.app.connection.AutoReconnectEngine
import com.droidlink.app.control.FindMyPhoneModule
import com.droidlink.app.control.MediaAndRemoteModule
import com.droidlink.app.pairing.DeviceTrustStore
import com.droidlink.app.pairing.NearbyMacDiscoveryManager
import com.droidlink.app.pairing.PairedMacRecord
import com.droidlink.app.protocol.CompactQRPayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.system.SystemSyncModule
import com.droidlink.app.system.VirtualAvBridge
import com.droidlink.app.transfer.ClipboardHistoryModule
import com.droidlink.app.transfer.FileAndFolderSyncModule
import com.macconnect.app.network.PeerSessionManager
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.security.TrustedMacDevice
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.serialization.KSerializer

/**
 * Bridges DroidLink v2.0.0 feature modules, FastQRScanner, and AutoReconnectEngine
 * onto the existing mutual-TLS 1.3 IdentityStore + PeerSessionManager + TransferCoordinator core.
 */
class DroidLinkV2Bridge(
    context: Context,
    private val identityStore: IdentityStore,
    private val sessionManager: PeerSessionManager,
    private val activeMacHostProvider: () -> String?
) {
    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    val trustStore = DeviceTrustStore(appContext)
    val discoveryManager = NearbyMacDiscoveryManager(appContext)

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
                sessionManager.sendRawJson(frame)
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

    private val mTlsSocketFactoryProvider: () -> javax.net.ssl.SSLSocketFactory = {
        identityStore.createSslContext(requireAlreadyTrusted = true).first.socketFactory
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
        socketFactoryProvider = mTlsSocketFactoryProvider
    )
    val systemSync = SystemSyncModule(appContext, router)
    val virtualAvBridge = VirtualAvBridge(
        context = appContext,
        router = router,
        macHostProvider = { resolveMacHost() }
    )

    private val modules: List<DroidLinkFeatureModule> = listOf(
        notificationSync,
        smsAndCall,
        mediaAndRemote,
        findMyPhone,
        clipboardHistory,
        fileAndFolderSync,
        systemSync,
        virtualAvBridge
    )

    @Volatile
    private var started = false

    init {
        modules.forEach { reconnectEngine.registerModule(it) }
        syncTrustedFromIdentityStore()
    }

    fun start() {
        if (started) return
        started = true
        syncTrustedFromIdentityStore()
        reconnectEngine.start()
        smsAndCall.startMonitoring()
        mediaAndRemote.startMediaObserver()
        clipboardHistory.startMonitoring()
        fileAndFolderSync.startAutoPhotoBackupObserver()
        systemSync.startMonitoring()
    }

    fun stop() {
        if (!started) return
        started = false
        smsAndCall.stopMonitoring()
        mediaAndRemote.stopMediaObserver()
        clipboardHistory.stopMonitoring()
        fileAndFolderSync.stopAutoPhotoBackupObserver()
        systemSync.stopMonitoring()
        virtualAvBridge.stopStreaming(notifyMac = false)
        findMyPhone.stopRinging(notifyMac = false)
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
                lastSeenAtMs = record.lastConnectedAtMs ?: System.currentTimeMillis()
            )
        )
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
