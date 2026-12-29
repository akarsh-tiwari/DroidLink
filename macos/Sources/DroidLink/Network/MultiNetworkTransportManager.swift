import Combine
import Darwin
import DroidLinkCore
import Foundation
import Network
import Security
import SystemConfiguration

public enum ZeroDevTransportMode: String, CaseIterable, Sendable {
    case usbTethering = "usb_tethering"
    case wifiLanOrHotspot = "wifi_lan"
    case meshVpn = "mesh_vpn"
    case p2pIce = "p2p_ice"

    public var displayName: String {
        switch self {
        case .usbTethering: return "USB Tethering (Zero-ADB)"
        case .wifiLanOrHotspot: return "Direct Wi-Fi / Hotspot"
        case .meshVpn: return "Mesh VPN (Tailscale/WG)"
        case .p2pIce: return "P2P STUN / ICE Relay"
        }
    }

    public var priority: Int {
        switch self {
        case .usbTethering: return 10
        case .wifiLanOrHotspot: return 20
        case .meshVpn: return 30
        case .p2pIce: return 40
        }
    }

    public static func fromWireId(_ id: String) -> ZeroDevTransportMode {
        switch id.lowercased() {
        case "usb_tethering": return .usbTethering
        case "wifi_lan", "hotspot", "wifi_direct": return .wifiLanOrHotspot
        case "mesh_vpn", "tailscale", "wireguard": return .meshVpn
        case "p2p_ice", "webrtc": return .p2pIce
        default: return .wifiLanOrHotspot
        }
    }
}

public struct StunReflexiveAddress: Equatable, Sendable {
    public let ip: String
    public let port: Int
    public let stunServer: String
}

/// 4-Mode Zero-Developer-Options Multi-Network Transport Manager on macOS:
/// 1. Direct Wi-Fi LAN / Android LocalOnlyHotspot (`en0` / `en1`)
/// 2. Zero-ADB USB Tethering (detects macOS USB Ethernet / RNDIS / CDC-NCM interfaces)
/// 3. Mesh VPN (Tailscale `100.64.0.0/10` CGNAT & WireGuard `utun*`)
/// 4. P2P STUN/ICE UDP Hole-Punching (RFC 5389 STUN Binding + `p2p_ice_signal`)
@MainActor
public final class MultiNetworkTransportManager: ObservableObject, DroidLinkFeatureModule {
    nonisolated public static let defaultStunHost = "stun.l.google.com"
    nonisolated public static let defaultStunPort: UInt16 = 19302
    nonisolated private static let stunMagicCookie: UInt32 = 0x2112A442

    @Published public private(set) var activeMode: ZeroDevTransportMode = .wifiLanOrHotspot
    @Published public private(set) var usbTetheringIp: String?
    @Published public private(set) var wifiLanIp: String?
    @Published public private(set) var meshVpnIp: String?
    @Published public private(set) var meshVpnType: String?
    @Published public private(set) var stunReflexive: StunReflexiveAddress?
    @Published public private(set) var localEndpoints: [NetworkEndpointDescriptor] = []
    @Published public private(set) var peerEndpoints: [NetworkEndpointDescriptor] = []
    @Published public private(set) var statusDetail: String = "Scanning Zero-Dev transports…"

    public let handledTypes: Set<MessageType> = [.networkEndpoints, .p2pIceSignal]

    private weak var router: DroidLinkTransportRouter?
    private let stunQueue = DispatchQueue(label: "com.droidlink.multinetwork.stun", qos: .utility)

    /// `[FEAT-11]` Thread-safe policy provider queried to block VPN/P2P when LAN-Only Strict Mode is ON.
    public var lanOnlyStrictModeProvider: (@Sendable () -> Bool)?

    public init(
        router: DroidLinkTransportRouter? = nil,
        lanOnlyStrictModeProvider: (@Sendable () -> Bool)? = nil
    ) {
        self.router = router
        self.lanOnlyStrictModeProvider = lanOnlyStrictModeProvider
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func refreshLocalInterfaces(publishToPeer: Bool = true) {
        let strictLanOnly = lanOnlyStrictModeProvider?() ?? false
        let scanned = Self.scanLocalInterfaces().filter { ep in
            VpnPeerEndpointResolver.evaluateEndpoint(
                host: ep.host,
                port: ep.port,
                interfaceName: ep.interfaceName,
                explicitMode: ep.mode,
                lanOnlyStrictMode: strictLanOnly
            ).allowed
        }
        let usb = scanned.first { $0.mode == ZeroDevTransportMode.usbTethering.rawValue }
        let wifi = scanned.first { $0.mode == ZeroDevTransportMode.wifiLanOrHotspot.rawValue }
        let vpn = strictLanOnly ? nil : scanned.first { $0.mode == ZeroDevTransportMode.meshVpn.rawValue }

        var combined = scanned
        if !strictLanOnly, let stun = stunReflexive {
            combined.append(
                NetworkEndpointDescriptor(
                    mode: ZeroDevTransportMode.p2pIce.rawValue,
                    host: stun.ip,
                    port: stun.port,
                    priority: ZeroDevTransportMode.p2pIce.priority,
                    interfaceName: "stun-udp"
                )
            )
        }
        combined.sort { $0.priority < $1.priority }

        let mode: ZeroDevTransportMode
        if usb != nil {
            mode = .usbTethering
        } else if wifi != nil {
            mode = .wifiLanOrHotspot
        } else if vpn != nil {
            mode = .meshVpn
        } else if stunReflexive != nil {
            mode = .p2pIce
        } else {
            mode = .wifiLanOrHotspot
        }

        let vpnKind = vpn.map { Self.isTailscaleCgnatIp($0.host) ? "Tailscale" : "WireGuard" }
        var parts = [mode.displayName]
        if let ip = usb?.host { parts.append("USB \(ip)") }
        if let ip = wifi?.host { parts.append("Wi-Fi \(ip)") }
        if let ip = vpn?.host { parts.append("\(vpnKind ?? "VPN") \(ip)") }

        activeMode = mode
        usbTetheringIp = usb?.host
        wifiLanIp = wifi?.host
        meshVpnIp = vpn?.host
        meshVpnType = vpnKind
        localEndpoints = combined
        statusDetail = parts.joined(separator: " · ")

        if publishToPeer {
            Task { await broadcastEndpointsToPeer() }
        }
    }

    public func probeStunAndSignalP2p(
        stunHost: String = MultiNetworkTransportManager.defaultStunHost,
        stunPort: UInt16 = MultiNetworkTransportManager.defaultStunPort
    ) {
        if lanOnlyStrictModeProvider?() == true {
            stunReflexive = nil
            statusDetail = "Direct VPN & P2P STUN disabled while LAN-Only Strict Mode is enabled"
            return
        }
        stunQueue.async { [weak self] in
            guard let self else { return }
            let result = Self.performStunProbe(host: stunHost, port: stunPort)
            Task { @MainActor in
                if self.lanOnlyStrictModeProvider?() == true { return }
                if let result {
                    self.stunReflexive = result
                    self.refreshLocalInterfaces(publishToPeer: true)
                    await self.sendIceCandidate(result)
                } else {
                    self.statusDetail = "STUN probe unreachable (offline or UDP 19302 blocked)"
                }
            }
        }
    }

    /// Returns deduplicated Android target hosts ranked strictly by Zero-Dev transport priority:
    /// USB Tethering -> Direct Wi-Fi / Hotspot -> Mesh VPN (when LAN-only is OFF) -> Direct P2P -> fallback LAN hosts.
    public func rankedPeerHosts(
        fallbackHosts: [String] = [],
        lanOnlyStrictMode: Bool? = nil
    ) -> [String] {
        let strict = lanOnlyStrictMode ?? (lanOnlyStrictModeProvider?() ?? false)
        let filteredEndpoints = peerEndpoints.filter { !$0.host.isEmpty && $0.host != "127.0.0.1" }
        let filteredFallbacks = fallbackHosts.filter { !$0.isEmpty && $0 != "127.0.0.1" }
        let resolved = VpnPeerEndpointResolver.resolvePrioritizedEndpoints(
            endpoints: filteredEndpoints,
            fallbackHosts: filteredFallbacks,
            lanOnlyStrictMode: strict
        )
        var seen = Set<String>()
        return resolved.map(\.host).filter { seen.insert($0).inserted }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .networkEndpoints:
            guard let payload = try? envelope.decodePayload(NetworkEndpointsPayload.self) else { return }
            peerEndpoints = payload.endpoints
                .filter { !$0.host.isEmpty && $0.host != "127.0.0.1" }
                .sorted { $0.priority < $1.priority }
            await broadcastEndpointsToPeer(toDeviceId: envelope.deviceId)

        case .p2pIceSignal:
            if lanOnlyStrictModeProvider?() == true { return }
            guard let signal = try? envelope.decodePayload(P2pIceSignalPayload.self),
                  let peerIp = signal.candidateIp,
                  let peerPort = signal.candidatePort,
                  peerPort >= 1024 && peerPort <= 65535 else { return }
            Self.sendHolePunchProbe(ip: peerIp, port: UInt16(peerPort), sessionId: signal.sessionId)
            if signal.kind != "punch_ack" {
                let localStun = stunReflexive ?? Self.performStunProbe(host: Self.defaultStunHost, port: Self.defaultStunPort)
                if let localStun {
                    stunReflexive = localStun
                    try? await router?.send(
                        type: .p2pIceSignal,
                        payload: P2pIceSignalPayload(
                            sessionId: signal.sessionId,
                            kind: "punch_ack",
                            candidateIp: localStun.ip,
                            candidatePort: localStun.port,
                            ufrag: signal.ufrag
                        ),
                        toDeviceId: envelope.deviceId
                    )
                }
            }
        default:
            break
        }
    }

    public func broadcastEndpointsToPeer(toDeviceId: String? = nil) async {
        guard let router, !localEndpoints.isEmpty else { return }
        try? await router.send(
            type: .networkEndpoints,
            payload: NetworkEndpointsPayload(
                endpoints: localEndpoints,
                activeMode: activeMode.rawValue,
                stunReflexiveIp: stunReflexive?.ip,
                stunReflexivePort: stunReflexive?.port
            ),
            toDeviceId: toDeviceId
        )
    }

    private func sendIceCandidate(_ reflexive: StunReflexiveAddress) async {
        guard let router else { return }
        var keyBytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, keyBytes.count, &keyBytes)
        let keyB64 = Data(keyBytes).base64EncodedString()
        try? await router.send(
            type: .p2pIceSignal,
            payload: P2pIceSignalPayload(
                sessionId: UUID().uuidString,
                kind: "candidate",
                candidateIp: reflexive.ip,
                candidatePort: reflexive.port,
                ufrag: String(UUID().uuidString.prefix(8)),
                keyMaterialB64: keyB64
            ),
            toDeviceId: nil
        )
    }

    // MARK: - Interface Scanning (macOS BSD getifaddrs + SystemConfiguration USB Tethering Detection)

    public nonisolated static func scanLocalInterfaces() -> [NetworkEndpointDescriptor] {
        let usbBsdNames = detectUsbEthernetBsdNames()
        var results: [NetworkEndpointDescriptor] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(ifaddrPtr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            let name = String(cString: current.pointee.ifa_name)
            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) != 0 {
                continue
            }
            let ip = String(cString: hostBuf)
            if ip.hasPrefix("169.254.") || ip.hasPrefix("127.") { continue }

            let mode: ZeroDevTransportMode?
            if usbBsdNames.contains(name) || ip.hasPrefix("192.168.42.") || ip.hasPrefix("172.20.10.") {
                mode = .usbTethering
            } else if isTailscaleCgnatIp(ip) || name.hasPrefix("utun") || name.hasPrefix("wg") {
                mode = .meshVpn
            } else if name.hasPrefix("en") {
                mode = .wifiLanOrHotspot
            } else {
                mode = nil
            }

            if let mode {
                results.append(
                    NetworkEndpointDescriptor(
                        mode: mode.rawValue,
                        host: ip,
                        port: Int(DroidLinkPorts.wsPort),
                        priority: mode.priority,
                        interfaceName: name
                    )
                )
            }
        }

        var seen = Set<String>()
        return results
            .sorted { $0.priority < $1.priority }
            .filter { seen.insert($0.host).inserted }
    }

    private nonisolated static func detectUsbEthernetBsdNames() -> Set<String> {
        var names = Set<String>()
        guard let list = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return names }
        for iface in list {
            guard let bsd = SCNetworkInterfaceGetBSDName(iface) as String? else { continue }
            let display = (SCNetworkInterfaceGetLocalizedDisplayName(iface) as String? ?? "").lowercased()
            if display.contains("usb") || display.contains("rndis") || display.contains("android") || display.contains("cdc") || display.contains("ncm") {
                names.insert(bsd)
            }
        }
        return names
    }

    public nonisolated static func isTailscaleCgnatIp(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 100 && (64...127).contains(parts[1]) && (0...255).contains(parts[2]) && (0...255).contains(parts[3])
    }

    // MARK: - RFC 5389 STUN Binding Probe & UDP Hole Punching

    private nonisolated static func performStunProbe(host: String, port: UInt16) -> StunReflexiveAddress? {
        var txId = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, txId.count, &txId)

        var req = Data(capacity: 20)
        var msgType = UInt16(0x0001).bigEndian
        var msgLen = UInt16(0).bigEndian
        var cookie = stunMagicCookie.bigEndian
        withUnsafeBytes(of: &msgType) { req.append(contentsOf: $0) }
        withUnsafeBytes(of: &msgLen) { req.append(contentsOf: $0) }
        withUnsafeBytes(of: &cookie) { req.append(contentsOf: $0) }
        req.append(contentsOf: txId)

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var tv = timeval(tv_sec: 3, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_INET,
            ai_socktype: SOCK_DGRAM,
            ai_protocol: IPPROTO_UDP,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var resPtr: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "\(port)", &hints, &resPtr) == 0, let res = resPtr else { return nil }
        defer { freeaddrinfo(resPtr) }

        let sent = req.withUnsafeBytes { raw in
            sendto(fd, raw.baseAddress, req.count, 0, res.pointee.ai_addr, res.pointee.ai_addrlen)
        }
        guard sent == req.count else { return nil }

        var rxBuf = [UInt8](repeating: 0, count: 512)
        let n = recv(fd, &rxBuf, rxBuf.count, 0)
        guard n >= 20 else { return nil }

        guard let parsed = parseStunResponse(bytes: Array(rxBuf[0..<n]), expectedTxId: txId) else { return nil }
        return StunReflexiveAddress(ip: parsed.0, port: parsed.1, stunServer: "\(host):\(port)")
    }

    private nonisolated static func parseStunResponse(bytes: [UInt8], expectedTxId: [UInt8]) -> (String, Int)? {
        guard bytes.count >= 20, expectedTxId.count == 12 else { return nil }
        let msgType = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        let msgLen = Int((UInt16(bytes[2]) << 8) | UInt16(bytes[3]))
        let c0 = UInt32(bytes[4]) << 24
        let c1 = UInt32(bytes[5]) << 16
        let c2 = UInt32(bytes[6]) << 8
        let c3 = UInt32(bytes[7])
        let cookie = c0 | c1 | c2 | c3
        guard msgType == 0x0101, cookie == stunMagicCookie else { return nil }
        guard Array(bytes[8..<20]) == expectedTxId else { return nil }

        let end = min(bytes.count, 20 + msgLen)
        var offset = 20
        while offset + 4 <= end {
            let attrType = (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
            let attrLen = Int((UInt16(bytes[offset + 2]) << 8) | UInt16(bytes[offset + 3]))
            let valStart = offset + 4
            guard valStart + attrLen <= end else { break }

            if attrType == 0x0020 && attrLen >= 8 && bytes[valStart + 1] == 0x01 {
                let xPort = (UInt16(bytes[valStart + 2]) << 8) | UInt16(bytes[valStart + 3])
                let port = Int(xPort ^ UInt16((stunMagicCookie >> 16) & 0xFFFF))
                let b0 = bytes[valStart + 4] ^ UInt8((stunMagicCookie >> 24) & 0xFF)
                let b1 = bytes[valStart + 5] ^ UInt8((stunMagicCookie >> 16) & 0xFF)
                let b2 = bytes[valStart + 6] ^ UInt8((stunMagicCookie >> 8) & 0xFF)
                let b3 = bytes[valStart + 7] ^ UInt8(stunMagicCookie & 0xFF)
                return ("\(b0).\(b1).\(b2).\(b3)", port)
            } else if attrType == 0x0001 && attrLen >= 8 && bytes[valStart + 1] == 0x01 {
                let port = Int((UInt16(bytes[valStart + 2]) << 8) | UInt16(bytes[valStart + 3]))
                return ("\(bytes[valStart + 4]).\(bytes[valStart + 5]).\(bytes[valStart + 6]).\(bytes[valStart + 7])", port)
            }

            offset = valStart + ((attrLen + 3) & ~3)
        }
        return nil
    }

    private nonisolated static func sendHolePunchProbe(ip: String, port: UInt16, sessionId: String) {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return }

        let payload = Data("DLP2P3:\(sessionId)".utf8)
        withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                payload.withUnsafeBytes { raw in
                    for _ in 0..<3 {
                        _ = sendto(fd, raw.baseAddress, payload.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }
}
