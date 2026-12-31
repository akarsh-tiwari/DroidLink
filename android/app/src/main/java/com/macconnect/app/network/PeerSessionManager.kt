package com.macconnect.app.network

import android.os.Build
import com.google.gson.JsonObject
import com.macconnect.app.protocol.*
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.security.SessionCipher
import com.macconnect.app.security.TrustedMacDevice
import okhttp3.ConnectionSpec
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.TlsVersion
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.HostnameVerifier

enum class ConnectionLifecycleState {
    DISCONNECTED,
    PROBING,
    HANDSHAKING,
    CONNECTED
}

data class PendingMacPairingPrompt(
    val promptId: String,
    val deviceId: String,
    val deviceName: String,
    val model: String,
    val certFingerprint: String,
    val sasCode: String
)

class PeerSessionManager(
    private val identityStore: IdentityStore,
    private val deviceDisplayName: String = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifEmpty { "Android Phone" },
    private val deviceModelName: String = Build.MODEL?.ifEmpty { "Android" } ?: "Android",
    private val osVersionName: String = Build.VERSION.RELEASE ?: "14",
    preferredControlPort: Int = WireProtocol.DEFAULT_CONTROL_PORT
) {
    interface Events {
        fun onListeningPortChanged(port: Int) {}
        fun onLifecycleStateChanged(state: ConnectionLifecycleState) {}
        fun onMacConnected(mac: TrustedMacDevice, isUsb: Boolean, peerHost: String) {}
        fun onMacDisconnected() {}
        fun onConnectedMacsChanged(connectedMacs: List<TrustedMacDevice>, activeDeviceId: String?) {}
        fun onCapabilitiesNegotiated(deviceId: String, capabilities: NegotiatedSessionCapabilities) {}
        fun onPairingApprovalNeeded(prompt: PendingMacPairingPrompt) {}
        fun onPairingFailed(reason: String) {}
        fun onTrustResetRequired(reason: String) {}
        fun onLatencyMeasured(rttMs: Int) {}
        fun onClipboardReceived(payload: ClipboardUpdatePayload) {}
        fun onNotificationReplyRequested(payload: NotificationReplyPayload) {}
        fun onNotificationDismissRequested(notifKey: String) {}
        fun onCallActionRequested(payload: CallActionPayload) {}
        fun onSmsReplyRequested(payload: SmsReplyPayload) {}
        fun onTransferOfferReceived(offer: TransferOfferPayload, peerHost: String) {}
        fun onTransferDecisionReceived(decision: TransferDecisionPayload) {}
        fun onTransferCancelReceived(cancel: TransferCancelPayload) {}
        fun onTransferCompleteReceived(complete: TransferCompletePayload) {}
        fun onUrlShared(payload: UrlSharePayload) {}
        fun onTextShared(payload: TextSharePayload) {}
        fun onV2EnvelopeReceived(rawJson: String) {}
    }

    var events: Events = object : Events {}
    @Volatile var transferServerPort: Int = WireProtocol.DEFAULT_TRANSFER_PORT

    private sealed class ActiveTransport(
        val isUsb: Boolean,
        val peerHost: String,
        val peerPort: Int,
        val peerCertFingerprint: String,
        val peerCertDerBase64: String? = null,
        val userInitiated: Boolean = false
    ) {
        @Volatile var trustedMac: TrustedMacDevice? = null
        @Volatile var negotiatedCapabilities: NegotiatedSessionCapabilities = NegotiatedSessionCapabilities.V1_FALLBACK
        @Volatile var lastSeenMs: Long = System.currentTimeMillis()
        @Volatile var handshake: SessionCipher.EphemeralHandshake? = null
        @Volatile var sessionCipher: SessionCipher? = null

        abstract fun sendText(json: String): Boolean
        abstract fun close()

        class Inbound(
            val session: TlsWebSocketServer.ClientSession
        ) : ActiveTransport(
            isUsb = session.isUsbLoopback,
            peerHost = session.remoteIp,
            peerPort = WireProtocol.DEFAULT_CONTROL_PORT,
            peerCertFingerprint = session.peerCertFingerprint,
            peerCertDerBase64 = session.peerCertDerBase64,
            userInitiated = false
        ) {
            override fun sendText(json: String): Boolean = session.sendText(json)
            override fun close() = session.close()
        }

        class Outbound(
            val webSocket: WebSocket,
            host: String,
            port: Int,
            peerFp: String,
            peerCertDerBase64: String?,
            userInitiated: Boolean
        ) : ActiveTransport(
            isUsb = host == "127.0.0.1",
            peerHost = host,
            peerPort = port,
            peerCertFingerprint = peerFp,
            peerCertDerBase64 = peerCertDerBase64,
            userInitiated = userInitiated
        ) {
            @Volatile private var open = true
            override fun sendText(json: String): Boolean = open && webSocket.send(json)
            override fun close() {
                if (!open) return
                open = false
                try { webSocket.close(1000, "Bye") } catch (_: Exception) {}
                try { webSocket.cancel() } catch (_: Exception) {}
            }
        }
    }

    private val lock = Any()
    @Volatile private var active: ActiveTransport? = null
    private val sessionsByDeviceId = LinkedHashMap<String, ActiveTransport>()
    private val pendingPrompts = mutableMapOf<String, (Boolean) -> Unit>()
    private val inboundWrappers = mutableMapOf<String, ActiveTransport.Inbound>()
    private val dialingKeys = ConcurrentHashMap.newKeySet<String>()
    private val pendingOutbounds = ConcurrentHashMap.newKeySet<WebSocket>()

    private val tlsSpec = ConnectionSpec.Builder(ConnectionSpec.MODERN_TLS)
        .tlsVersions(TlsVersion.TLS_1_3, TlsVersion.TLS_1_2)
        .build()

    // Shared OkHttp connection & dispatcher pool prevents thread leaks across reconnect probes.
    // Disable aggressive 15s OkHttp protocol ping so our adaptive app-level PING/PONG policy
    // controls radio wakeups (10s/28s active vs 40s/100s idle/screen-off) ([OPT-6]).
    private val sharedBaseClient: OkHttpClient = run {
        val (baseSsl, baseTm) = identityStore.createSslContext(requireAlreadyTrusted = false)
        OkHttpClient.Builder()
            .connectionSpecs(listOf(tlsSpec))
            .sslSocketFactory(baseSsl.socketFactory, baseTm)
            .connectTimeout(4, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .pingInterval(0, TimeUnit.MILLISECONDS)
            .build()
    }

    private val scheduler = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "mc-keepalive").apply { isDaemon = true }
    }
    private var keepaliveTask: ScheduledFuture<*>? = null

    @Volatile var pingIntervalMs: Long = ACTIVE_PING_INTERVAL_MS
        private set
    @Volatile var pongTimeoutMs: Long = ACTIVE_PONG_TIMEOUT_MS
        private set
    @Volatile var lastMeasuredRttMs: Int? = null
        private set
    @Volatile var isHostAllowedPolicy: ((host: String) -> Boolean)? = null

    private val wsServer = TlsWebSocketServer(
        identityStore = identityStore,
        preferredPort = preferredControlPort,
        listener = object : TlsWebSocketServer.Listener {
            override fun onServerListening(actualPort: Int) {
                events.onListeningPortChanged(actualPort)
            }

            override fun onClientConnected(session: TlsWebSocketServer.ClientSession) {
                synchronized(lock) {
                    inboundWrappers[session.sessionId] = ActiveTransport.Inbound(session)
                }
            }

            override fun onClientMessage(session: TlsWebSocketServer.ClientSession, text: String) {
                val wrapper = synchronized(lock) {
                    inboundWrappers.getOrPut(session.sessionId) { ActiveTransport.Inbound(session) }
                }
                handleIncomingJson(text, wrapper)
            }

            override fun onClientDisconnected(session: TlsWebSocketServer.ClientSession) {
                val wrapper = synchronized(lock) { inboundWrappers.remove(session.sessionId) }
                handleTransportRemoved(wrapper)
            }
        },
        isHostAllowedPolicy = { host -> isHostAllowedPolicy?.invoke(host) != false }
    )

    val listeningPort: Int get() = wsServer.boundPort
    val isConnected: Boolean get() = active?.trustedMac != null
    val activeMac: TrustedMacDevice? get() = active?.trustedMac
    val activeNegotiatedCapabilities: NegotiatedSessionCapabilities
        get() = active?.negotiatedCapabilities ?: NegotiatedSessionCapabilities.V1_FALLBACK
    val connectedMacs: List<TrustedMacDevice>
        get() = synchronized(lock) {
            sessionsByDeviceId.values.mapNotNull { it.trustedMac }
                .sortedWith(compareBy<TrustedMacDevice> { it.connectionPriority }.thenByDescending { it.lastSeenAtMs })
        }
    val connectedMacIds: Set<String>
        get() = synchronized(lock) { sessionsByDeviceId.keys.toSet() }
    val isActiveUsb: Boolean get() = active?.isUsb == true
    val activePeerHost: String get() = active?.peerHost.orEmpty()
    val hasE2eeSessionKey: Boolean get() = active?.sessionCipher != null

    fun isMacConnected(deviceId: String): Boolean = synchronized(lock) {
        sessionsByDeviceId[deviceId]?.trustedMac != null
    }

    fun start() {
        wsServer.start()
    }

    fun stop() {
        stopKeepalive()
        wsServer.stop()
        for (ws in pendingOutbounds) {
            try { ws.cancel() } catch (_: Exception) {}
        }
        pendingOutbounds.clear()
        dialingKeys.clear()
        synchronized(lock) {
            for (session in sessionsByDeviceId.values) session.close()
            sessionsByDeviceId.clear()
            active?.close()
            active = null
            for (inb in inboundWrappers.values) inb.close()
            inboundWrappers.clear()
            pendingPrompts.clear()
        }
    }

    /// Cleanly force-closes all sockets, wipes pinned trust store, and restarts the TLS WebSocket server.
    fun resetAllTrustAndRestart() {
        if (isConnected) {
            send(WireProtocol.MessageType.PAIR_REVOKE, EmptyPayload())
        }
        stop()
        identityStore.clearAllTrustedDevices()
        events.onMacDisconnected()
        events.onLifecycleStateChanged(ConnectionLifecycleState.DISCONNECTED)
        start()
    }

    /**
     * `[OPT-6]` Dynamically adjusts WebSocket PING interval and PONG timeout based on Eco Power state:
     * - Active session: `10_000L` / `28_000L`
     * - Connected idle / screen-off standby: `40_000L` / `100_000L`
     */
    fun updateHeartbeatPolicy(intervalMs: Long, timeoutMs: Long) {
        val clampedInterval = intervalMs.coerceIn(5_000L, 120_000L)
        val clampedTimeout = timeoutMs.coerceAtLeast(clampedInterval * 2L)
        val changed = pingIntervalMs != clampedInterval || pongTimeoutMs != clampedTimeout
        pingIntervalMs = clampedInterval
        pongTimeoutMs = clampedTimeout
        if (changed) {
            synchronized(lock) {
                if (keepaliveTask != null && sessionsByDeviceId.isNotEmpty()) {
                    keepaliveTask?.cancel(false)
                    keepaliveTask = null
                    startKeepaliveLocked()
                }
            }
        }
    }

    private fun startKeepaliveIfNeeded() {
        synchronized(lock) {
            if (keepaliveTask != null) return
            startKeepaliveLocked()
        }
    }

    private fun startKeepaliveLocked() {
        val intervalMs = pingIntervalMs
        keepaliveTask = scheduler.scheduleAtFixedRate({
            val snapshot = synchronized(lock) { sessionsByDeviceId.values.toList() }
            if (snapshot.isEmpty()) {
                stopKeepalive()
                return@scheduleAtFixedRate
            }
            val now = System.currentTimeMillis()
            val timeoutMs = pongTimeoutMs
            val pingJson = WireProtocol.encodeEnvelope(
                WireProtocol.MessageType.PING,
                identityStore.localDeviceId,
                PingPongPayload(now)
            )
            for (session in snapshot) {
                if (session.trustedMac == null) continue
                if (now - session.lastSeenMs > timeoutMs) {
                    session.close()
                } else {
                    session.sendText(pingJson)
                }
            }
        }, intervalMs, intervalMs, TimeUnit.MILLISECONDS)
    }

    private fun stopKeepalive() {
        synchronized(lock) {
            keepaliveTask?.cancel(false)
            keepaliveTask = null
        }
    }

    /**
     * Switches the active Mac immediately if already connected in the multi-host session pool,
     * or returns false so the caller can dial the trusted Mac without dropping other sessions.
     */
    fun switchActiveMac(deviceId: String): Boolean {
        val target: ActiveTransport
        val mac: TrustedMacDevice
        val snapshot: List<TrustedMacDevice>
        synchronized(lock) {
            val found = sessionsByDeviceId[deviceId] ?: return false
            val foundMac = found.trustedMac ?: return false
            active = found
            target = found
            mac = foundMac
            snapshot = sessionsByDeviceId.values.mapNotNull { it.trustedMac }
        }
        events.onLifecycleStateChanged(ConnectionLifecycleState.CONNECTED)
        events.onCapabilitiesNegotiated(mac.deviceId, target.negotiatedCapabilities)
        events.onMacConnected(mac, target.isUsb, target.peerHost)
        events.onConnectedMacsChanged(snapshot, mac.deviceId)
        return true
    }

    /**
     * Connects to a specific trusted Mac profile, optionally preserving already-connected Mac sessions.
     */
    fun connectToTrustedMac(mac: TrustedMacDevice, keepOtherSessions: Boolean = true) {
        if (switchActiveMac(mac.deviceId)) return
        if (!keepOtherSessions) {
            disconnectActive()
        }
        val ip = mac.lastKnownIp
        if (ip != null &&
            InputGuard.isDirectContinuityPeerAddress(ip, lanOnlyStrict = false) &&
            isHostAllowedPolicy?.invoke(ip) != false
        ) {
            dialMac(
                host = ip,
                port = mac.controlPort,
                expectedFingerprint = mac.certFingerprint,
                qrToken = null,
                initiatePairing = false,
                userInitiated = true
            )
        }
    }

    fun disconnectMac(deviceId: String) {
        val target = synchronized(lock) { sessionsByDeviceId[deviceId] }
        target?.close()
        handleTransportRemoved(target)
    }

    fun disconnectActive() {
        for (ws in pendingOutbounds) {
            try { ws.cancel() } catch (_: Exception) {}
        }
        pendingOutbounds.clear()
        dialingKeys.clear()
        var hadAny = false
        synchronized(lock) {
            if (active != null || sessionsByDeviceId.isNotEmpty()) {
                for (session in sessionsByDeviceId.values) session.close()
                sessionsByDeviceId.clear()
                active?.close()
                active = null
                hadAny = true
            }
        }
        stopKeepalive()
        events.onLifecycleStateChanged(ConnectionLifecycleState.DISCONNECTED)
        events.onConnectedMacsChanged(emptyList(), null)
        if (hadAny) events.onMacDisconnected()
    }

    fun revokeAndDisconnect(deviceId: String, notifyPeer: Boolean = true) {
        val target = synchronized(lock) { sessionsByDeviceId[deviceId] }
        if (target != null) {
            if (notifyPeer) {
                target.sendText(
                    WireProtocol.encodeEnvelope(
                        WireProtocol.MessageType.PAIR_REVOKE,
                        identityStore.localDeviceId,
                        EmptyPayload()
                    )
                )
            }
            target.close()
            handleTransportRemoved(target)
        }
        identityStore.revokeTrustedDevice(deviceId)
    }

    fun respondToPairingPrompt(promptId: String, accept: Boolean) {
        val cb = synchronized(lock) { pendingPrompts.remove(promptId) }
        cb?.invoke(accept)
    }

    fun pairViaQrUri(uri: PairingUri) {
        // Force-close any stale session first so re-pairing a previously paired Mac always succeeds cleanly!
        disconnectActive()
        dialMac(
            host = uri.ip,
            port = uri.controlPort,
            expectedFingerprint = uri.certFingerprint,
            qrToken = uri.token,
            initiatePairing = true,
            userInitiated = true
        )
    }

    /**
     * `[FIX-2]` Single deterministic pairing pipeline accepting `dl2://` compact QR payloads,
     * `droidlink://pair`, and `macconnect://pair` URIs directly on the primary control plane
     * with zero competing sockets or port contention.
     */
    fun pairViaUnifiedUri(rawUri: String): Boolean {
        val legacy = PairingUri.parse(rawUri)
        if (legacy != null) {
            pairViaQrUri(legacy)
            return true
        }
        val invitation = com.droidlink.app.protocol.DroidLinkPairingInvitation.parse(rawUri) ?: return false
        val targetHost = invitation.hosts.firstOrNull {
            InputGuard.isDirectContinuityPeerAddress(it, lanOnlyStrict = false) && isHostAllowedPolicy?.invoke(it) != false
        }
            ?: invitation.primaryHost
            ?: return false
        disconnectActive()
        dialMac(
            host = targetHost,
            port = invitation.wsPort,
            expectedFingerprint = invitation.certFingerprint.ifBlank { null },
            qrToken = invitation.pairingToken,
            initiatePairing = true,
            userInitiated = true
        )
        return true
    }

    fun pairViaHostAndPin(host: String, port: Int, pinCode: String) {
        disconnectActive()
        dialMac(
            host = host,
            port = port,
            expectedFingerprint = null,
            qrToken = pinCode.trim(),
            initiatePairing = true,
            userInitiated = true
        )
    }

    fun connectOrPairDiscoveredMac(peer: DiscoveredMacPeer, userInitiated: Boolean = true) {
        val trustedMatch = identityStore.findTrustedById(peer.deviceId)
        val certMatches = trustedMatch != null && (
                peer.shortFingerprint.isEmpty() ||
                trustedMatch.certFingerprint.startsWith(peer.shortFingerprint, ignoreCase = true)
        )
        if (!certMatches && !userInitiated && trustedMatch != null) {
            // Certificate changed (Mac reinstalled): wait for 1-tap or QR re-pair instead of failing background HELLO.
            return
        }
        if (userInitiated && !certMatches) {
            disconnectActive()
        }
        dialMac(
            host = peer.hostIp,
            port = peer.controlPort,
            expectedFingerprint = if (certMatches) trustedMatch?.certFingerprint else peer.shortFingerprint.takeIf { it.length >= 16 },
            qrToken = null,
            initiatePairing = !certMatches,
            userInitiated = userInitiated
        )
    }

    fun tryReconnectTrustedMac(mac: TrustedMacDevice, userInitiated: Boolean = false) {
        if (isConnected && !userInitiated) return
        val ip = mac.lastKnownIp?.takeIf { it.isNotBlank() }
        if (ip != null &&
            InputGuard.isDirectContinuityPeerAddress(ip, lanOnlyStrict = false) &&
            isHostAllowedPolicy?.invoke(ip) != false
        ) {
            dialMac(
                host = ip,
                port = mac.controlPort,
                expectedFingerprint = if (userInitiated) null else mac.certFingerprint,
                qrToken = null,
                initiatePairing = false,
                userInitiated = userInitiated
            )
        } else {
            // Fall back to USB adb-forwarded loopback (:47931) when no Wi-Fi IP is cached.
            tryReconnectUsbDirect(
                expectedFingerprint = if (userInitiated) null else mac.certFingerprint,
                userInitiated = userInitiated
            )
        }
    }

    /**
     * Attempts a direct USB loopback reconnect over `127.0.0.1:47931` (`usbWsPort`)
     * without clearing or weakening pinned certificate trust.
     */
    fun tryReconnectUsbDirect(
        expectedFingerprint: String? = null,
        usbPort: Int = WireProtocol.USB_FORWARDED_CONTROL_PORT,
        userInitiated: Boolean = false
    ) {
        if (isConnected && isActiveUsb && !userInitiated) return
        dialMac(
            host = "127.0.0.1",
            port = usbPort,
            expectedFingerprint = expectedFingerprint,
            qrToken = null,
            initiatePairing = false,
            userInitiated = userInitiated
        )
    }

    fun dialMac(
        host: String,
        port: Int,
        expectedFingerprint: String?,
        qrToken: String?,
        initiatePairing: Boolean,
        userInitiated: Boolean = initiatePairing
    ) {
        if (!InputGuard.isDirectContinuityPeerAddress(host, lanOnlyStrict = false) || !InputGuard.isValidPort(port)) {
            events.onPairingFailed("Refused non-local address $host:$port")
            return
        }
        if (isHostAllowedPolicy?.invoke(host) == false) {
            events.onPairingFailed("Blocked by LAN-Only Strict Mode: $host")
            return
        }

        val dialKey = "$host:$port"
        if (initiatePairing || userInitiated) {
            dialingKeys.remove(dialKey)
        } else if (!dialingKeys.add(dialKey)) {
            return
        } else {
            scheduler.schedule({ dialingKeys.remove(dialKey) }, 4, TimeUnit.SECONDS)
        }

        if (!isConnected) {
            events.onLifecycleStateChanged(
                if (initiatePairing || userInitiated) ConnectionLifecycleState.HANDSHAKING
                else ConnectionLifecycleState.PROBING
            )
        }

        val expectedUpper = expectedFingerprint?.uppercase()
        val observedPeerFp = AtomicReference<String?>(null)
        val observedPeerDerB64 = AtomicReference<String?>(null)
        val (sslContext, trustManager) = identityStore.createSslContext(
            requireAlreadyTrusted = false,
            onPeerCertificate = { fp -> observedPeerFp.set(fp) },
            onPeerCertificateDer = { der -> observedPeerDerB64.set(SessionCipher.encodeBase64(der)) }
        )

        val client = sharedBaseClient.newBuilder()
            .sslSocketFactory(sslContext.socketFactory, trustManager)
            .hostnameVerifier(HostnameVerifier { _, _ ->
                val fp = observedPeerFp.get()?.uppercase() ?: return@HostnameVerifier false
                expectedUpper == null || fp.startsWith(expectedUpper)
            })
            .build()

        val req = Request.Builder().url("wss://$host:$port/").build()
        val transportRef = AtomicReference<ActiveTransport.Outbound?>(null)

        val ws = client.newWebSocket(req, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                pendingOutbounds.remove(webSocket)
                dialingKeys.remove(dialKey)

                val peerFp = observedPeerFp.get()?.uppercase()
                if (peerFp == null || !InputGuard.isValidSha256Hex(peerFp)) {
                    webSocket.close(1008, "Missing TLS certificate")
                    events.onPairingFailed("Mac did not present a valid X.509 certificate")
                    return
                }
                if (expectedUpper != null && !peerFp.startsWith(expectedUpper)) {
                    webSocket.close(1008, "Fingerprint mismatch")
                    events.onPairingFailed("Certificate fingerprint mismatch — scan QR or tap Re-Pair")
                    return
                }

                events.onLifecycleStateChanged(ConnectionLifecycleState.HANDSHAKING)
                val handshake = SessionCipher.EphemeralHandshake()
                val outbound = ActiveTransport.Outbound(
                    webSocket = webSocket,
                    host = host,
                    port = port,
                    peerFp = peerFp,
                    peerCertDerBase64 = observedPeerDerB64.get(),
                    userInitiated = userInitiated
                ).also {
                    it.handshake = handshake
                }
                transportRef.set(outbound)

                if (initiatePairing) {
                    val proof = qrToken?.let {
                        WireProtocol.qrPairingProof(
                            token = it,
                            clientFingerprint = identityStore.certificateFingerprint,
                            serverFingerprint = peerFp
                        )
                    }
                    val payload = PairRequestPayload(
                        deviceName = deviceDisplayName,
                        model = deviceModelName,
                        platform = "android",
                        certFingerprint = identityStore.certificateFingerprint,
                        qrProof = proof,
                        transferPort = transferServerPort,
                        ephemeralPubKey = handshake.publicKeyBase64
                    )
                    outbound.sendText(
                        WireProtocol.encodeEnvelope(
                            WireProtocol.MessageType.PAIR_REQUEST,
                            identityStore.localDeviceId,
                            payload
                        )
                    )
                } else {
                    sendHelloOn(outbound, isAck = false, ephemeralPub = handshake.publicKeyBase64)
                }
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                val outbound = transportRef.get() ?: return
                handleIncomingJson(text, outbound)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                pendingOutbounds.remove(webSocket)
                dialingKeys.remove(dialKey)
                onOutboundEnded(transportRef.get())
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                pendingOutbounds.remove(webSocket)
                dialingKeys.remove(dialKey)
                val out = transportRef.get()
                if (out == null && (initiatePairing || userInitiated)) {
                    events.onPairingFailed("Could not reach Mac at $host:$port — ensure DroidLink is open on the same Wi-Fi.")
                    if (!isConnected) events.onLifecycleStateChanged(ConnectionLifecycleState.DISCONNECTED)
                }
                onOutboundEnded(out)
            }
        })
        pendingOutbounds.add(ws)
    }

    private fun onOutboundEnded(outbound: ActiveTransport.Outbound?) {
        handleTransportRemoved(outbound)
    }

    private fun handleTransportRemoved(transport: ActiveTransport?) {
        if (transport == null) return
        var wasActive = false
        var fallbackActive: ActiveTransport? = null
        var remainingMacs: List<TrustedMacDevice> = emptyList()
        synchronized(lock) {
            val macId = transport.trustedMac?.deviceId
            if (macId != null && sessionsByDeviceId[macId] === transport) {
                sessionsByDeviceId.remove(macId)
            } else {
                sessionsByDeviceId.entries.removeAll { it.value === transport }
            }
            if (active === transport) {
                wasActive = true
                fallbackActive = sessionsByDeviceId.values
                    .sortedBy { it.trustedMac?.connectionPriority ?: Int.MAX_VALUE }
                    .firstOrNull()
                active = fallbackActive
            }
            remainingMacs = sessionsByDeviceId.values.mapNotNull { it.trustedMac }
        }
        val activeId = active?.trustedMac?.deviceId
        events.onConnectedMacsChanged(remainingMacs, activeId)
        if (wasActive) {
            val next = fallbackActive
            val nextMac = next?.trustedMac
            if (next != null && nextMac != null) {
                events.onLifecycleStateChanged(ConnectionLifecycleState.CONNECTED)
                events.onCapabilitiesNegotiated(nextMac.deviceId, next.negotiatedCapabilities)
                events.onMacConnected(nextMac, next.isUsb, next.peerHost)
            } else {
                stopKeepalive()
                events.onLifecycleStateChanged(ConnectionLifecycleState.DISCONNECTED)
                events.onMacDisconnected()
            }
        }
    }

    fun sendEncryptedClipboard(payload: ClipboardUpdatePayload): Boolean {
        val cur = active ?: return false
        if (cur.trustedMac == null) return false
        val cipher = cur.sessionCipher
        val outboundPayload = if (cipher != null && payload.textContent != null) {
            payload.copy(
                textContent = null,
                cipherBox = cipher.sealUtf8Base64(payload.textContent)
            )
        } else {
            payload
        }
        return send(WireProtocol.MessageType.CLIPBOARD_UPDATE, outboundPayload)
    }

    fun <T> send(type: String, payload: T): Boolean {
        val cur = active ?: return false
        if (cur.trustedMac == null) return false
        val json = WireProtocol.encodeEnvelope(type, identityStore.localDeviceId, payload)
        return cur.sendText(json)
    }

    fun <T> sendTo(deviceId: String, type: String, payload: T): Boolean {
        val target = synchronized(lock) { sessionsByDeviceId[deviceId] } ?: return false
        if (target.trustedMac == null) return false
        val json = WireProtocol.encodeEnvelope(type, identityStore.localDeviceId, payload)
        return target.sendText(json)
    }

    fun sendRawJson(json: String, targetDeviceId: String? = null): Boolean {
        val target = if (targetDeviceId != null) {
            synchronized(lock) { sessionsByDeviceId[targetDeviceId] } ?: active
        } else {
            active
        } ?: return false
        if (target.trustedMac == null) return false
        return target.sendText(json)
    }

    private fun handleIncomingJson(raw: String, transport: ActiveTransport) {
        val header = WireProtocol.decodeHeader(raw) ?: run {
            transport.close()
            return
        }
        if (!InputGuard.isSafeIdentifier(header.deviceId)) {
            transport.close()
            return
        }
        transport.lastSeenMs = System.currentTimeMillis()
        val actualPeerFp = transport.peerCertFingerprint.uppercase()

        when (header.type) {
            WireProtocol.MessageType.HELLO -> {
                val env = WireProtocol.decodeEnvelopePayload<HelloPayload>(raw) ?: run { transport.close(); return }
                if (env.payload.certFingerprint.uppercase() != actualPeerFp) { transport.close(); return }
                val trusted = identityStore.isTrusted(actualPeerFp)
                if (trusted == null) {
                    // Explicitly inform Mac that trust was reset so 1-tap re-pairing can escalate cleanly!
                    transport.sendText(
                        WireProtocol.encodeEnvelope(
                            WireProtocol.MessageType.HELLO_UNTRUSTED,
                            identityStore.localDeviceId,
                            EmptyPayload()
                        )
                    )
                    scheduler.schedule({ transport.close() }, 200, TimeUnit.MILLISECONDS)
                    return
                }

                val responderHandshake = SessionCipher.EphemeralHandshake()
                transport.sessionCipher = responderHandshake.derivePeerCipher(
                    peerPublicBase64 = env.payload.ephemeralPubKey,
                    localCertFingerprint = identityStore.certificateFingerprint,
                    peerCertFingerprint = actualPeerFp
                )

                val negotiated = ProtocolNegotiator.negotiate(
                    localVersion = WireProtocol.VERSION,
                    peerVersion = env.payload.protocolVersion,
                    localCapabilities = WireProtocol.Capabilities.defaultV2,
                    peerCapabilities = env.payload.capabilities
                )
                transport.negotiatedCapabilities = negotiated

                val updated = trusted.copy(
                    deviceId = env.deviceId,
                    name = InputGuard.sanitizeLabel(env.payload.deviceName, trusted.name),
                    model = InputGuard.sanitizeLabel(env.payload.model, trusted.model),
                    lastKnownIp = if (!transport.isUsb && InputGuard.isDirectContinuityPeerAddress(transport.peerHost, lanOnlyStrict = false)) transport.peerHost else trusted.lastKnownIp,
                    controlPort = env.payload.controlPort,
                    transferPort = env.payload.transferPort,
                    lastSeenAtMs = System.currentTimeMillis(),
                    certDERBase64 = transport.peerCertDerBase64 ?: trusted.certDERBase64
                )
                identityStore.saveTrustedDevice(updated)
                promoteTransport(transport, updated)
                sendHelloOn(transport, isAck = true, ephemeralPub = responderHandshake.publicKeyBase64)
            }

            WireProtocol.MessageType.HELLO_UNTRUSTED -> {
                val host = transport.peerHost
                val port = transport.peerPort
                val shouldEscalate = transport.userInitiated
                transport.close()
                if (shouldEscalate && InputGuard.isDirectContinuityPeerAddress(host, lanOnlyStrict = false)) {
                    dialMac(
                        host = host,
                        port = port,
                        expectedFingerprint = null,
                        qrToken = null,
                        initiatePairing = true,
                        userInitiated = true
                    )
                } else {
                    val reason = "Trust Reset — Re-pair required (Mac does not recognize this device)"
                    events.onPairingFailed(reason)
                    events.onTrustResetRequired(reason)
                }
            }

            WireProtocol.MessageType.HELLO_ACK -> {
                val env = WireProtocol.decodeEnvelopePayload<HelloPayload>(raw) ?: run { transport.close(); return }
                if (env.payload.certFingerprint.uppercase() != actualPeerFp) { transport.close(); return }
                val trusted = identityStore.isTrusted(actualPeerFp)
                if (trusted == null) {
                    if (transport.userInitiated) {
                        val host = transport.peerHost
                        val port = transport.peerPort
                        transport.close()
                        dialMac(host, port, null, null, initiatePairing = true, userInitiated = true)
                    } else {
                        transport.close()
                    }
                    return
                }

                transport.sessionCipher = transport.handshake?.derivePeerCipher(
                    peerPublicBase64 = env.payload.ephemeralPubKey,
                    localCertFingerprint = identityStore.certificateFingerprint,
                    peerCertFingerprint = actualPeerFp
                )

                val negotiated = ProtocolNegotiator.negotiate(
                    localVersion = WireProtocol.VERSION,
                    peerVersion = env.payload.protocolVersion,
                    localCapabilities = WireProtocol.Capabilities.defaultV2,
                    peerCapabilities = env.payload.capabilities
                )
                transport.negotiatedCapabilities = negotiated

                val updated = trusted.copy(
                    deviceId = env.deviceId,
                    name = InputGuard.sanitizeLabel(env.payload.deviceName, trusted.name),
                    model = InputGuard.sanitizeLabel(env.payload.model, trusted.model),
                    lastKnownIp = if (!transport.isUsb && InputGuard.isDirectContinuityPeerAddress(transport.peerHost, lanOnlyStrict = false)) transport.peerHost else trusted.lastKnownIp,
                    controlPort = env.payload.controlPort,
                    transferPort = env.payload.transferPort,
                    lastSeenAtMs = System.currentTimeMillis(),
                    certDERBase64 = transport.peerCertDerBase64 ?: trusted.certDERBase64
                )
                identityStore.saveTrustedDevice(updated)
                promoteTransport(transport, updated)
            }

            WireProtocol.MessageType.PAIR_REQUEST -> {
                val env = WireProtocol.decodeEnvelopePayload<PairRequestPayload>(raw) ?: run { transport.close(); return }
                if (env.payload.certFingerprint.uppercase() != actualPeerFp) { transport.close(); return }
                handleInboundPairRequest(env, actualPeerFp, transport)
            }

            WireProtocol.MessageType.PAIR_RESPONSE -> {
                val env = WireProtocol.decodeEnvelopePayload<PairResponsePayload>(raw) ?: run { transport.close(); return }
                if (env.payload.certFingerprint.uppercase() != actualPeerFp) { transport.close(); return }
                if (env.payload.accepted) {
                    transport.sessionCipher = transport.handshake?.derivePeerCipher(
                        peerPublicBase64 = env.payload.ephemeralPubKey,
                        localCertFingerprint = identityStore.certificateFingerprint,
                        peerCertFingerprint = actualPeerFp
                    )
                    val now = System.currentTimeMillis()
                    val trusted = TrustedMacDevice(
                        deviceId = env.deviceId,
                        name = InputGuard.sanitizeLabel(env.payload.deviceName, "Mac"),
                        model = InputGuard.sanitizeLabel(env.payload.model, "Mac"),
                        certFingerprint = actualPeerFp,
                        lastKnownIp = if (!transport.isUsb && InputGuard.isDirectContinuityPeerAddress(transport.peerHost, lanOnlyStrict = false)) transport.peerHost else null,
                        controlPort = transport.peerPort,
                        transferPort = env.payload.transferPort,
                        pairedAtMs = now,
                        lastSeenAtMs = now,
                        certDERBase64 = transport.peerCertDerBase64
                    )
                    identityStore.saveTrustedDevice(trusted)
                    promoteTransport(transport, trusted)
                } else {
                    events.onPairingFailed(env.payload.reason ?: "Mac declined pairing")
                    if (!isConnected) events.onLifecycleStateChanged(ConnectionLifecycleState.DISCONNECTED)
                    transport.close()
                }
            }

            else -> {
                val isPromoted = synchronized(lock) {
                    val macId = transport.trustedMac?.deviceId
                    (active === transport && transport.trustedMac != null) ||
                        (macId != null && sessionsByDeviceId[macId] === transport)
                }
                if (!isPromoted) {
                    transport.close()
                    return
                }
                dispatchAuthenticatedMessage(header.type, raw, transport)
            }
        }
    }

    private fun handleInboundPairRequest(
        env: WireEnvelope<PairRequestPayload>,
        actualPeerFp: String,
        transport: ActiveTransport
    ) {
        val existingTrust = identityStore.isTrusted(actualPeerFp)
        if (existingTrust != null) {
            val responderHandshake = SessionCipher.EphemeralHandshake()
            transport.sessionCipher = responderHandshake.derivePeerCipher(
                peerPublicBase64 = env.payload.ephemeralPubKey,
                localCertFingerprint = identityStore.certificateFingerprint,
                peerCertFingerprint = actualPeerFp
            )
            val resp = PairResponsePayload(
                accepted = true,
                deviceName = deviceDisplayName,
                model = deviceModelName,
                certFingerprint = identityStore.certificateFingerprint,
                reason = null,
                transferPort = transferServerPort,
                ephemeralPubKey = responderHandshake.publicKeyBase64
            )
            transport.sendText(WireProtocol.encodeEnvelope(WireProtocol.MessageType.PAIR_RESPONSE, identityStore.localDeviceId, resp))
            val updated = existingTrust.copy(
                deviceId = env.deviceId,
                lastKnownIp = if (!transport.isUsb && InputGuard.isDirectContinuityPeerAddress(transport.peerHost, lanOnlyStrict = false)) transport.peerHost else existingTrust.lastKnownIp,
                transferPort = env.payload.transferPort,
                lastSeenAtMs = System.currentTimeMillis(),
                certDERBase64 = transport.peerCertDerBase64 ?: existingTrust.certDERBase64
            )
            identityStore.saveTrustedDevice(updated)
            promoteTransport(transport, updated)
            return
        }

        val promptId = UUID.randomUUID().toString()
        val sas = WireProtocol.sasCode(actualPeerFp, identityStore.certificateFingerprint)
        val prompt = PendingMacPairingPrompt(
            promptId = promptId,
            deviceId = env.deviceId,
            deviceName = InputGuard.sanitizeLabel(env.payload.deviceName, "Mac"),
            model = InputGuard.sanitizeLabel(env.payload.model, "Mac"),
            certFingerprint = actualPeerFp,
            sasCode = sas
        )
        synchronized(lock) {
            pendingPrompts[promptId] = { accepted ->
                val responderHandshake = if (accepted) SessionCipher.EphemeralHandshake() else null
                if (accepted && responderHandshake != null) {
                    transport.sessionCipher = responderHandshake.derivePeerCipher(
                        peerPublicBase64 = env.payload.ephemeralPubKey,
                        localCertFingerprint = identityStore.certificateFingerprint,
                        peerCertFingerprint = actualPeerFp
                    )
                }
                val resp = PairResponsePayload(
                    accepted = accepted,
                    deviceName = deviceDisplayName,
                    model = deviceModelName,
                    certFingerprint = identityStore.certificateFingerprint,
                    reason = if (accepted) null else "Declined on Android",
                    transferPort = transferServerPort,
                    ephemeralPubKey = responderHandshake?.publicKeyBase64
                )
                transport.sendText(
                    WireProtocol.encodeEnvelope(
                        WireProtocol.MessageType.PAIR_RESPONSE,
                        identityStore.localDeviceId,
                        resp
                    )
                )
                if (accepted) {
                    val now = System.currentTimeMillis()
                    val trusted = TrustedMacDevice(
                        deviceId = env.deviceId,
                        name = prompt.deviceName,
                        model = prompt.model,
                        certFingerprint = actualPeerFp,
                        lastKnownIp = if (!transport.isUsb && InputGuard.isDirectContinuityPeerAddress(transport.peerHost, lanOnlyStrict = false)) transport.peerHost else null,
                        controlPort = WireProtocol.DEFAULT_CONTROL_PORT,
                        transferPort = env.payload.transferPort,
                        pairedAtMs = now,
                        lastSeenAtMs = now,
                        certDERBase64 = transport.peerCertDerBase64
                    )
                    identityStore.saveTrustedDevice(trusted)
                    promoteTransport(transport, trusted)
                } else {
                    if (!isConnected) events.onLifecycleStateChanged(ConnectionLifecycleState.DISCONNECTED)
                    transport.close()
                }
            }
        }
        events.onPairingApprovalNeeded(prompt)
    }

    private fun dispatchAuthenticatedMessage(type: String, raw: String, transport: ActiveTransport) {
        when (type) {
            WireProtocol.MessageType.PING -> {
                WireProtocol.decodeEnvelopePayload<PingPongPayload>(raw)?.let {
                    transport.sendText(WireProtocol.encodeEnvelope(WireProtocol.MessageType.PONG, identityStore.localDeviceId, it.payload))
                }
            }
            WireProtocol.MessageType.PONG -> {
                WireProtocol.decodeEnvelopePayload<PingPongPayload>(raw)?.let {
                    val rtt = (System.currentTimeMillis() - it.payload.sentAtMs).coerceAtLeast(1L).toInt()
                    lastMeasuredRttMs = rtt
                    events.onLatencyMeasured(rtt)
                }
            }
            WireProtocol.MessageType.PAIR_REVOKE -> {
                events.onV2EnvelopeReceived(raw)
                transport.trustedMac?.let { identityStore.revokeTrustedDevice(it.deviceId) }
                events.onTrustResetRequired("Trust Reset — Re-pair required (unpaired by Mac)")
                disconnectActive()
            }
            WireProtocol.MessageType.CLIPBOARD_UPDATE -> {
                WireProtocol.decodeEnvelopePayload<ClipboardUpdatePayload>(raw)?.let { env ->
                    val rawClip = env.payload
                    val unsealed = if (rawClip.cipherBox != null && transport.sessionCipher != null) {
                        val clear = transport.sessionCipher?.openUtf8Base64(rawClip.cipherBox) ?: return
                        rawClip.copy(textContent = clear, cipherBox = null)
                    } else {
                        rawClip
                    }
                    events.onClipboardReceived(unsealed)
                }
            }
            WireProtocol.MessageType.NOTIFICATION_REPLY,
            WireProtocol.MessageType.NOTIFICATION_DISMISS -> {
                routeNotificationEnvelope(type, raw)
            }
            WireProtocol.MessageType.CALL_ACTION -> {
                WireProtocol.decodeEnvelopePayload<CallActionPayload>(raw)?.let { events.onCallActionRequested(it.payload) }
            }
            WireProtocol.MessageType.SMS_REPLY -> {
                WireProtocol.decodeEnvelopePayload<SmsReplyPayload>(raw)?.let { events.onSmsReplyRequested(it.payload) }
            }
            WireProtocol.MessageType.TRANSFER_OFFER -> {
                WireProtocol.decodeEnvelopePayload<TransferOfferPayload>(raw)?.let {
                    events.onTransferOfferReceived(it.payload, transport.peerHost)
                }
            }
            WireProtocol.MessageType.TRANSFER_ACCEPT, WireProtocol.MessageType.TRANSFER_REJECT -> {
                WireProtocol.decodeEnvelopePayload<TransferDecisionPayload>(raw)?.let {
                    events.onTransferDecisionReceived(it.payload)
                }
            }
            WireProtocol.MessageType.TRANSFER_CANCEL -> {
                WireProtocol.decodeEnvelopePayload<TransferCancelPayload>(raw)?.let {
                    events.onTransferCancelReceived(it.payload)
                }
            }
            WireProtocol.MessageType.TRANSFER_COMPLETE -> {
                WireProtocol.decodeEnvelopePayload<TransferCompletePayload>(raw)?.let {
                    events.onTransferCompleteReceived(it.payload)
                }
            }
            WireProtocol.MessageType.URL_SHARE -> {
                WireProtocol.decodeEnvelopePayload<UrlSharePayload>(raw)?.let { events.onUrlShared(it.payload) }
            }
            WireProtocol.MessageType.TEXT_SHARE -> {
                WireProtocol.decodeEnvelopePayload<TextSharePayload>(raw)?.let { events.onTextShared(it.payload) }
            }
            else -> {
                events.onV2EnvelopeReceived(raw)
            }
        }
    }

    private fun promoteTransport(transport: ActiveTransport, mac: TrustedMacDevice) {
        transport.trustedMac = mac
        var becameActive = false
        var snapshot: List<TrustedMacDevice> = emptyList()
        synchronized(lock) {
            val existingForSameMac = sessionsByDeviceId[mac.deviceId]
            if (existingForSameMac != null && existingForSameMac !== transport) {
                if (existingForSameMac.isUsb && !transport.isUsb) {
                    transport.close()
                    return
                }
                if (existingForSameMac.isUsb == transport.isUsb && !transport.userInitiated) {
                    val existingInitiator = if (existingForSameMac is ActiveTransport.Outbound) identityStore.localDeviceId else mac.deviceId
                    val incomingInitiator = if (transport is ActiveTransport.Outbound) identityStore.localDeviceId else mac.deviceId
                    if (existingInitiator <= incomingInitiator) {
                        transport.close()
                        return
                    }
                }
                existingForSameMac.close()
            }
            sessionsByDeviceId[mac.deviceId] = transport

            val curActive = active
            val shouldActivate = curActive == null ||
                curActive === existingForSameMac ||
                transport.userInitiated ||
                (transport.isUsb && !curActive.isUsb) ||
                mac.connectionPriority < (curActive.trustedMac?.connectionPriority ?: Int.MAX_VALUE)

            if (shouldActivate) {
                active = transport
                becameActive = true
            }
            snapshot = sessionsByDeviceId.values.mapNotNull { it.trustedMac }
        }
        startKeepaliveIfNeeded()
        events.onCapabilitiesNegotiated(mac.deviceId, transport.negotiatedCapabilities)
        events.onConnectedMacsChanged(snapshot, active?.trustedMac?.deviceId)
        if (becameActive) {
            events.onLifecycleStateChanged(ConnectionLifecycleState.CONNECTED)
            events.onMacConnected(mac, transport.isUsb, transport.peerHost)
        }
    }

    private fun sendHelloOn(transport: ActiveTransport, isAck: Boolean, ephemeralPub: String?) {
        val payload = HelloPayload(
            deviceName = deviceDisplayName,
            platform = "android",
            model = deviceModelName,
            osVersion = osVersionName,
            controlPort = wsServer.boundPort,
            transferPort = transferServerPort,
            certFingerprint = identityStore.certificateFingerprint,
            capabilities = WireProtocol.Capabilities.defaultV2,
            ephemeralPubKey = ephemeralPub,
            protocolVersion = WireProtocol.VERSION
        )
        val msgType = if (isAck) WireProtocol.MessageType.HELLO_ACK else WireProtocol.MessageType.HELLO
        transport.sendText(WireProtocol.encodeEnvelope(msgType, identityStore.localDeviceId, payload))
    }

    /**
     * Routes `notification_reply` and `notification_dismiss` using structured JSON payload key inspection
     * (`payload.has("key")` -> Protocol V2) instead of fragile raw substring matching.
     */
    internal fun routeNotificationEnvelope(type: String, raw: String) {
        if (isV2NotificationEnvelope(raw)) {
            events.onV2EnvelopeReceived(raw)
            return
        }
        when (type) {
            WireProtocol.MessageType.NOTIFICATION_REPLY -> {
                WireProtocol.decodeEnvelopePayload<NotificationReplyPayload>(raw)
                    ?.let { events.onNotificationReplyRequested(it.payload) }
            }
            WireProtocol.MessageType.NOTIFICATION_DISMISS -> {
                WireProtocol.decodeEnvelopePayload<NotificationDismissPayload>(raw)
                    ?.let { events.onNotificationDismissRequested(it.payload.notifKey) }
            }
        }
    }

    companion object {
        const val ACTIVE_PING_INTERVAL_MS: Long = 10_000L
        const val ACTIVE_PONG_TIMEOUT_MS: Long = 28_000L
        const val IDLE_PING_INTERVAL_MS: Long = 40_000L
        const val IDLE_PONG_TIMEOUT_MS: Long = 100_000L

        internal fun isV2NotificationEnvelope(raw: String): Boolean {
            return runCatching {
                val root = WireProtocol.gson.fromJson(raw, JsonObject::class.java) ?: return false
                val payloadElement = root.get("payload") ?: return false
                if (!payloadElement.isJsonObject) return false
                payloadElement.asJsonObject.has("key")
            }.getOrDefault(false)
        }
    }
}
