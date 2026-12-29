// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// `[FEAT-11]` Direct peer route classification & priority ordering for zero-cloud transport selection.
public enum PeerRouteKind: String, CaseIterable, Codable, Sendable {
    case usbTethering = "usb_tethering"
    case localLan = "local_lan"
    case meshVpnTailscale = "mesh_vpn_tailscale"
    case meshVpnWireGuard = "mesh_vpn_wireguard"
    case directP2p = "direct_p2p"
    case externalWan = "external_wan"
    case cloudRelay = "cloud_relay"

    public var priorityRank: Int {
        switch self {
        case .usbTethering: return 0
        case .localLan: return 1
        case .meshVpnTailscale: return 2
        case .meshVpnWireGuard: return 3
        case .directP2p: return 4
        case .externalWan: return 5
        case .cloudRelay: return 99
        }
    }

    public var displayLabel: String {
        switch self {
        case .usbTethering: return "USB Direct"
        case .localLan: return "Local LAN"
        case .meshVpnTailscale: return "Tailscale Mesh VPN"
        case .meshVpnWireGuard: return "WireGuard / Tunnel VPN"
        case .directP2p: return "Direct P2P"
        case .externalWan: return "External WAN"
        case .cloudRelay: return "Blocked Cloud Relay"
        }
    }
}

public struct PeerRouteDecision: Equatable, Sendable {
    public let host: String
    public let port: Int
    public let interfaceName: String?
    public let kind: PeerRouteKind
    public let allowed: Bool
    public let reason: String

    public init(
        host: String,
        port: Int,
        interfaceName: String?,
        kind: PeerRouteKind,
        allowed: Bool,
        reason: String
    ) {
        self.host = host
        self.port = port
        self.interfaceName = interfaceName
        self.kind = kind
        self.allowed = allowed
        self.reason = reason
    }
}

/// `[FEAT-11]` Detects and prioritizes direct WireGuard / Tailscale / `utun` / `tun` peer endpoints
/// and direct P2P candidates strictly when `lanOnlyStrictMode == false`.
///
/// Security invariants:
/// - Zero cloud relays: known relay/TURN/tunneling domains are ALWAYS rejected.
/// - When `lanOnlyStrictMode == true`, all VPN, Direct P2P, and external WAN routes are rejected cleanly.
public enum VpnPeerEndpointResolver: Sendable {

    private static let cloudRelayMarkers: [String] = [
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
    ]

    public static func isCloudRelayHost(_ host: String) -> Bool {
        let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return cloudRelayMarkers.contains(where: { lower.contains($0) })
    }

    public static func isTailscaleCgnatIP(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("fd7a:115c:a1e0:") {
            return true
        }
        let parts = trimmed.split(separator: ".")
        guard parts.count == 4 else { return false }
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return false }
        return octets[0] == 100 && (64...127).contains(octets[1])
    }

    public static func isPrivateRFC1918LAN(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed == "127.0.0.1" || trimmed == "::1" || trimmed == "localhost" {
            return true
        }
        if trimmed.hasSuffix(".local") && !isCloudRelayHost(trimmed) {
            return true
        }
        let parts = trimmed.split(separator: ".")
        guard parts.count == 4 else { return false }
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return false }
        if octets[0] == 10 { return true }
        if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
        if octets[0] == 192 && octets[1] == 168 { return true }
        return false
    }

    public static func isVpnInterfaceName(_ interfaceName: String?) -> Bool {
        let iface = interfaceName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !iface.isEmpty else { return false }
        return iface.hasPrefix("utun")
            || iface.hasPrefix("tun")
            || iface.hasPrefix("wg")
            || iface.hasPrefix("tailscale")
            || iface.hasPrefix("ts")
            || iface.hasPrefix("zt")
            || iface.hasPrefix("ppp")
    }

    public static func isUsbTetheringEndpoint(_ host: String, interfaceName: String?) -> Bool {
        let iface = interfaceName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if iface.hasPrefix("rndis") || iface.hasPrefix("usb") || iface.hasPrefix("ncm") {
            return true
        }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("192.168.42.") || trimmed.hasPrefix("172.20.10.")
    }

    public static func classify(
        host: String,
        interfaceName: String? = nil,
        explicitMode: String? = nil
    ) -> PeerRouteKind {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || isCloudRelayHost(trimmed) {
            return .cloudRelay
        }

        let mode = explicitMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let iface = interfaceName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

        if mode == ZeroDevTransportMode.usbTethering.rawValue || isUsbTetheringEndpoint(trimmed, interfaceName: iface) {
            return .usbTethering
        }

        if isTailscaleCgnatIP(trimmed) || iface.hasPrefix("tailscale") || iface.hasPrefix("ts") {
            return .meshVpnTailscale
        }

        if isVpnInterfaceName(iface) || mode == ZeroDevTransportMode.meshVpn.rawValue || mode == "wireguard" || mode == "tailscale" {
            return .meshVpnWireGuard
        }

        if isPrivateRFC1918LAN(trimmed) {
            return .localLan
        }

        if mode == ZeroDevTransportMode.p2pIce.rawValue || mode == "p2p_direct" || mode == "webrtc" {
            return .directP2p
        }

        return .externalWan
    }

    public static func evaluateEndpoint(
        host: String,
        port: Int = Int(DroidLinkPorts.wsPort),
        interfaceName: String? = nil,
        explicitMode: String? = nil,
        lanOnlyStrictMode: Bool
    ) -> PeerRouteDecision {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return PeerRouteDecision(
                host: trimmed,
                port: port,
                interfaceName: interfaceName,
                kind: .cloudRelay,
                allowed: false,
                reason: "Empty host"
            )
        }

        let kind = classify(host: trimmed, interfaceName: interfaceName, explicitMode: explicitMode)
        if kind == .cloudRelay {
            return PeerRouteDecision(
                host: trimmed,
                port: port,
                interfaceName: interfaceName,
                kind: .cloudRelay,
                allowed: false,
                reason: "Cloud relays are prohibited by zero-cloud architecture"
            )
        }

        if lanOnlyStrictMode {
            let allowed = (kind == .usbTethering || kind == .localLan)
            return PeerRouteDecision(
                host: trimmed,
                port: port,
                interfaceName: interfaceName,
                kind: kind,
                allowed: allowed,
                reason: allowed ? "Permitted under LAN-Only Strict Mode" : "Blocked by LAN-Only Strict Mode"
            )
        }

        switch kind {
        case .usbTethering, .localLan, .meshVpnTailscale, .meshVpnWireGuard, .directP2p:
            return PeerRouteDecision(
                host: trimmed,
                port: port,
                interfaceName: interfaceName,
                kind: kind,
                allowed: true,
                reason: "Permitted direct \(kind.displayLabel) route"
            )
        case .externalWan, .cloudRelay:
            return PeerRouteDecision(
                host: trimmed,
                port: port,
                interfaceName: interfaceName,
                kind: kind,
                allowed: false,
                reason: "Unverified external WAN route rejected (use LAN, WireGuard/Tailscale, or Direct P2P)"
            )
        }
    }

    public static func inspectCandidates(
        endpoints: [NetworkEndpointDescriptor],
        fallbackHosts: [String] = [],
        lanOnlyStrictMode: Bool
    ) -> [PeerRouteDecision] {
        var decisions: [PeerRouteDecision] = []
        var seen = Set<String>()

        for ep in endpoints {
            let host = ep.host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty, seen.insert(host).inserted else { continue }
            decisions.append(
                evaluateEndpoint(
                    host: host,
                    port: ep.port,
                    interfaceName: ep.interfaceName,
                    explicitMode: ep.mode,
                    lanOnlyStrictMode: lanOnlyStrictMode
                )
            )
        }

        for rawHost in fallbackHosts {
            let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty, seen.insert(host).inserted else { continue }
            decisions.append(
                evaluateEndpoint(
                    host: host,
                    port: Int(DroidLinkPorts.wsPort),
                    interfaceName: nil,
                    explicitMode: nil,
                    lanOnlyStrictMode: lanOnlyStrictMode
                )
            )
        }

        return decisions
    }

    public static func resolvePrioritizedEndpoints(
        endpoints: [NetworkEndpointDescriptor],
        fallbackHosts: [String] = [],
        lanOnlyStrictMode: Bool
    ) -> [PeerRouteDecision] {
        inspectCandidates(
            endpoints: endpoints,
            fallbackHosts: fallbackHosts,
            lanOnlyStrictMode: lanOnlyStrictMode
        )
        .filter(\.allowed)
        .sorted { $0.kind.priorityRank < $1.kind.priorityRank }
    }

    #if os(macOS)
    /// Scans local macOS `utun`/`wg`/`tun` network interfaces for active Mesh VPN IPv4 addresses.
    public static func discoverLocalVpnEndpoints(port: Int = Int(DroidLinkPorts.wsPort)) -> [NetworkEndpointDescriptor] {
        var results: [NetworkEndpointDescriptor] = []
        var seen = Set<String>()
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
            return results
        }
        defer { freeifaddrs(ifaddrPointer) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }
            let name = String(cString: current.pointee.ifa_name)
            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuf,
                socklen_t(hostBuf.count),
                nil,
                0,
                NI_NUMERICHOST
            ) == 0 else { continue }
            let ip = String(cString: hostBuf)
            guard (isVpnInterfaceName(name) || isTailscaleCgnatIP(ip)),
                  seen.insert(ip).inserted else { continue }
            results.append(
                NetworkEndpointDescriptor(
                    mode: ZeroDevTransportMode.meshVpn.rawValue,
                    host: ip,
                    port: port,
                    priority: isTailscaleCgnatIP(ip) ? 25 : 30,
                    interfaceName: name
                )
            )
        }
        return results
    }
    #endif
}
