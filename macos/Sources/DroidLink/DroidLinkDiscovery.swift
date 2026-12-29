// Built with DroidLink by Vaibhav Tripathi.

#if os(macOS)
import AppKit
#endif
import Darwin
import Foundation
import Network

/// Discovered DroidLink peer over Bonjour (`_droidlink._tcp`) or Zero-QR UDP Subnet Beacon (`47923`).
struct DiscoveredDroidLinkPeer: Equatable, Identifiable, Sendable {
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

/// Dual-engine local discovery combining Bonjour (`NWBrowser` `_droidlink._tcp`) with an energy-disciplined
/// UDP Subnet Beacon (`255.255.255.255:47923`) (`[OPT-4]`):
/// - Runs 15-second burst UDP broadcasts on launch, pairing, disconnect, or network change, then stops automatically.
/// - Enters quiet standby whenever connected to a peer (zero UDP broadcast floods).
/// - Completely pauses Bonjour + UDP sockets on macOS display/system sleep and resumes cleanly on wake.
final class DroidLinkDiscovery: @unchecked Sendable {

    static let defaultBurstDurationSeconds: TimeInterval = 15.0
    static let burstBeaconIntervalSeconds: TimeInterval = 2.5

    var onPeersChanged: (([DiscoveredDroidLinkPeer]) -> Void)?

    private let queue = DispatchQueue(label: "com.droidlink.discovery", qos: .utility)
    private let stateLock = NSLock()
    private var browser: NWBrowser?
    private let localDeviceId: String
    private let enableNetworkIO: Bool
    private let burstDurationSeconds: TimeInterval

    private var bonjourPeers: [String: DiscoveredDroidLinkPeer] = [:]
    private var udpPeers: [String: (peer: DiscoveredDroidLinkPeer, seenAt: Date)] = [:]

    private var udpSocketFD: Int32 = -1
    private var udpReadSource: DispatchSourceRead?
    private var burstBeaconTimer: DispatchSourceTimer?
    private var burstStopTimer: DispatchSourceTimer?
    private var workspaceObservers: [NSObjectProtocol] = []

    private var _isStarted: Bool = false
    private var _isBurstActive: Bool = false
    private var _isPausedForSleep: Bool = false
    private var _isConnectedStandby: Bool = false
    private var _burstTriggerCount: Int = 0
    private var _lastBurstReason: String = ""

    private var advertisedControlPort: Int = Int(DroidLinkProtocol.defaultControlPort)
    private var advertisedTransferPort: Int = Int(DroidLinkProtocol.defaultTransferPort)
    private var localShortFingerprint: String = ""

    init(
        localDeviceId: String,
        observeSystemEvents: Bool = true,
        enableNetworkIO: Bool = true,
        burstDurationSeconds: TimeInterval = DroidLinkDiscovery.defaultBurstDurationSeconds
    ) {
        self.localDeviceId = localDeviceId
        self.enableNetworkIO = enableNetworkIO
        self.burstDurationSeconds = max(0.05, burstDurationSeconds)
        if observeSystemEvents {
            installSleepObservers()
        }
    }

    deinit {
        #if os(macOS)
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
        #endif
        workspaceObservers.removeAll()
        burstBeaconTimer?.cancel()
        burstStopTimer?.cancel()
        browser?.cancel()
        if let src = udpReadSource {
            src.cancel()
        } else if udpSocketFD >= 0 {
            Darwin.close(udpSocketFD)
        }
    }

    // MARK: - Observable Power & Burst State (Thread-Safe)

    var isBurstActive: Bool {
        stateLock.withLock { _isBurstActive }
    }

    var isPausedForSleep: Bool {
        stateLock.withLock { _isPausedForSleep }
    }

    var isConnectedStandby: Bool {
        stateLock.withLock { _isConnectedStandby }
    }

    var burstTriggerCount: Int {
        stateLock.withLock { _burstTriggerCount }
    }

    var lastBurstReason: String {
        stateLock.withLock { _lastBurstReason }
    }

    // MARK: - Public Lifecycle & Burst Controls

    func updateLocalPresence(controlPort: Int, transferPort: Int, shortFingerprint: String) {
        queue.async { [self] in
            self.advertisedControlPort = controlPort
            self.advertisedTransferPort = transferPort
            self.localShortFingerprint = String(shortFingerprint.prefix(16)).uppercased()
            let canEmit = stateLock.withLock { _isStarted && !_isPausedForSleep && !_isConnectedStandby }
            if canEmit {
                self.sendUDPBeaconLocked()
            }
        }
    }

    /// Triggers a bounded 15-second burst discovery (e.g. launch, pairing UI opened, disconnect, network change).
    func triggerBurstDiscovery(reason: String = "manual") {
        queue.async { [self] in
            self.triggerBurstDiscoveryLocked(reason: reason)
        }
    }

    /// Backward-compatible helper that fires a bounded discovery burst instead of continuous polling.
    func broadcastPresenceNow() {
        triggerBurstDiscovery(reason: "presence_refresh")
    }

    /// Switches discovery into quiet standby when connected to a peer, or triggers a 15s burst on disconnect.
    func setConnectedStandby(_ connected: Bool) {
        queue.sync { [self] in
            let previous = stateLock.withLock { () -> Bool in
                let old = _isConnectedStandby
                _isConnectedStandby = connected
                return old
            }
            if connected {
                stopBurstTimersLocked()
            } else if previous && stateLock.withLock({ _isStarted && !_isPausedForSleep }) {
                triggerBurstDiscoveryLocked(reason: "peer_disconnected")
            }
        }
    }

    /// Completely pauses Bonjour & UDP discovery while macOS display or system is asleep (`[OPT-4]`).
    func setSystemOrDisplaySleeping(_ sleeping: Bool) {
        queue.sync { [self] in
            let changed = stateLock.withLock { () -> Bool in
                guard _isPausedForSleep != sleeping else { return false }
                _isPausedForSleep = sleeping
                return true
            }
            guard changed else { return }

            if sleeping {
                stopBurstTimersLocked()
                browser?.cancel()
                browser = nil
                stopUDPListenerLocked()
            } else if stateLock.withLock({ _isStarted }) {
                if enableNetworkIO {
                    startBonjourLocked()
                    startUDPListenerLocked()
                }
                if !stateLock.withLock({ _isConnectedStandby }) {
                    triggerBurstDiscoveryLocked(reason: "display_wake")
                }
            }
        }
    }

    func start() {
        queue.sync { [self] in
            stateLock.withLock { _isStarted = true }
            guard !stateLock.withLock({ _isPausedForSleep }) else { return }
            if enableNetworkIO {
                startBonjourLocked()
                startUDPListenerLocked()
            }
            if !stateLock.withLock({ _isConnectedStandby }) {
                triggerBurstDiscoveryLocked(reason: "launch")
            }
        }
    }

    func stop() {
        queue.sync { [self] in
            stateLock.withLock {
                _isStarted = false
                _isBurstActive = false
            }
            stopBurstTimersLocked()
            browser?.cancel()
            browser = nil
            stopUDPListenerLocked()
            bonjourPeers.removeAll()
            udpPeers.removeAll()
        }
    }

    // MARK: - Burst Timer Management (15s Bounded Burst, Zero Idle Wakeups)

    private func triggerBurstDiscoveryLocked(reason: String) {
        let allowed = stateLock.withLock { _isStarted && !_isPausedForSleep && !_isConnectedStandby }
        guard allowed else {
            stopBurstTimersLocked()
            return
        }

        stopBurstTimersLocked()
        stateLock.withLock {
            _isBurstActive = true
            _burstTriggerCount += 1
            _lastBurstReason = reason
        }

        if enableNetworkIO {
            if browser == nil { startBonjourLocked() }
            if udpSocketFD < 0 { startUDPListenerLocked() }
            sendUDPBeaconLocked()
            pruneStaleUDPPeersLocked()
        }

        let beacon = DispatchSource.makeTimerSource(queue: queue)
        beacon.schedule(
            deadline: .now() + Self.burstBeaconIntervalSeconds,
            repeating: Self.burstBeaconIntervalSeconds,
            leeway: .milliseconds(500)
        )
        beacon.setEventHandler { [weak self] in
            guard let self else { return }
            let active = self.stateLock.withLock { self._isStarted && !self._isPausedForSleep && !self._isConnectedStandby && self._isBurstActive }
            guard active else {
                self.stopBurstTimersLocked()
                return
            }
            if self.enableNetworkIO {
                self.sendUDPBeaconLocked()
                self.pruneStaleUDPPeersLocked()
            }
        }
        beacon.resume()
        burstBeaconTimer = beacon

        let stopper = DispatchSource.makeTimerSource(queue: queue)
        stopper.schedule(deadline: .now() + burstDurationSeconds, leeway: .milliseconds(250))
        stopper.setEventHandler { [weak self] in
            self?.stopBurstTimersLocked()
        }
        stopper.resume()
        burstStopTimer = stopper
    }

    private func stopBurstTimersLocked() {
        burstBeaconTimer?.cancel()
        burstBeaconTimer = nil
        burstStopTimer?.cancel()
        burstStopTimer = nil
        stateLock.withLock { _isBurstActive = false }
    }

    private func installSleepObservers() {
        #if os(macOS)
        let nc = NSWorkspace.shared.notificationCenter
        let sleepNames: [NSNotification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification
        ]
        for name in sleepNames {
            let obs = nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.setSystemOrDisplaySleeping(true)
            }
            workspaceObservers.append(obs)
        }
        let wakeNames: [NSNotification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification
        ]
        for name in wakeNames {
            let obs = nc.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.setSystemOrDisplaySleeping(false)
            }
            workspaceObservers.append(obs)
        }
        #endif
    }

    // MARK: - Engine 1 — Bonjour / mDNS (`_droidlink._tcp`)

    private func startBonjourLocked() {
        guard enableNetworkIO, browser == nil, !stateLock.withLock({ _isPausedForSleep }) else { return }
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
            guard let self else { return }
            guard self.stateLock.withLock({ self._isStarted && !self._isPausedForSleep }) else { return }
            self.startBonjourLocked()
        }
    }

    private func handleBonjourResults(_ results: Set<NWBrowser.Result>) {
        var fresh: [String: DiscoveredDroidLinkPeer] = [:]
        for result in results {
            guard case .bonjour(let txt) = result.metadata else { continue }
            let dict = Self.parseTXT(txt)
            guard let id = dict["id"], Validation.isSafeIdentifier(id), id != localDeviceId else { continue }
            let plat = dict["plat"] ?? "android"
            guard plat == "android" || plat == "ios" else { continue }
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

    // MARK: - Engine 2 — UDP Subnet Listener (`0.0.0.0:47923`)

    private func startUDPListenerLocked() {
        guard enableNetworkIO, udpSocketFD < 0, !stateLock.withLock({ _isPausedForSleep }) else { return }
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
    }

    private func stopUDPListenerLocked() {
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
        guard enableNetworkIO,
              udpSocketFD >= 0,
              !stateLock.withLock({ _isPausedForSleep || _isConnectedStandby }),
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
                  beacon.plat == "android" || beacon.plat == "ios",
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
                platform: beacon.plat,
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
