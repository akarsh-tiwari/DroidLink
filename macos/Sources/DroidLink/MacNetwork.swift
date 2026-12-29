// Built with DroidLink by Vaibhav Tripathi.

#if canImport(CoreWLAN)
import CoreWLAN
#endif
import Darwin
import Foundation
#if canImport(IOKit)
import IOKit
import IOKit.usb
#endif
#if canImport(Network)
import Network
#endif
#if canImport(SystemConfiguration)
import SystemConfiguration
#endif

/// Wi-Fi band names used in quality and dashboard diagnostics.
enum WiFiBand: String, Sendable {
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

    struct WiFiLink: Equatable, Sendable {
        let band: WiFiBand?
        let rssi: Int
        let interfaceName: String
    }

    static func wifiLink() -> WiFiLink? {
        #if canImport(CoreWLAN)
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
        #else
        return nil
        #endif
    }

    static func wifiRouterIP() -> String? {
        #if canImport(SystemConfiguration)
        let wifiName: String?
        #if canImport(CoreWLAN)
        wifiName = CWWiFiClient.shared().interface()?.interfaceName
        #else
        wifiName = nil
        #endif
        guard let store = SCDynamicStoreCreate(nil, "DroidLink" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/IPv4" as CFString)
                as? [String] else { return nil }

        for key in keys {
            guard let info = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let router = info["Router"] as? String else { continue }
            if let wifiName, (info["InterfaceName"] as? String) != wifiName { continue }
            if Validation.isPrivateLANIPv4(router) { return router }
        }
        #endif
        return nil
    }

    /// Returns active private LAN IPv4 addresses of this Mac (Wi-Fi en0 preferred first) for QR pairing.
    static func localLANIPv4Addresses() -> [String] {
        var preferred: [String] = []
        var others: [String] = []
        let wifiInterface: String
        #if canImport(CoreWLAN)
        wifiInterface = CWWiFiClient.shared().interface()?.interfaceName ?? "en0"
        #else
        wifiInterface = "en0"
        #endif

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

// MARK: - Event-Driven USB Hot-Plug Monitor via IOKit ([OPT-2], Zero Polling)

/// Watches macOS USB device attach/detach events using `IOServiceAddMatchingNotification`
/// so Wired USB Direct Mode (`:47931`/`:47932`) activates instantaneously with 0% idle CPU.
final class MacUsbDeviceMonitor: @unchecked Sendable {
    var onUsbTopologyChanged: (@Sendable (_ attached: Bool) -> Void)?

    private let queue = DispatchQueue(label: "com.droidlink.macos.usb.iokit", qos: .utility)
    private var isRunning = false
    private var debounceWorkItem: DispatchWorkItem?
    #if canImport(IOKit)
    private var notificationPort: IONotificationPortRef?
    private var addedIterator: io_iterator_t = 0
    private var removedIterator: io_iterator_t = 0
    #endif

    deinit {
        stop()
    }

    func start() {
        queue.async { [self] in
            guard !isRunning else { return }
            isRunning = true
            #if canImport(IOKit)
            guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
                isRunning = false
                return
            }
            IONotificationPortSetDispatchQueue(port, queue)
            notificationPort = port

            let selfPtr = Unmanaged.passUnretained(self).toOpaque()

            if let matchAdd = IOServiceMatching(kIOUSBDeviceClassName) {
                let kr = IOServiceAddMatchingNotification(
                    port,
                    kIOFirstMatchNotification,
                    matchAdd,
                    Self.usbAddedCallback,
                    selfPtr,
                    &addedIterator
                )
                if kr == KERN_SUCCESS {
                    Self.drainIterator(addedIterator)
                }
            }

            if let matchRemove = IOServiceMatching(kIOUSBDeviceClassName) {
                let kr = IOServiceAddMatchingNotification(
                    port,
                    kIOTerminatedNotification,
                    matchRemove,
                    Self.usbRemovedCallback,
                    selfPtr,
                    &removedIterator
                )
                if kr == KERN_SUCCESS {
                    Self.drainIterator(removedIterator)
                }
            }
            #endif
        }
    }

    func stop() {
        queue.sync {
            guard isRunning else { return }
            isRunning = false
            debounceWorkItem?.cancel()
            debounceWorkItem = nil
            #if canImport(IOKit)
            if addedIterator != 0 {
                IOObjectRelease(addedIterator)
                addedIterator = 0
            }
            if removedIterator != 0 {
                IOObjectRelease(removedIterator)
                removedIterator = 0
            }
            if let port = notificationPort {
                IONotificationPortDestroy(port)
                notificationPort = nil
            }
            #endif
        }
    }

    /// Test hook allowing deterministic simulation of a USB attach/detach event without physical hardware.
    func simulateUsbEvent(attached: Bool) {
        queue.async { [self] in
            scheduleNotificationLocked(attached: attached, immediate: true)
        }
    }

    private func scheduleNotificationLocked(attached: Bool, immediate: Bool = false) {
        debounceWorkItem?.cancel()
        let callback = onUsbTopologyChanged
        if immediate {
            callback?(attached)
            return
        }
        let work = DispatchWorkItem {
            callback?(attached)
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    #if canImport(IOKit)
    private static func drainIterator(_ iterator: io_iterator_t) -> Int {
        var count = 0
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            IOObjectRelease(service)
            count += 1
        }
        return count
    }

    private static let usbAddedCallback: IOServiceMatchingCallback = { refcon, iterator in
        let count = MacUsbDeviceMonitor.drainIterator(iterator)
        guard count > 0, let refcon else { return }
        let monitor = Unmanaged<MacUsbDeviceMonitor>.fromOpaque(refcon).takeUnretainedValue()
        monitor.scheduleNotificationLocked(attached: true)
    }

    private static let usbRemovedCallback: IOServiceMatchingCallback = { refcon, iterator in
        let count = MacUsbDeviceMonitor.drainIterator(iterator)
        guard count > 0, let refcon else { return }
        let monitor = Unmanaged<MacUsbDeviceMonitor>.fromOpaque(refcon).takeUnretainedValue()
        monitor.scheduleNotificationLocked(attached: false)
    }
    #endif
}

// MARK: - Event-Driven Network Path Monitor via NWPathMonitor ([OPT-2], Zero Polling)

/// Watches macOS interface/routing changes via `NWPathMonitor` with zero polling timers.
final class MacNetworkPathMonitor: @unchecked Sendable {
    struct Snapshot: Equatable, Sendable {
        let isSatisfied: Bool
        let localIPv4s: [String]
        let isExpensive: Bool
    }

    var onNetworkPathChanged: (@Sendable (Snapshot) -> Void)?

    private let queue = DispatchQueue(label: "com.droidlink.macos.network.pathmonitor", qos: .utility)
    private var lastSnapshot: Snapshot?
    private var isRunning = false
    #if canImport(Network)
    private var pathMonitor: NWPathMonitor?
    #endif

    deinit {
        stop()
    }

    func start() {
        queue.async { [self] in
            guard !isRunning else { return }
            isRunning = true
            #if canImport(Network)
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                guard let self else { return }
                let ips = MacNetwork.localLANIPv4Addresses()
                let snap = Snapshot(
                    isSatisfied: path.status == .satisfied,
                    localIPv4s: ips,
                    isExpensive: path.isExpensive
                )
                if snap != self.lastSnapshot {
                    self.lastSnapshot = snap
                    self.onNetworkPathChanged?(snap)
                }
            }
            pathMonitor = monitor
            monitor.start(queue: queue)
            #endif
        }
    }

    func stop() {
        queue.sync {
            guard isRunning else { return }
            isRunning = false
            #if canImport(Network)
            pathMonitor?.cancel()
            pathMonitor = nil
            #endif
            lastSnapshot = nil
        }
    }

    /// Test hook for emitting a synthetic network path transition.
    func simulatePathChange(_ snapshot: Snapshot) {
        queue.async { [self] in
            guard snapshot != lastSnapshot else { return }
            lastSnapshot = snapshot
            onNetworkPathChanged?(snapshot)
        }
    }
}
