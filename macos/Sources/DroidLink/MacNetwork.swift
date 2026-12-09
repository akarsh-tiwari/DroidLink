import CoreWLAN
import Darwin
import Foundation
import SystemConfiguration

/// Wi-Fi band names used in quality and dashboard diagnostics.
enum WiFiBand: String {
    case ghz2_4 = "2.4 GHz"
    case ghz5 = "5 GHz"
    case ghz6 = "6 GHz"

    init?(frequencyMHz: Int) {
        switch frequencyMHz {
        case 2400..<2500: self = .ghz2_4
        case 4900..<5925: self = .ghz5
        case 5925..<7200: self = .ghz6
        default: return nil
        }
    }
}

/// Local network facts read strictly from macOS system interfaces with zero external traffic.
enum MacNetwork {

    struct WiFiLink {
        let band: WiFiBand?
        let rssi: Int
        let interfaceName: String
    }

    static func wifiLink() -> WiFiLink? {
        guard let wifi = CWWiFiClient.shared().interface(),
              let name = wifi.interfaceName,
              let channel = wifi.wlanChannel() else { return nil }

        let band: WiFiBand?
        switch channel.channelBand {
        case .band2GHz: band = .ghz2_4
        case .band5GHz: band = .ghz5
        case .band6GHz: band = .ghz6
        default:        band = nil
        }
        return WiFiLink(band: band, rssi: wifi.rssiValue(), interfaceName: name)
    }

    static func wifiRouterIP() -> String? {
        let wifiName = CWWiFiClient.shared().interface()?.interfaceName
        guard let store = SCDynamicStoreCreate(nil, "DroidLink" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/IPv4" as CFString)
                as? [String] else { return nil }

        for key in keys {
            guard let info = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let router = info["Router"] as? String else { continue }
            if let wifiName, (info["InterfaceName"] as? String) != wifiName { continue }
            if Validation.isPrivateLANIPv4(router) { return router }
        }
        return nil
    }

    /// Returns active private LAN IPv4 addresses of this Mac (Wi-Fi en0 preferred first) for QR pairing.
    static func localLANIPv4Addresses() -> [String] {
        var preferred: [String] = []
        var others: [String] = []
        let wifiInterface = CWWiFiClient.shared().interface()?.interfaceName ?? "en0"

        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }

        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = entry.pointee.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }

            let name = String(cString: entry.pointee.ifa_name)
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let ok = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sinPtr in
                var inAddr = sinPtr.pointee.sin_addr
                return inet_ntop(AF_INET, &inAddr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil
            }
            guard ok else { continue }
            let ip = String(cString: buffer)
            guard Validation.isPrivateLANIPv4(ip) else { continue }

            if name == wifiInterface {
                if !preferred.contains(ip) { preferred.append(ip) }
            } else if !name.hasPrefix("utun") && !name.hasPrefix("bridge") {
                if !others.contains(ip) { others.append(ip) }
            }
        }
        return preferred + others
    }

    /// Returns active IPv4 directed subnet broadcast addresses (plus 255.255.255.255) for Zero-QR UDP discovery beacons.
    static func localSubnetBroadcastAddresses() -> [String] {
        var broadcasts: [String] = ["255.255.255.255"]
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return broadcasts }
        defer { freeifaddrs(list) }

        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  (flags & IFF_BROADCAST) != 0,
                  let addr = entry.pointee.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }

            let name = String(cString: entry.pointee.ifa_name)
            if name.hasPrefix("utun") { continue }

            if let dst = entry.pointee.ifa_dstaddr, dst.pointee.sa_family == sa_family_t(AF_INET) {
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                let ok = dst.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sinPtr in
                    var inAddr = sinPtr.pointee.sin_addr
                    return inet_ntop(AF_INET, &inAddr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil
                }
                if ok {
                    let bcast = String(cString: buf)
                    if !bcast.isEmpty, !broadcasts.contains(bcast) {
                        broadcasts.insert(bcast, at: 0)
                    }
                }
            } else if let mask = entry.pointee.ifa_netmask, mask.pointee.sa_family == sa_family_t(AF_INET) {
                let ipU32 = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                let maskU32 = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                var bcastAddr = in_addr(s_addr: ipU32 | ~maskU32)
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &bcastAddr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let bcast = String(cString: buf)
                    if !bcast.isEmpty, !broadcasts.contains(bcast) {
                        broadcasts.insert(bcast, at: 0)
                    }
                }
            }
        }
        return broadcasts
    }

    static func currentTransportBadge(isUSB: Bool, isHotspot: Bool) -> String {
        if isUSB { return "USB" }
        if isHotspot { return "Hotspot" }
        if let band = wifiLink()?.band {
            switch band {
            case .ghz5, .ghz6: return "Wi-Fi 5GHz"
            case .ghz2_4:      return "Wi-Fi 2.4GHz"
            }
        }
        return "Wi-Fi"
    }

    static func computerModel() -> String {
        var size: Int = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let str = String(cString: model).trimmingCharacters(in: .whitespacesAndNewlines)
        return str.isEmpty ? "Mac" : str
    }
}
