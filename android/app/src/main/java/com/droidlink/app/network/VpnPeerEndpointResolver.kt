// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.network

import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.NetworkEndpointDescriptor
import java.net.Inet4Address
import java.net.NetworkInterface

/**
 * `[FEAT-11]` Direct peer route classification & priority ordering for zero-cloud transport selection.
 */
enum class PeerRouteKind(val priorityRank: Int, val label: String) {
    USB_TETHERING(0, "USB Direct"),
    LOCAL_LAN(1, "Local LAN"),
    MESH_VPN_TAILSCALE(2, "Tailscale Mesh VPN"),
    MESH_VPN_WIREGUARD(3, "WireGuard / Tunnel VPN"),
    DIRECT_P2P(4, "Direct P2P"),
    EXTERNAL_WAN(5, "External WAN"),
    CLOUD_RELAY(99, "Blocked Cloud Relay")
}

data class PeerRouteDecision(
    val host: String,
    val port: Int,
    val interfaceName: String?,
    val kind: PeerRouteKind,
    val allowed: Boolean,
    val reason: String
)

/**
 * `[FEAT-11]` Detects and prioritizes direct WireGuard / Tailscale / `tun` / `utun` peer endpoints
 * and direct peer-to-peer candidates strictly when `lanOnlyStrictMode == false`.
 *
 * Security invariants:
 * - Zero cloud relays: known relay/TURN/tunneling domains are ALWAYS rejected.
 * - When `lanOnlyStrictMode == true`, all VPN, Direct P2P, and external WAN routes are rejected cleanly.
 */
object VpnPeerEndpointResolver {

    private val CLOUD_RELAY_DOMAIN_MARKERS = listOf(
        "relay.",
        ".relay.",
        "turn.",
        ".turn.",
        "derp",
        ".ngrok.",
        "ngrok-free.app",
        ".trycloudflare.com",
        ".cloudflareaccess.com",
        "localtunnel.me",
        "serveo.net",
        "tailscale.com",
        "controlplane."
    )

    fun isCloudRelayHost(host: String): Boolean {
        val lower = host.trim().lowercase()
        if (lower.isEmpty()) return false
        return CLOUD_RELAY_DOMAIN_MARKERS.any { lower.contains(it) }
    }

    fun isTailscaleCgnatIp(host: String): Boolean {
        val trimmed = host.trim().lowercase()
        if (trimmed.startsWith("fd7a:115c:a1e0:")) return true
        val parts = trimmed.split('.')
        if (parts.size != 4) return false
        val octets = parts.map { it.toIntOrNull() ?: return false }
        if (octets.any { it !in 0..255 }) return false
        return octets[0] == 100 && octets[1] in 64..127
    }

    fun isPrivateRfc1918Lan(host: String): Boolean {
        val trimmed = host.trim().lowercase()
        if (trimmed == "127.0.0.1" || trimmed == "::1" || trimmed == "localhost") return true
        if (trimmed.endsWith(".local") && !isCloudRelayHost(trimmed)) return true
        val parts = trimmed.split('.')
        if (parts.size != 4) return false
        val octets = parts.map { it.toIntOrNull() ?: return false }
        if (octets.any { it !in 0..255 }) return false
        return when {
            octets[0] == 10 -> true
            octets[0] == 172 && octets[1] in 16..31 -> true
            octets[0] == 192 && octets[1] == 168 -> true
            else -> false
        }
    }

    fun isVpnInterfaceName(interfaceName: String?): Boolean {
        val iface = interfaceName?.trim()?.lowercase().orEmpty()
        if (iface.isEmpty()) return false
        return iface.startsWith("tun") ||
            iface.startsWith("utun") ||
            iface.startsWith("wg") ||
            iface.startsWith("tailscale") ||
            iface.startsWith("ts") ||
            iface.startsWith("zt") ||
            iface.startsWith("ppp")
    }

    fun isUsbTetheringEndpoint(host: String, interfaceName: String?): Boolean {
        val iface = interfaceName?.trim()?.lowercase().orEmpty()
        if (iface.startsWith("rndis") || iface.startsWith("usb") || iface.startsWith("ncm")) {
            return true
        }
        val trimmed = host.trim()
        return trimmed.startsWith("192.168.42.") || trimmed.startsWith("172.20.10.")
    }

    fun classify(
        host: String,
        interfaceName: String? = null,
        explicitMode: String? = null
    ): PeerRouteKind {
        val trimmed = host.trim()
        if (trimmed.isEmpty() || isCloudRelayHost(trimmed)) {
            return PeerRouteKind.CLOUD_RELAY
        }

        val mode = explicitMode?.trim()?.lowercase()
        val iface = interfaceName?.trim()?.lowercase().orEmpty()

        if (mode == ZeroDevTransportMode.USB_TETHERING.wireId || isUsbTetheringEndpoint(trimmed, iface)) {
            return PeerRouteKind.USB_TETHERING
        }

        if (isTailscaleCgnatIp(trimmed) || iface.startsWith("tailscale") || iface.startsWith("ts")) {
            return PeerRouteKind.MESH_VPN_TAILSCALE
        }

        if (isVpnInterfaceName(iface) || mode == ZeroDevTransportMode.MESH_VPN.wireId || mode == "wireguard" || mode == "tailscale") {
            return PeerRouteKind.MESH_VPN_WIREGUARD
        }

        if (isPrivateRfc1918Lan(trimmed)) {
            return PeerRouteKind.LOCAL_LAN
        }

        if (mode == ZeroDevTransportMode.P2P_WEBRTC_ICE.wireId || mode == "p2p_direct" || mode == "webrtc") {
            return PeerRouteKind.DIRECT_P2P
        }

        return PeerRouteKind.EXTERNAL_WAN
    }

    fun evaluateEndpoint(
        host: String,
        port: Int = DroidLinkPorts.WS_PORT,
        interfaceName: String? = null,
        explicitMode: String? = null,
        lanOnlyStrictMode: Boolean
    ): PeerRouteDecision {
        val trimmed = host.trim()
        if (trimmed.isEmpty()) {
            return PeerRouteDecision(
                host = trimmed,
                port = port,
                interfaceName = interfaceName,
                kind = PeerRouteKind.CLOUD_RELAY,
                allowed = false,
                reason = "Empty host"
            )
        }

        val kind = classify(trimmed, interfaceName, explicitMode)
        if (kind == PeerRouteKind.CLOUD_RELAY) {
            return PeerRouteDecision(
                host = trimmed,
                port = port,
                interfaceName = interfaceName,
                kind = kind,
                allowed = false,
                reason = "Cloud relays are prohibited by zero-cloud architecture"
            )
        }

        if (lanOnlyStrictMode) {
            val allowed = kind == PeerRouteKind.USB_TETHERING || kind == PeerRouteKind.LOCAL_LAN
            return PeerRouteDecision(
                host = trimmed,
                port = port,
                interfaceName = interfaceName,
                kind = kind,
                allowed = allowed,
                reason = if (allowed) "Permitted under LAN-Only Strict Mode" else "Blocked by LAN-Only Strict Mode"
            )
        }

        return when (kind) {
            PeerRouteKind.USB_TETHERING,
            PeerRouteKind.LOCAL_LAN,
            PeerRouteKind.MESH_VPN_TAILSCALE,
            PeerRouteKind.MESH_VPN_WIREGUARD,
            PeerRouteKind.DIRECT_P2P -> PeerRouteDecision(
                host = trimmed,
                port = port,
                interfaceName = interfaceName,
                kind = kind,
                allowed = true,
                reason = "Permitted direct ${kind.label} route"
            )

            PeerRouteKind.EXTERNAL_WAN,
            PeerRouteKind.CLOUD_RELAY -> PeerRouteDecision(
                host = trimmed,
                port = port,
                interfaceName = interfaceName,
                kind = kind,
                allowed = false,
                reason = "Unverified external WAN route rejected (use LAN, WireGuard/Tailscale, or Direct P2P)"
            )
        }
    }

    /**
     * Evaluates all candidate endpoints and returns the complete list of allow/reject decisions.
     */
    fun inspectCandidates(
        endpoints: List<NetworkEndpointDescriptor>,
        fallbackHosts: List<String> = emptyList(),
        lanOnlyStrictMode: Boolean
    ): List<PeerRouteDecision> {
        val decisions = mutableListOf<PeerRouteDecision>()
        val seenHosts = mutableSetOf<String>()

        for (ep in endpoints) {
            val host = ep.host.trim()
            if (host.isEmpty() || !seenHosts.add(host)) continue
            decisions.add(
                evaluateEndpoint(
                    host = host,
                    port = ep.port,
                    interfaceName = ep.interfaceName,
                    explicitMode = ep.mode,
                    lanOnlyStrictMode = lanOnlyStrictMode
                )
            )
        }

        for (rawHost in fallbackHosts) {
            val host = rawHost.trim()
            if (host.isEmpty() || !seenHosts.add(host)) continue
            decisions.add(
                evaluateEndpoint(
                    host = host,
                    port = DroidLinkPorts.WS_PORT,
                    interfaceName = null,
                    explicitMode = null,
                    lanOnlyStrictMode = lanOnlyStrictMode
                )
            )
        }

        return decisions
    }

    /**
     * Returns only permitted peer endpoints sorted strictly by priority:
     * USB Direct -> Local LAN -> Tailscale Mesh VPN -> WireGuard/Tunnel VPN -> Direct P2P.
     */
    fun resolvePrioritizedEndpoints(
        endpoints: List<NetworkEndpointDescriptor>,
        fallbackHosts: List<String> = emptyList(),
        lanOnlyStrictMode: Boolean
    ): List<PeerRouteDecision> {
        return inspectCandidates(endpoints, fallbackHosts, lanOnlyStrictMode)
            .filter { it.allowed }
            .sortedBy { it.kind.priorityRank }
    }

    /**
     * Scans local Android network interfaces for active WireGuard/Tailscale/`tun` tunnel addresses.
     */
    fun discoverLocalVpnEndpoints(port: Int = DroidLinkPorts.WS_PORT): List<NetworkEndpointDescriptor> {
        val discovered = mutableListOf<NetworkEndpointDescriptor>()
        val interfaces = runCatching { NetworkInterface.getNetworkInterfaces()?.toList().orEmpty() }.getOrDefault(emptyList())
        for (iface in interfaces) {
            if (!runCatching { iface.isUp && !iface.isLoopback }.getOrDefault(false)) continue
            val name = iface.name.orEmpty()
            for (addr in iface.inetAddresses.toList()) {
                if (addr !is Inet4Address || addr.isLoopbackAddress) continue
                val ip = addr.hostAddress ?: continue
                val isVpn = isVpnInterfaceName(name) || isTailscaleCgnatIp(ip)
                if (isVpn) {
                    discovered.add(
                        NetworkEndpointDescriptor(
                            mode = ZeroDevTransportMode.MESH_VPN.wireId,
                            host = ip,
                            port = port,
                            priority = if (isTailscaleCgnatIp(ip)) 25 else 30,
                            interfaceName = name
                        )
                    )
                }
            }
        }
        return discovered.distinctBy { it.host }
    }
}
