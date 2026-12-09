import Darwin
import Foundation
import Network

/// Discovered DroidLink peer over Bonjour (`_droidlink._tcp`) or Zero-QR UDP Subnet Beacon (`47923`).
struct DiscoveredDroidLinkPeer: Equatable, Identifiable {
    var deviceId: String
    var name: String
    var platform: String
    var model: String
    var hostIP: String?
    var controlPort: Int
    var transferPort: Int
    var shortFingerprint: String
    var endpoint: NWEndpoint
    var transportHint: String = "Wi-Fi"

    var id: String { deviceId }
}

/// Dual-engine local discovery combining Bonjour (`NWBrowser` `_droidlink._tcp`) with a lightweight
/// UDP Subnet Beacon (`255.255.255.255:47923`) so nearby unpaired & paired Android devices appear instantly
/// for 1-tap Zero-QR pairing even on mobile hotspots or multicast-filtering routers.
final class DroidLinkDiscovery: @unchecked Sendable {

    var onPeersChanged: (([DiscoveredDroidLinkPeer]) -> Void)?

    private let queue = DispatchQueue(label: "com.droidlink.discovery", qos: .userInitiated)
    private var browser: NWBrowser?
    private let localDeviceId: String

    private var bonjourPeers: [String: DiscoveredDroidLinkPeer] = [:]
    private var udpPeers: [String: (peer: DiscoveredDroidLinkPeer, seenAt: Date)] = [:]

    private var udpSocketFD: Int32 = -1
    private var udpReadSource: DispatchSourceRead?
    private var beaconTimer: DispatchSourceTimer?

    private var advertisedControlPort: Int = Int(DroidLinkProtocol.defaultControlPort)
    private var advertisedTransferPort: Int = Int(DroidLinkProtocol.defaultTransferPort)
    private var localShortFingerprint: String = ""

    init(localDeviceId: String) {
        self.localDeviceId = localDeviceId
    }

    func updateLocalPresence(controlPort: Int, transferPort: Int, shortFingerprint: String) {
        queue.async { [self] in
            self.advertisedControlPort = controlPort
            self.advertisedTransferPort = transferPort
            self.localShortFingerprint = String(shortFingerprint.prefix(16)).uppercased()
            self.sendUDPBeaconLocked()
        }
    }

    func broadcastPresenceNow() {
        queue.async { [self] in
            self.sendUDPBeaconLocked()
        }
    }

    func start() {
        queue.async { [self] in
            startBonjourLocked()
            startUDPBeaconLocked()
        }
    }

    func stop() {
        queue.async { [self] in
            browser?.cancel()
            browser = nil
            stopUDPBeaconLocked()
            bonjourPeers.removeAll()
            udpPeers.removeAll()
        }
    }

    // MARK: Engine 1 — Bonjour / mDNS (`_droidlink._tcp`)

    private func startBonjourLocked() {
        guard browser == nil else { return }
        let params = NWParameters()
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: DroidLinkProtocol.bonjourServiceType,
            domain: nil
        )
        let browser = NWBrowser(for: descriptor, using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.handleBonjourResults(results)
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.restartBonjourLater()
            }
        }
        self.browser = browser
        browser.start(queue: queue)
    }

    private func restartBonjourLater() {
        browser?.cancel()
        browser = nil
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.startBonjourLocked()
        }
    }

    private func handleBonjourResults(_ results: Set<NWBrowser.Result>) {
        var fresh: [String: DiscoveredDroidLinkPeer] = [:]
        for result in results {
            guard case .bonjour(let txt) = result.metadata else { continue }
            let dict = Self.parseTXT(txt)
            guard let id = dict["id"], Validation.isSafeIdentifier(id), id != localDeviceId else { continue }
            let plat = dict["plat"] ?? "android"
            guard plat == "android" else { continue }
            let name = QuickShareInbound.cleanLabel(dict["name"] ?? "Android Phone", fallback: "Android Phone")
            let model = QuickShareInbound.cleanLabel(dict["model"] ?? "Android", fallback: "Android")
            let wsPort = dict["ws"].flatMap(Int.init) ?? Int(DroidLinkProtocol.defaultControlPort)
            let xferPort = dict["xfer"].flatMap(Int.init) ?? Int(DroidLinkProtocol.defaultTransferPort)
            guard Validation.isValidPort(wsPort), Validation.isValidPort(xferPort) else { continue }
            let fp = (dict["fp"] ?? "").uppercased()
            let ip = dict["ip"].flatMap { Validation.isPrivateLANIPv4($0) ? $0 : nil }
            let hint = dict["band"].flatMap { $0.isEmpty ? nil : $0 } ?? MacNetwork.currentTransportBadge(isUSB: false, isHotspot: false)

            fresh[id] = DiscoveredDroidLinkPeer(
                deviceId: id,
                name: name,
                platform: plat,
                model: model,
                hostIP: ip,
                controlPort: wsPort,
                transferPort: xferPort,
                shortFingerprint: fp,
                endpoint: result.endpoint,
                transportHint: hint
            )
        }
        bonjourPeers = fresh
        emitMergedPeersLocked()
    }

    // MARK: Engine 2 — UDP Subnet Beacon (`0.0.0.0:47923`)

    private func startUDPBeaconLocked() {
        guard udpSocketFD < 0 else { return }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }

        var yes: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var bindAddr = sockaddr_in()
        bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bindAddr.sin_family = sa_family_t(AF_INET)
        bindAddr.sin_port = DroidLinkProtocol.udpBeaconPort.bigEndian
        bindAddr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bound = withUnsafePointer(to: &bindAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            return
        }

        udpSocketFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.drainUDPSocketLocked()
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        source.resume()
        udpReadSource = source

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.3, repeating: 3.0)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.sendUDPBeaconLocked()
            self.pruneStaleUDPPeersLocked()
        }
        timer.resume()
        beaconTimer = timer
    }

    private func stopUDPBeaconLocked() {
        beaconTimer?.cancel()
        beaconTimer = nil
        if let src = udpReadSource {
            udpReadSource = nil
            udpSocketFD = -1
            src.cancel()
        } else if udpSocketFD >= 0 {
            Darwin.close(udpSocketFD)
            udpSocketFD = -1
        }
    }

    private func sendUDPBeaconLocked() {
        guard udpSocketFD >= 0,
              let localIP = MacNetwork.localLANIPv4Addresses().first,
              Validation.isPrivateLANIPv4(localIP) else { return }

        let fp = localShortFingerprint.isEmpty
            ? String(((try? DroidLinkKeychain.shared.ensureIdentity().fingerprint) ?? "").prefix(16))
            : localShortFingerprint
        let beacon = DroidLinkUDPBeacon(
            id: localDeviceId,
            name: QuickShareReceiver.macName(),
            plat: "macos",
            model: MacNetwork.computerModel(),
            ip: localIP,
            ws: advertisedControlPort,
            xfer: advertisedTransferPort,
            fp: fp.uppercased(),
            band: MacNetwork.currentTransportBadge(isUSB: false, isHotspot: false)
        )
        guard let payload = try? JSONEncoder().encode(beacon), payload.count <= 1024 else { return }

        for targetIP in MacNetwork.localSubnetBroadcastAddresses() {
            var dst = sockaddr_in()
            dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            dst.sin_family = sa_family_t(AF_INET)
            dst.sin_port = DroidLinkProtocol.udpBeaconPort.bigEndian
            guard Darwin.inet_pton(AF_INET, targetIP, &dst.sin_addr) == 1 else { continue }

            payload.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                withUnsafePointer(to: &dst) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        _ = Darwin.sendto(udpSocketFD, base, payload.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    private func drainUDPSocketLocked() {
        guard udpSocketFD >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 2048)
        var changed = false

        while true {
            var sender = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &sender) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.recvfrom(udpSocketFD, &buf, buf.count, 0, sa, &senderLen)
                }
            }
            if count <= 0 { break }

            var ipChars = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sinAddr = sender.sin_addr
            let senderIP: String? = Darwin.inet_ntop(AF_INET, &sinAddr, &ipChars, socklen_t(INET_ADDRSTRLEN)) != nil
                ? String(cString: ipChars)
                : nil

            let packet = Data(buf.prefix(count))
            guard let beacon = try? JSONDecoder().decode(DroidLinkUDPBeacon.self, from: packet),
                  beacon.t == "dl_beacon",
                  beacon.plat == "android",
                  Validation.isSafeIdentifier(beacon.id),
                  beacon.id != localDeviceId,
                  Validation.isValidPort(beacon.ws),
                  Validation.isValidPort(beacon.xfer) else { continue }

            let resolvedIP: String? = {
                if let s = senderIP, Validation.isPrivateLANIPv4(s) { return s }
                if Validation.isPrivateLANIPv4(beacon.ip) { return beacon.ip }
                return nil
            }()
            guard let validIP = resolvedIP,
                  let nwPort = NWEndpoint.Port(rawValue: UInt16(beacon.ws)) else { continue }

            let peer = DiscoveredDroidLinkPeer(
                deviceId: beacon.id,
                name: QuickShareInbound.cleanLabel(beacon.name, fallback: "Android Phone"),
                platform: "android",
                model: QuickShareInbound.cleanLabel(beacon.model, fallback: "Android"),
                hostIP: validIP,
                controlPort: beacon.ws,
                transferPort: beacon.xfer,
                shortFingerprint: String(beacon.fp.prefix(64)).uppercased(),
                endpoint: .hostPort(host: NWEndpoint.Host(validIP), port: nwPort),
                transportHint: QuickShareInbound.cleanLabel(beacon.band ?? "Wi-Fi", fallback: "Wi-Fi")
            )
            if udpPeers[beacon.id]?.peer != peer { changed = true }
            udpPeers[beacon.id] = (peer, Date())
        }

        if changed {
            emitMergedPeersLocked()
        }
    }

    private func pruneStaleUDPPeersLocked() {
        let now = Date()
        let before = udpPeers.count
        udpPeers = udpPeers.filter { now.timeIntervalSince($0.value.seenAt) <= 16.0 }
        if udpPeers.count != before {
            emitMergedPeersLocked()
        }
    }

    private func emitMergedPeersLocked() {
        var merged = bonjourPeers
        for (id, entry) in udpPeers {
            if var existing = merged[id] {
                if existing.hostIP == nil { existing.hostIP = entry.peer.hostIP }
                if existing.shortFingerprint.isEmpty { existing.shortFingerprint = entry.peer.shortFingerprint }
                merged[id] = existing
            } else {
                merged[id] = entry.peer
            }
        }
        let sorted = merged.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        DispatchQueue.main.async { [weak self] in
            self?.onPeersChanged?(sorted)
        }
    }

    static func parseTXT(_ record: NWTXTRecord) -> [String: String] {
        var out: [String: String] = [:]
        for key in ["v", "id", "name", "plat", "model", "ip", "ws", "xfer", "fp", "band"] {
            if let entry = record.getEntry(for: key) {
                switch entry {
                case .string(let s): out[key] = s
                case .data(let d):
                    if let s = String(data: d, encoding: .utf8) { out[key] = s }
                default: break
                }
            }
        }
        return out
    }
}
