package com.droidlink.app.network

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.NetworkEndpointDescriptor
import com.droidlink.app.protocol.NetworkEndpointsPayload
import com.droidlink.app.protocol.P2pIceSignalPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.macconnect.app.network.NetworkStateMonitor
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.nio.ByteBuffer
import java.security.SecureRandom
import java.util.Base64
import java.util.UUID

enum class ZeroDevTransportMode(val wireId: String, val displayName: String, val priority: Int) {
    USB_TETHERING("usb_tethering", "USB Tethering (Zero-ADB)", 10),
    WIFI_LAN_OR_HOTSPOT("wifi_lan", "Direct Wi-Fi / Hotspot", 20),
    MESH_VPN("mesh_vpn", "Mesh VPN (Tailscale/WG)", 30),
    P2P_WEBRTC_ICE("p2p_ice", "P2P STUN / ICE Relay", 40);

    companion object {
        fun fromWireId(id: String): ZeroDevTransportMode = when (id.lowercase()) {
            "usb_tethering" -> USB_TETHERING
            "wifi_lan", "hotspot", "wifi_direct" -> WIFI_LAN_OR_HOTSPOT
            "mesh_vpn", "tailscale", "wireguard" -> MESH_VPN
            "p2p_ice", "webrtc" -> P2P_WEBRTC_ICE
            else -> WIFI_LAN_OR_HOTSPOT
        }
    }
}

data class LocalHotspotInfo(
    val active: Boolean = false,
    val ssid: String? = null,
    val passphrase: String? = null,
    val qrPayload: String? = null,
    val ipAddress: String? = null,
    val statusMessage: String? = null
)

data class StunReflexiveEndpoint(
    val ip: String,
    val port: Int,
    val stunServer: String
)

data class MultiNetworkUiState(
    val activeMode: ZeroDevTransportMode = ZeroDevTransportMode.WIFI_LAN_OR_HOTSPOT,
    val usbTetheringIp: String? = null,
    val usbTetheringInterface: String? = null,
    val wifiLanIp: String? = null,
    val meshVpnIp: String? = null,
    val meshVpnType: String? = null,
    val stunReflexive: StunReflexiveEndpoint? = null,
    val p2pHolePunchReady: Boolean = false,
    val localHotspot: LocalHotspotInfo = LocalHotspotInfo(),
    val localEndpoints: List<NetworkEndpointDescriptor> = emptyList(),
    val peerEndpoints: List<NetworkEndpointDescriptor> = emptyList(),
    val lastUpdatedMs: Long = 0L,
    val statusDetail: String = "Scanning Zero-Developer-Options transports…"
)

/**
 * 4-Mode Zero-Developer-Options Multi-Network Transport Engine for Android:
 * 1. Direct Wi-Fi LAN / Wi-Fi Direct / Android `LocalOnlyHotspot` (WPA2 QR + Passphrase)
 * 2. Zero-ADB USB Tethering (`rndis*` / `ncm*` / `usb*` IPv4 detection — zero USB Debugging!)
 * 3. Mesh VPN Auto-Discovery (Tailscale `100.64.0.0/10` CGNAT & WireGuard `tun*`/`wg*`)
 * 4. P2P STUN/ICE UDP Hole-Punching (RFC 5389 STUN Binding + `p2p_ice_signal` exchange)
 *
 * Ranks all discovered peer endpoints deterministically:
 * USB Tethering -> Direct Wi-Fi / Hotspot -> Mesh VPN -> P2P STUN/ICE.
 */
class MultiNetworkTransportManager(
    context: Context,
    private val router: DroidLinkTransportRouter? = null,
    var lanOnlyStrictModeProvider: () -> Boolean = { false }
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.NETWORK_ENDPOINTS,
        MessageTypes.P2P_ICE_SIGNAL
    )

    private val _state = MutableStateFlow(MultiNetworkUiState())
    val state: StateFlow<MultiNetworkUiState> = _state.asStateFlow()

    private var hotspotReservation: WifiManager.LocalOnlyHotspotReservation? = null
    @Volatile
    private var p2pUdpSocket: DatagramSocket? = null

    fun refreshLocalInterfaces(publishToPeer: Boolean = true) {
        val strictLanOnly = lanOnlyStrictModeProvider()
        val discovered = scanNetworkInterfaces().filter { ep ->
            VpnPeerEndpointResolver.evaluateEndpoint(
                host = ep.host,
                port = ep.port,
                interfaceName = ep.interfaceName,
                explicitMode = ep.mode,
                lanOnlyStrictMode = strictLanOnly
            ).allowed
        }
        val usb = discovered.firstOrNull { it.mode == ZeroDevTransportMode.USB_TETHERING.wireId }
        val wifi = discovered.firstOrNull {
            it.mode == ZeroDevTransportMode.WIFI_LAN_OR_HOTSPOT.wireId || it.mode == "hotspot"
        }
        val vpn = if (strictLanOnly) null else discovered.firstOrNull { it.mode == ZeroDevTransportMode.MESH_VPN.wireId }

        val current = _state.value
        val combined = buildList {
            addAll(discovered)
            if (!strictLanOnly) {
                current.stunReflexive?.let { stun ->
                    add(
                        NetworkEndpointDescriptor(
                            mode = ZeroDevTransportMode.P2P_WEBRTC_ICE.wireId,
                            host = stun.ip,
                            port = stun.port,
                            priority = ZeroDevTransportMode.P2P_WEBRTC_ICE.priority,
                            interfaceName = "stun-udp"
                        )
                    )
                }
            }
        }.sortedBy { it.priority }

        val bestMode = when {
            usb != null -> ZeroDevTransportMode.USB_TETHERING
            wifi != null || current.localHotspot.active -> ZeroDevTransportMode.WIFI_LAN_OR_HOTSPOT
            vpn != null -> ZeroDevTransportMode.MESH_VPN
            current.stunReflexive != null -> ZeroDevTransportMode.P2P_WEBRTC_ICE
            else -> ZeroDevTransportMode.WIFI_LAN_OR_HOTSPOT
        }

        val vpnLabel = vpn?.let {
            if (isTailscaleCgnatIp(it.host)) "Tailscale" else "WireGuard"
        }

        val status = buildString {
            append(bestMode.displayName)
            usb?.let { append(" · USB ${it.host}") }
            wifi?.let { append(" · Wi-Fi ${it.host}") }
            vpn?.let { append(" · ${vpnLabel ?: "VPN"} ${it.host}") }
        }

        _state.value = current.copy(
            activeMode = bestMode,
            usbTetheringIp = usb?.host,
            usbTetheringInterface = usb?.interfaceName,
            wifiLanIp = wifi?.host,
            meshVpnIp = vpn?.host,
            meshVpnType = vpnLabel,
            localEndpoints = combined,
            lastUpdatedMs = System.currentTimeMillis(),
            statusDetail = status
        )

        if (publishToPeer) {
            scope.launch { broadcastEndpointsToPeer() }
        }
    }

    /**
     * Mode 1: Starts Android's built-in `WifiManager.startLocalOnlyHotspot` (Zero-Dev offline
     * Wi-Fi bridge with auto-generated WPA2 SSID + passphrase + scannable QR code).
     */
    @SuppressLint("MissingPermission")
    fun startLocalOnlyHotspot() {
        val permRequired = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.NEARBY_WIFI_DEVICES
        } else {
            Manifest.permission.ACCESS_FINE_LOCATION
        }
        if (ContextCompat.checkSelfPermission(appContext, permRequired) != PackageManager.PERMISSION_GRANTED) {
            _state.value = _state.value.copy(
                localHotspot = _state.value.localHotspot.copy(
                    active = false,
                    statusMessage = "Grant Nearby Wi-Fi / Location permission to start Local Hotspot"
                )
            )
            return
        }

        val wm = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
        if (wm == null) {
            _state.value = _state.value.copy(
                localHotspot = LocalHotspotInfo(active = false, statusMessage = "Wi-Fi service unavailable")
            )
            return
        }

        stopLocalOnlyHotspot()
        try {
            wm.startLocalOnlyHotspot(
                object : WifiManager.LocalOnlyHotspotCallback() {
                    override fun onStarted(reservation: WifiManager.LocalOnlyHotspotReservation) {
                        hotspotReservation = reservation
                        val (ssid, pass) = extractHotspotCredentials(reservation)
                        val qr = if (!ssid.isNullOrBlank() && !pass.isNullOrBlank()) {
                            NetworkStateMonitor.buildWifiQrPayload(ssid, pass)
                        } else null
                        val hotspotIp = scanNetworkInterfaces()
                            .firstOrNull { it.interfaceName?.startsWith("ap") == true || it.interfaceName?.startsWith("swlan") == true || it.interfaceName?.startsWith("wlan") == true }
                            ?.host
                        _state.value = _state.value.copy(
                            localHotspot = LocalHotspotInfo(
                                active = true,
                                ssid = ssid,
                                passphrase = pass,
                                qrPayload = qr,
                                ipAddress = hotspotIp,
                                statusMessage = "Local Hotspot live — connect Mac to \"$ssid\""
                            )
                        )
                        refreshLocalInterfaces(publishToPeer = true)
                    }

                    override fun onStopped() {
                        hotspotReservation = null
                        _state.value = _state.value.copy(
                            localHotspot = LocalHotspotInfo(active = false, statusMessage = "Local Hotspot stopped")
                        )
                        refreshLocalInterfaces(publishToPeer = false)
                    }

                    override fun onFailed(reason: Int) {
                        hotspotReservation = null
                        val detail = when (reason) {
                            ERROR_NO_CHANNEL -> "No Wi-Fi channel available"
                            ERROR_TETHERING_DISALLOWED -> "Hotspot disallowed by policy"
                            ERROR_INCOMPATIBLE_MODE -> "Turn off system Hotspot before starting Local Hotspot"
                            else -> "Hotspot start failed (code $reason)"
                        }
                        _state.value = _state.value.copy(
                            localHotspot = LocalHotspotInfo(active = false, statusMessage = detail)
                        )
                    }
                },
                Handler(Looper.getMainLooper())
            )
        } catch (ex: Exception) {
            _state.value = _state.value.copy(
                localHotspot = LocalHotspotInfo(
                    active = false,
                    statusMessage = "Local Hotspot error: ${ex.message}"
                )
            )
        }
    }

    fun stopLocalOnlyHotspot() {
        runCatching { hotspotReservation?.close() }
        hotspotReservation = null
        if (_state.value.localHotspot.active) {
            _state.value = _state.value.copy(
                localHotspot = LocalHotspotInfo(active = false, statusMessage = null)
            )
        }
    }

    /**
     * Mode 4: Executes an RFC 5389 STUN Binding Request over UDP to discover this device's
     * external reflexive IP:port for NAT hole-punching when LAN/AP isolation blocks direct TCP.
     */
    fun probeStunAndSignalP2p(
        stunHost: String = DEFAULT_STUN_HOST,
        stunPort: Int = DEFAULT_STUN_PORT
    ) {
        if (lanOnlyStrictModeProvider()) {
            _state.value = _state.value.copy(
                stunReflexive = null,
                p2pHolePunchReady = false,
                statusDetail = "Direct VPN & P2P STUN disabled while LAN-Only Strict Mode is enabled"
            )
            return
        }
        scope.launch {
            val reflexive = discoverStunReflexiveAddress(stunHost, stunPort)
            if (reflexive != null) {
                _state.value = _state.value.copy(
                    stunReflexive = reflexive,
                    p2pHolePunchReady = true
                )
                refreshLocalInterfaces(publishToPeer = true)
                sendIceCandidateToPeer(reflexive)
            } else {
                _state.value = _state.value.copy(
                    p2pHolePunchReady = false,
                    statusDetail = "STUN probe unreachable (offline or UDP 19302 blocked)"
                )
            }
        }
    }

    /**
     * Returns deduplicated Mac host IPs ranked strictly by Zero-Dev transport priority:
     * 1. USB Tethering (10)
     * 2. Direct Wi-Fi / Hotspot (20)
     * 3. Mesh VPN — Tailscale / WireGuard (30) [only when lanOnlyStrictMode == false]
     * 4. P2P STUN / ICE Reflexive (40) [only when lanOnlyStrictMode == false]
     * followed by any caller-supplied fallback hosts (e.g., mDNS/cached Mac IP).
     */
    fun rankedPeerHosts(
        fallbackHosts: List<String> = emptyList(),
        lanOnlyStrictMode: Boolean = lanOnlyStrictModeProvider()
    ): List<String> {
        return rankCandidateHosts(_state.value.peerEndpoints, fallbackHosts, lanOnlyStrictMode)
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.NETWORK_ENDPOINTS -> {
                val payload = runCatching {
                    ProtocolCodec.decodePayload(envelope, NetworkEndpointsPayload.serializer())
                }.getOrNull() ?: return
                val sorted = payload.endpoints
                    .filter { it.host.isNotBlank() && it.host != "127.0.0.1" }
                    .sortedBy { it.priority }
                _state.value = _state.value.copy(
                    peerEndpoints = sorted,
                    lastUpdatedMs = System.currentTimeMillis()
                )
            }

            MessageTypes.P2P_ICE_SIGNAL -> {
                if (lanOnlyStrictModeProvider()) return
                val signal = runCatching {
                    ProtocolCodec.decodePayload(envelope, P2pIceSignalPayload.serializer())
                }.getOrNull() ?: return
                val peerIp = signal.candidateIp ?: return
                val peerPort = signal.candidatePort ?: return
                if (peerPort in 1024..65535) {
                    sendUdpHolePunchProbe(peerIp, peerPort, signal.sessionId)
                    if (signal.kind != "punch_ack") {
                        val localStun = _state.value.stunReflexive
                            ?: discoverStunReflexiveAddress(DEFAULT_STUN_HOST, DEFAULT_STUN_PORT)
                        if (localStun != null) {
                            _state.value = _state.value.copy(stunReflexive = localStun, p2pHolePunchReady = true)
                            runCatching {
                                router?.send(
                                    type = MessageTypes.P2P_ICE_SIGNAL,
                                    payload = P2pIceSignalPayload(
                                        sessionId = signal.sessionId,
                                        kind = "punch_ack",
                                        candidateIp = localStun.ip,
                                        candidatePort = localStun.port,
                                        ufrag = signal.ufrag
                                    ),
                                    serializer = P2pIceSignalPayload.serializer(),
                                    targetDeviceId = envelope.deviceId
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    suspend fun broadcastEndpointsToPeer() {
        val current = _state.value
        val r = router ?: return
        if (current.localEndpoints.isEmpty()) return
        runCatching {
            r.send(
                type = MessageTypes.NETWORK_ENDPOINTS,
                payload = NetworkEndpointsPayload(
                    endpoints = current.localEndpoints,
                    activeMode = current.activeMode.wireId,
                    stunReflexiveIp = current.stunReflexive?.ip,
                    stunReflexivePort = current.stunReflexive?.port
                ),
                serializer = NetworkEndpointsPayload.serializer()
            )
        }
    }

    private suspend fun sendIceCandidateToPeer(reflexive: StunReflexiveEndpoint) {
        val r = router ?: return
        val keyBytes = ByteArray(32).also { SecureRandom().nextBytes(it) }
        val keyB64 = Base64.getEncoder().encodeToString(keyBytes)
        runCatching {
            r.send(
                type = MessageTypes.P2P_ICE_SIGNAL,
                payload = P2pIceSignalPayload(
                    sessionId = UUID.randomUUID().toString(),
                    kind = "candidate",
                    candidateIp = reflexive.ip,
                    candidatePort = reflexive.port,
                    ufrag = UUID.randomUUID().toString().take(8),
                    keyMaterialB64 = keyB64
                ),
                serializer = P2pIceSignalPayload.serializer()
            )
        }
    }

    private suspend fun sendUdpHolePunchProbe(ip: String, port: Int, sessionId: String) = withContext(Dispatchers.IO) {
        runCatching {
            val sock = p2pUdpSocket?.takeIf { !it.isClosed } ?: DatagramSocket().also {
                it.reuseAddress = true
                p2pUdpSocket = it
            }
            val payload = "DLP2P3:$sessionId".toByteArray(Charsets.UTF_8)
            val addr = InetAddress.getByName(ip)
            repeat(3) {
                sock.send(DatagramPacket(payload, payload.size, addr, port))
            }
        }
    }

    private suspend fun discoverStunReflexiveAddress(
        stunHost: String,
        stunPort: Int
    ): StunReflexiveEndpoint? = withContext(Dispatchers.IO) {
        val txId = ByteArray(12).also { SecureRandom().nextBytes(it) }
        val requestBytes = buildStunBindingRequest(txId)
        var sock: DatagramSocket? = null
        try {
            sock = p2pUdpSocket?.takeIf { !it.isClosed } ?: DatagramSocket().also {
                it.reuseAddress = true
                p2pUdpSocket = it
            }
            sock.soTimeout = 3_500
            val target = InetSocketAddress(stunHost, stunPort)
            sock.send(DatagramPacket(requestBytes, requestBytes.size, target))

            val rxBuf = ByteArray(512)
            val rxPacket = DatagramPacket(rxBuf, rxBuf.size)
            sock.receive(rxPacket)
            val parsed = parseStunBindingResponse(rxBuf, rxPacket.length, txId) ?: return@withContext null
            StunReflexiveEndpoint(ip = parsed.first, port = parsed.second, stunServer = "$stunHost:$stunPort")
        } catch (_: Exception) {
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun extractHotspotCredentials(reservation: WifiManager.LocalOnlyHotspotReservation): Pair<String?, String?> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val cfg = reservation.softApConfiguration
            val ssid = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                cfg.wifiSsid?.bytes?.toString(Charsets.UTF_8) ?: cfg.ssid
            } else {
                cfg.ssid
            }
            return ssid to cfg.passphrase
        }
        val legacy = reservation.wifiConfiguration
        return legacy?.SSID to legacy?.preSharedKey
    }

    fun release() {
        stopLocalOnlyHotspot()
        runCatching { p2pUdpSocket?.close() }
        p2pUdpSocket = null
    }

    companion object {
        const val DEFAULT_STUN_HOST = "stun.l.google.com"
        const val DEFAULT_STUN_PORT = 19302
        private const val STUN_MAGIC_COOKIE: Int = 0x2112A442
        private const val STUN_BINDING_REQUEST: Short = 0x0001
        private const val STUN_BINDING_SUCCESS: Int = 0x0101
        private const val STUN_ATTR_MAPPED_ADDRESS: Int = 0x0001
        private const val STUN_ATTR_XOR_MAPPED_ADDRESS: Int = 0x0020

        /**
         * Scans all active non-loopback IPv4 interfaces on Android and classifies them into
         * Mode 1 (Direct Wi-Fi / Hotspot), Mode 2 (Zero-ADB USB Tethering), and Mode 3 (Mesh VPN).
         */
        fun scanNetworkInterfaces(): List<NetworkEndpointDescriptor> {
            val results = mutableListOf<NetworkEndpointDescriptor>()
            runCatching {
                val ifaces = NetworkInterface.getNetworkInterfaces() ?: return@runCatching
                while (ifaces.hasMoreElements()) {
                    val iface = ifaces.nextElement()
                    if (!iface.isUp || iface.isLoopback) continue
                    val name = iface.name.orEmpty().lowercase()
                    val addrs = iface.inetAddresses
                    while (addrs.hasMoreElements()) {
                        val addr = addrs.nextElement()
                        if (addr !is Inet4Address || addr.isLoopbackAddress || addr.isLinkLocalAddress) continue
                        val ip = addr.hostAddress ?: continue
                        val mode = classifyInterface(name, ip) ?: continue
                        results.add(
                            NetworkEndpointDescriptor(
                                mode = mode.wireId,
                                host = ip,
                                port = DroidLinkPorts.WS_PORT,
                                priority = mode.priority,
                                interfaceName = name
                            )
                        )
                    }
                }
            }
            return results.distinctBy { it.host }.sortedBy { it.priority }
        }

        fun classifyInterface(interfaceName: String, ipv4: String): ZeroDevTransportMode? {
            val name = interfaceName.lowercase()
            return when {
                name.startsWith("rndis") || name.startsWith("ncm") || name.startsWith("usb") -> {
                    ZeroDevTransportMode.USB_TETHERING
                }
                isTailscaleCgnatIp(ipv4) || name.startsWith("tun") || name.startsWith("wg") || name.startsWith("tailscale") -> {
                    ZeroDevTransportMode.MESH_VPN
                }
                name.startsWith("wlan") || name.startsWith("ap") || name.startsWith("swlan") || name.startsWith("p2p") || name.startsWith("eth") -> {
                    ZeroDevTransportMode.WIFI_LAN_OR_HOTSPOT
                }
                else -> null
            }
        }

        /**
         * RFC 6598 CGNAT range `100.64.0.0/10` used by Tailscale and Headscale mesh VPNs.
         */
        fun isTailscaleCgnatIp(ip: String): Boolean {
            val parts = ip.split(".")
            if (parts.size != 4) return false
            val a = parts[0].toIntOrNull() ?: return false
            val b = parts[1].toIntOrNull() ?: return false
            val c = parts[2].toIntOrNull() ?: return false
            val d = parts[3].toIntOrNull() ?: return false
            if (c !in 0..255 || d !in 0..255) return false
            return a == 100 && b in 64..127
        }

        /**
         * Pure ranking function merging peer-advertised 4-mode endpoints with fallback LAN hosts.
         */
        fun rankCandidateHosts(
            peerEndpoints: List<NetworkEndpointDescriptor>,
            fallbackHosts: List<String> = emptyList(),
            lanOnlyStrictMode: Boolean = false
        ): List<String> {
            val resolvedPeers = VpnPeerEndpointResolver.resolvePrioritizedEndpoints(
                endpoints = peerEndpoints.filter { it.host.isNotBlank() && it.host != "127.0.0.1" },
                fallbackHosts = emptyList(),
                lanOnlyStrictMode = lanOnlyStrictMode
            )
            val resolvedFallbacks = VpnPeerEndpointResolver.resolvePrioritizedEndpoints(
                endpoints = emptyList(),
                fallbackHosts = fallbackHosts.filter { it.isNotBlank() && it != "127.0.0.1" },
                lanOnlyStrictMode = lanOnlyStrictMode
            )
            return (resolvedPeers.map { it.host } + resolvedFallbacks.map { it.host }).distinct()
        }

        /**
         * Builds a standard 20-byte RFC 5389 STUN Binding Request packet.
         */
        fun buildStunBindingRequest(transactionId: ByteArray): ByteArray {
            require(transactionId.size == 12) { "STUN transaction ID must be 12 bytes" }
            val buf = ByteBuffer.allocate(20)
            buf.putShort(STUN_BINDING_REQUEST)
            buf.putShort(0) // message length
            buf.putInt(STUN_MAGIC_COOKIE)
            buf.put(transactionId)
            return buf.array()
        }

        /**
         * Parses an RFC 5389 STUN Binding Success Response, extracting XOR-MAPPED-ADDRESS (0x0020)
         * or MAPPED-ADDRESS (0x0001) IPv4 reflexive `(ip, port)`.
         */
        fun parseStunBindingResponse(
            packet: ByteArray,
            length: Int,
            expectedTransactionId: ByteArray
        ): Pair<String, Int>? {
            if (length < 20 || expectedTransactionId.size != 12) return null
            val buf = ByteBuffer.wrap(packet, 0, length)
            val msgType = buf.short.toInt() and 0xFFFF
            val msgLen = buf.short.toInt() and 0xFFFF
            val cookie = buf.int
            if (msgType != STUN_BINDING_SUCCESS || cookie != STUN_MAGIC_COOKIE) return null
            val rxTx = ByteArray(12)
            buf.get(rxTx)
            if (!rxTx.contentEquals(expectedTransactionId)) return null

            val end = (20 + msgLen).coerceAtMost(length)
            var offset = 20
            while (offset + 4 <= end) {
                val attrType = ((packet[offset].toInt() and 0xFF) shl 8) or (packet[offset + 1].toInt() and 0xFF)
                val attrLen = ((packet[offset + 2].toInt() and 0xFF) shl 8) or (packet[offset + 3].toInt() and 0xFF)
                val valueStart = offset + 4
                if (valueStart + attrLen > end) break

                if (attrType == STUN_ATTR_XOR_MAPPED_ADDRESS && attrLen >= 8) {
                    val family = packet[valueStart + 1].toInt() and 0xFF
                    if (family == 0x01) { // IPv4
                        val xPort = ((packet[valueStart + 2].toInt() and 0xFF) shl 8) or (packet[valueStart + 3].toInt() and 0xFF)
                        val port = xPort xor ((STUN_MAGIC_COOKIE ushr 16) and 0xFFFF)
                        val b0 = (packet[valueStart + 4].toInt() and 0xFF) xor ((STUN_MAGIC_COOKIE ushr 24) and 0xFF)
                        val b1 = (packet[valueStart + 5].toInt() and 0xFF) xor ((STUN_MAGIC_COOKIE ushr 16) and 0xFF)
                        val b2 = (packet[valueStart + 6].toInt() and 0xFF) xor ((STUN_MAGIC_COOKIE ushr 8) and 0xFF)
                        val b3 = (packet[valueStart + 7].toInt() and 0xFF) xor (STUN_MAGIC_COOKIE and 0xFF)
                        return "$b0.$b1.$b2.$b3" to port
                    }
                } else if (attrType == STUN_ATTR_MAPPED_ADDRESS && attrLen >= 8) {
                    val family = packet[valueStart + 1].toInt() and 0xFF
                    if (family == 0x01) {
                        val port = ((packet[valueStart + 2].toInt() and 0xFF) shl 8) or (packet[valueStart + 3].toInt() and 0xFF)
                        val b0 = packet[valueStart + 4].toInt() and 0xFF
                        val b1 = packet[valueStart + 5].toInt() and 0xFF
                        val b2 = packet[valueStart + 6].toInt() and 0xFF
                        val b3 = packet[valueStart + 7].toInt() and 0xFF
                        return "$b0.$b1.$b2.$b3" to port
                    }
                }
                val paddedLen = (attrLen + 3) and 0xFFFC
                offset = valueStart + paddedLen
            }
            return null
        }
    }
}
