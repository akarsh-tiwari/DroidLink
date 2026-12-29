package com.droidlink.app.connection

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import com.droidlink.app.pairing.DeviceTrustStore
import com.droidlink.app.pairing.DiscoveredMac
import com.droidlink.app.pairing.NearbyMacDiscoveryManager
import com.droidlink.app.pairing.PairedMacRecord
import com.droidlink.app.protocol.AuthAckPayload
import com.droidlink.app.protocol.AuthHelloPayload
import com.droidlink.app.protocol.CompactQRPayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.PairConfirmPayload
import com.droidlink.app.protocol.PairRequestPayload
import com.droidlink.app.protocol.PairResponsePayload
import com.droidlink.app.protocol.PingPayload
import com.droidlink.app.protocol.PongPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.KSerializer
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import javax.net.ssl.KeyManager
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager

import com.droidlink.app.protocol.DroidLinkAppMetadata
import com.droidlink.app.protocol.DroidLinkCapabilities

sealed class AndroidConnectionState {
    data object Disconnected : AndroidConnectionState()
    data class Probing(val attempt: Int, val nextRetrySeconds: Int) : AndroidConnectionState()
    data class PassiveStandby(val reason: String) : AndroidConnectionState()
    data class Pairing(val targetName: String) : AndroidConnectionState()
    data class Connected(
        val macDeviceId: String,
        val macName: String,
        val endpoint: String,
        val transport: String
    ) : AndroidConnectionState()
    data class RepairRequired(val reason: String) : AndroidConnectionState()
}

/**
 * Android dual-engine auto-reconnect & mTLS 1.3 WebSocket router.
 * - Probes USB (`127.0.0.1:47931`), mDNS/UDP discovered Mac IPs, and cached `lastKnownIp:47921`.
 * - Exponential backoff progression: 2s -> 4s -> 8s, with immediate reset on network changes or mDNS discovery.
 * - Handles QR & 1-tap pairing, atomically overwriting stale certificate pins on reinstall/re-pair.
 */
class AutoReconnectEngine(
    context: Context,
    override val localDeviceId: String,
    private val localDeviceName: String = "${Build.MANUFACTURER} ${Build.MODEL}".trim(),
    private val localCertFingerprint: String,
    private val localCertPem: String,
    private val trustStore: DeviceTrustStore,
    private val discoveryManager: NearbyMacDiscoveryManager,
    private val keyManagersProvider: () -> Array<KeyManager>? = { null }
) : DroidLinkTransportRouter {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val modules = CopyOnWriteArrayList<DroidLinkFeatureModule>()

    private val _state = MutableStateFlow<AndroidConnectionState>(AndroidConnectionState.Disconnected)
    val state: StateFlow<AndroidConnectionState> = _state.asStateFlow()

    @Volatile
    private var activeSocket: WebSocket? = null

    @Volatile
    private var connectedMacId: String? = null

    private var reconnectJob: Job? = null
    private var heartbeatJob: Job? = null
    private var discoveryObserverJob: Job? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    private val backoffSeconds = BACKOFF_SCHEDULE_SECONDS

    @Volatile
    private var heartbeatIntervalMs: Long = ACTIVE_HEARTBEAT_INTERVAL_MS

    fun updateHeartbeatInterval(intervalMs: Long) {
        heartbeatIntervalMs = intervalMs.coerceIn(5_000L, 120_000L)
    }

    fun registerModule(module: DroidLinkFeatureModule) {
        modules.add(module)
    }

    fun start() {
        discoveryManager.start()
        registerNetworkCallback()
        observeNearbyDiscovery()
        if (trustStore.getPrimaryDevice() != null) {
            startReconnectLoop(resetBackoff = true)
        }
    }

    fun stop() {
        reconnectJob?.cancel()
        reconnectJob = null
        heartbeatJob?.cancel()
        heartbeatJob = null
        discoveryObserverJob?.cancel()
        discoveryObserverJob = null
        unregisterNetworkCallback()
        discoveryManager.stop()
        activeSocket?.close(1000, "Stopped")
        activeSocket = null
        connectedMacId = null
        _state.value = AndroidConnectionState.Disconnected
    }

    override suspend fun <T> send(
        type: String,
        payload: T,
        serializer: KSerializer<T>,
        targetDeviceId: String?
    ) {
        val socket = activeSocket ?: return
        val target = targetDeviceId ?: connectedMacId
        val frame = ProtocolCodec.encodeEnvelope(
            type = type,
            deviceId = localDeviceId,
            targetDeviceId = target,
            payload = payload,
            serializer = serializer
        )
        socket.send(frame)
    }

    /**
     * Sub-second pairing directly from a scanned `CompactQRPayload`.
     * Overwrites any previous certificate pin for the Mac cleanly.
     */
    fun pairWithQR(qr: CompactQRPayload, onResult: (Boolean, String?) -> Unit) {
        scope.launch {
            reconnectJob?.cancel()
            activeSocket?.close(1000, "Re-pairing")
            activeSocket = null
            _state.value = AndroidConnectionState.Pairing(qr.n)

            val endpoints = buildList {
                qr.h.forEach { ip -> add(ip to qr.p) }
                add("127.0.0.1" to DroidLinkPorts.USB_WS_PORT)
            }.distinct()

            for ((host, port) in endpoints) {
                val ok = executePairingHandshake(
                    host = host,
                    port = port,
                    expectedMacId = qr.id,
                    expectedMacName = qr.n,
                    expectedMacFp = qr.fp,
                    pairingToken = qr.t
                )
                if (ok) {
                    onResult(true, null)
                    return@launch
                }
            }
            _state.value = AndroidConnectionState.Disconnected
            onResult(false, "Could not reach ${qr.n} on Wi-Fi or USB")
        }
    }

    /**
     * 1-tap pairing with a Mac discovered via mDNS or UDP nearby beacon.
     */
    fun pairWithNearbyMac(mac: DiscoveredMac, onResult: (Boolean, String?) -> Unit) {
        scope.launch {
            reconnectJob?.cancel()
            activeSocket?.close(1000, "1-tap pairing")
            activeSocket = null
            _state.value = AndroidConnectionState.Pairing(mac.deviceName)

            val token = mac.pairingToken ?: "nearby-1tap"
            for (ip in mac.ips) {
                val ok = executePairingHandshake(
                    host = ip,
                    port = mac.wsPort,
                    expectedMacId = mac.deviceId,
                    expectedMacName = mac.deviceName,
                    expectedMacFp = mac.certFingerprint.ifBlank { null },
                    pairingToken = token
                )
                if (ok) {
                    onResult(true, null)
                    return@launch
                }
            }
            _state.value = AndroidConnectionState.Disconnected
            onResult(false, "Pairing declined or Mac unreachable")
        }
    }

    private suspend fun executePairingHandshake(
        host: String,
        port: Int,
        expectedMacId: String,
        expectedMacName: String,
        expectedMacFp: String?,
        pairingToken: String
    ): Boolean {
        val client = buildTlsClient(expectedFingerprint = expectedMacFp, allowPairingTrust = expectedMacFp == null)
        val request = Request.Builder().url("wss://$host:$port/droidlink").build()
        val pairResponseDeferred = CompletableDeferred<PairResponsePayload?>()
        val openedDeferred = CompletableDeferred<WebSocket?>()

        val ws = client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                openedDeferred.complete(webSocket)
                val reqPayload = PairRequestPayload(
                    deviceId = localDeviceId,
                    deviceName = localDeviceName,
                    deviceModel = Build.MODEL,
                    platform = "android",
                    osVersion = "Android ${Build.VERSION.RELEASE}",
                    appVersion = DroidLinkAppMetadata.APP_VERSION,
                    certFingerprint = localCertFingerprint,
                    certPem = localCertPem,
                    pairingToken = pairingToken,
                    wsPort = DroidLinkPorts.WS_PORT,
                    filePort = DroidLinkPorts.FILE_PORT,
                    replaceExisting = true
                )
                val frame = ProtocolCodec.encodeEnvelope(
                    type = MessageTypes.PAIR_REQUEST,
                    deviceId = localDeviceId,
                    targetDeviceId = expectedMacId,
                    payload = reqPayload,
                    serializer = PairRequestPayload.serializer()
                )
                webSocket.send(frame)
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                val env = runCatching { ProtocolCodec.decodeRaw(text) }.getOrNull() ?: return
                if (env.type == MessageTypes.PAIR_RESPONSE && !pairResponseDeferred.isCompleted) {
                    val resp = runCatching {
                        ProtocolCodec.decodePayload(env, PairResponsePayload.serializer())
                    }.getOrNull()
                    pairResponseDeferred.complete(resp)
                } else {
                    scope.launch { dispatchEnvelope(env, webSocket) }
                }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                if (!openedDeferred.isCompleted) openedDeferred.complete(null)
                if (!pairResponseDeferred.isCompleted) pairResponseDeferred.complete(null)
                handleSocketClosed(webSocket)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                handleSocketClosed(webSocket)
            }
        })

        val openSocket = withTimeoutOrNull(3_000) { openedDeferred.await() } ?: run {
            ws.cancel()
            return false
        }

        val timeoutMs = if (pairingToken == "nearby-1tap") 25_000L else 5_000L
        val pairResp = withTimeoutOrNull(timeoutMs) { pairResponseDeferred.await() }
        if (pairResp == null || !pairResp.accepted) {
            openSocket.close(1000, "Pair failed")
            return false
        }

        val transport = if (host == "127.0.0.1") "usb" else "wifi"
        val macRecord = PairedMacRecord(
            deviceId = pairResp.deviceId,
            deviceName = pairResp.deviceName.ifBlank { expectedMacName },
            deviceModel = pairResp.deviceModel,
            platform = pairResp.platform,
            certFingerprint = pairResp.certFingerprint,
            certPem = pairResp.certPem,
            lastKnownIp = if (transport == "wifi") host else null,
            wsPort = pairResp.wsPort,
            filePort = pairResp.filePort,
            pairedAtMs = System.currentTimeMillis(),
            lastConnectedAtMs = System.currentTimeMillis()
        )
        // Atomically overwrite any stale certificate pin from previous installs
        trustStore.upsertPairedDevice(macRecord, replaceMatchingName = true)

        val confirmFrame = ProtocolCodec.encodeEnvelope(
            type = MessageTypes.PAIR_CONFIRM,
            deviceId = localDeviceId,
            targetDeviceId = macRecord.deviceId,
            payload = PairConfirmPayload(
                deviceId = localDeviceId,
                paired = true,
                certFingerprint = localCertFingerprint
            ),
            serializer = PairConfirmPayload.serializer()
        )
        openSocket.send(confirmFrame)

        activeSocket = openSocket
        connectedMacId = macRecord.deviceId
        _state.value = AndroidConnectionState.Connected(
            macDeviceId = macRecord.deviceId,
            macName = macRecord.deviceName,
            endpoint = "$host:$port",
            transport = transport
        )
        startHeartbeat(openSocket, macRecord.deviceId)
        return true
    }

    // MARK: - Dual-Engine Reconnect Loop (2s -> 4s -> 8s -> 20s -> 60s -> Passive Standby) ([OPT-6])

    fun startReconnectLoop(resetBackoff: Boolean = true) {
        if (_state.value is AndroidConnectionState.Connected) return
        reconnectJob?.cancel()
        reconnectJob = scope.launch {
            var attempt = if (resetBackoff) 0 else 1
            while (isActive) {
                val targetMac = trustStore.getPrimaryDevice()
                if (targetMac == null) {
                    _state.value = AndroidConnectionState.Disconnected
                    return@launch
                }

                if (attempt >= backoffSeconds.size) {
                    _state.value = AndroidConnectionState.PassiveStandby(
                        "Backoff schedule exhausted (2s→4s→8s→20s→60s) — awaiting network or discovery wake"
                    )
                    return@launch
                }

                val delaySec = backoffSeconds[attempt]
                _state.value = AndroidConnectionState.Probing(attempt + 1, delaySec.toInt())

                val candidates = buildCandidateEndpoints(targetMac)
                var connected = false
                for ((host, port, transport) in candidates) {
                    if (!isActive) return@launch
                    if (attemptReconnect(targetMac, host, port, transport)) {
                        connected = true
                        break
                    }
                }

                if (connected) return@launch
                attempt++
                delay(delaySec * 1_000L)
            }
        }
    }

    private fun buildCandidateEndpoints(mac: PairedMacRecord): List<Triple<String, Int, String>> {
        val list = mutableListOf<Triple<String, Int, String>>()
        // 1. USB adb forward/reverse probe
        list.add(Triple("127.0.0.1", DroidLinkPorts.USB_WS_PORT, "usb"))

        // 2. Fresh mDNS / UDP discovered Mac IP
        val discovered = discoveryManager.nearbyMacs.value.firstOrNull { it.deviceId == mac.deviceId }
        discovered?.ips?.forEach { ip ->
            list.add(Triple(ip, discovered.wsPort, "wifi"))
        }

        // 3. Cached lastKnownIp
        if (!mac.lastKnownIp.isNullOrBlank()) {
            val candidate = Triple(mac.lastKnownIp, mac.wsPort, "wifi")
            if (candidate !in list) list.add(candidate)
        }
        return list.distinct()
    }

    private suspend fun attemptReconnect(
        mac: PairedMacRecord,
        host: String,
        port: Int,
        transport: String
    ): Boolean {
        val client = buildTlsClient(expectedFingerprint = mac.certFingerprint, allowPairingTrust = false)
        val request = Request.Builder().url("wss://$host:$port/droidlink").build()
        val authDeferred = CompletableDeferred<AuthAckPayload?>()
        var openedSocket: WebSocket? = null

        val ws = client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                openedSocket = webSocket
                val hello = AuthHelloPayload(
                    deviceId = localDeviceId,
                    deviceName = localDeviceName,
                    deviceModel = Build.MODEL,
                    platform = "android",
                    osVersion = "Android ${Build.VERSION.RELEASE}",
                    appVersion = DroidLinkAppMetadata.APP_VERSION,
                    certFingerprint = localCertFingerprint,
                    capabilities = DroidLinkCapabilities.defaultFullV3
                )
                val frame = ProtocolCodec.encodeEnvelope(
                    type = MessageTypes.AUTH_HELLO,
                    deviceId = localDeviceId,
                    targetDeviceId = mac.deviceId,
                    payload = hello,
                    serializer = AuthHelloPayload.serializer()
                )
                webSocket.send(frame)
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                val env = runCatching { ProtocolCodec.decodeRaw(text) }.getOrNull() ?: return
                if (env.type == MessageTypes.AUTH_ACK && !authDeferred.isCompleted) {
                    val ack = runCatching {
                        ProtocolCodec.decodePayload(env, AuthAckPayload.serializer())
                    }.getOrNull()
                    authDeferred.complete(ack)
                } else {
                    scope.launch { dispatchEnvelope(env, webSocket) }
                }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                if (!authDeferred.isCompleted) authDeferred.complete(null)
                handleSocketClosed(webSocket)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                handleSocketClosed(webSocket)
            }
        })

        val ack = withTimeoutOrNull(2_200L) { authDeferred.await() }
        if (ack == null) {
            ws.cancel()
            return false
        }

        if (!ack.authenticated) {
            ws.close(1000, "Auth rejected")
            if (ack.requiresRepair) {
                _state.value = AndroidConnectionState.RepairRequired(
                    ack.reason ?: "Certificate changed on Mac; scan QR to re-pair"
                )
            }
            return false
        }

        val socket = openedSocket ?: ws
        activeSocket = socket
        connectedMacId = mac.deviceId
        trustStore.updateEndpoint(
            deviceId = mac.deviceId,
            lastKnownIp = if (transport == "wifi") host else null,
            wsPort = if (transport == "wifi") port else null,
            connectedNow = true
        )
        _state.value = AndroidConnectionState.Connected(
            macDeviceId = mac.deviceId,
            macName = mac.deviceName,
            endpoint = "$host:$port",
            transport = transport
        )
        startHeartbeat(socket, mac.deviceId)
        return true
    }

    private suspend fun dispatchEnvelope(envelope: RawWireEnvelope, socket: WebSocket) {
        if (envelope.type == MessageTypes.PING) {
            val ping = runCatching { ProtocolCodec.decodePayload(envelope, PingPayload.serializer()) }.getOrNull()
                ?: return
            val pong = PongPayload(seq = ping.seq, echoTs = envelope.ts)
            val out = ProtocolCodec.encodeEnvelope(
                type = MessageTypes.PONG,
                deviceId = localDeviceId,
                targetDeviceId = envelope.deviceId,
                payload = pong,
                serializer = PongPayload.serializer()
            )
            socket.send(out)
            return
        }

        for (module in modules) {
            if (envelope.type in module.handledTypes) {
                runCatching { module.handle(envelope) }
            }
        }
    }

    private fun startHeartbeat(socket: WebSocket, macDeviceId: String) {
        heartbeatJob?.cancel()
        heartbeatJob = scope.launch {
            var seq = 1
            while (isActive && activeSocket === socket) {
                delay(heartbeatIntervalMs)
                val frame = ProtocolCodec.encodeEnvelope(
                    type = MessageTypes.PING,
                    deviceId = localDeviceId,
                    targetDeviceId = macDeviceId,
                    payload = PingPayload(seq = seq++),
                    serializer = PingPayload.serializer()
                )
                if (!socket.send(frame)) {
                    handleSocketClosed(socket)
                    break
                }
            }
        }
    }

    private fun handleSocketClosed(socket: WebSocket) {
        if (activeSocket !== socket) return
        activeSocket = null
        connectedMacId = null
        heartbeatJob?.cancel()
        heartbeatJob = null

        if (_state.value !is AndroidConnectionState.RepairRequired) {
            _state.value = AndroidConnectionState.Disconnected
            startReconnectLoop(resetBackoff = true)
        }
    }

    // MARK: - Network & Discovery Triggers

    private fun observeNearbyDiscovery() {
        discoveryObserverJob?.cancel()
        discoveryObserverJob = scope.launch {
            discoveryManager.nearbyMacs.collect { macs ->
                val primary = trustStore.getPrimaryDevice() ?: return@collect
                val matched = macs.any { it.deviceId == primary.deviceId }
                if (matched && _state.value !is AndroidConnectionState.Connected && _state.value !is AndroidConnectionState.Pairing) {
                    startReconnectLoop(resetBackoff = true)
                }
            }
        }
    }

    private fun registerNetworkCallback() {
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (_state.value !is AndroidConnectionState.Connected && _state.value !is AndroidConnectionState.Pairing) {
                    startReconnectLoop(resetBackoff = true)
                }
            }
        }
        val req = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .addTransportType(NetworkCapabilities.TRANSPORT_ETHERNET)
            .build()
        runCatching { cm.registerNetworkCallback(req, callback) }
        networkCallback = callback
    }

    private fun unregisterNetworkCallback() {
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        networkCallback?.let { runCatching { cm.unregisterNetworkCallback(it) } }
        networkCallback = null
    }

    // MARK: - mTLS 1.3 Certificate Pinning Client

    private fun buildTlsClient(expectedFingerprint: String?, allowPairingTrust: Boolean): OkHttpClient {
        val normalizedExpected = expectedFingerprint?.let { DeviceTrustStore.normalizeFingerprint(it) }

        val trustManager = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                if (allowPairingTrust && normalizedExpected == null) return
                val leaf = chain?.firstOrNull()
                    ?: throw java.security.cert.CertificateException("Empty server certificate chain")
                val actualFp = DeviceTrustStore.sha256Fingerprint(leaf)
                if (normalizedExpected != null && actualFp != normalizedExpected) {
                    throw java.security.cert.CertificateException("Pinned certificate fingerprint mismatch")
                }
            }

            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }

        val sslContext = SSLContext.getInstance("TLSv1.3")
        sslContext.init(keyManagersProvider(), arrayOf(trustManager), SecureRandom())

        return OkHttpClient.Builder()
            .sslSocketFactory(sslContext.socketFactory, trustManager)
            .hostnameVerifier { _, _ -> true } // Identity verified strictly via X.509 SHA-256 certificate pin
            .connectTimeout(2, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .pingInterval(0, TimeUnit.MILLISECONDS)
            .build()
    }

    companion object {
        val BACKOFF_SCHEDULE_SECONDS: LongArray = longArrayOf(2L, 4L, 8L, 20L, 60L)
        const val ACTIVE_HEARTBEAT_INTERVAL_MS: Long = 10_000L
        const val IDLE_HEARTBEAT_INTERVAL_MS: Long = 40_000L
    }
}
