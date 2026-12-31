import CryptoKit
import DroidLinkCore
import Foundation
import Network
import Security

/// Pending pairing prompt displayed in macOS UI when an un-paired Android device initiates pairing without a QR/PIN proof.
struct PendingPairingRequest: Identifiable, Equatable {
    let id: UUID
    let deviceId: String
    let deviceName: String
    let model: String
    let certFingerprint: String
    let sasCode: String
}

/// Active transport kind for DroidLink Continuity.
enum ContinuityTransportKind: String, Equatable {
    case usb = "USB"
    case wifi = "Wi-Fi"
    case hotspot = "Hotspot"
}

/// Observable Dual-Engine Connection State Machine phase.
enum ContinuityConnectionPhase: String, Equatable {
    case disconnected = "Disconnected"
    case probing = "Searching nearby…"
    case handshaking = "Connecting…"
    case connected = "Connected"
}

/// Manages the encrypted TLS 1.2/1.3 RFC 6455 WebSocket control plane (`NWListener` + `NWConnection`),
/// Bonjour service advertisement (`_droidlink._tcp`), QR + 6-digit PIN + SAS pairing,
/// mutual X.509 certificate pinning, USB `adb forward` preference, and auto-reconnection.
final class DroidLinkSessionManager: @unchecked Sendable {

    struct Callbacks {
        var onListening: (UInt16) -> Void = { _ in }
        var onPhaseChanged: (ContinuityConnectionPhase) -> Void = { _ in }
        var onConnected: (_ device: TrustedAndroidDevice, _ transport: ContinuityTransportKind, _ peerHost: String) -> Void = { _, _, _ in }
        var onDisconnected: () -> Void = {}
        var onPairingPrompt: (PendingPairingRequest) -> Void = { _ in }
        var onPairingFailed: (String) -> Void = { _ in }
        var onLatencyMs: (Int) -> Void = { _ in }
        var onBattery: (V1BatteryStatusPayload) -> Void = { _ in }
        var onClipboard: (ClipboardUpdatePayload) -> Void = { _ in }
        var onNotificationPost: (V1NotificationPostPayload) -> Void = { _ in }
        var onNotificationDismiss: (String) -> Void = { _ in }
        var onCallEvent: (CallEventPayload) -> Void = { _ in }
        var onSmsEvent: (SmsEventPayload) -> Void = { _ in }
        var onTransferOffer: (_ offer: TransferOfferPayload, _ peerHost: String) -> Void = { _, _ in }
        var onTransferDecision: (TransferDecisionPayload) -> Void = { _ in }
        var onTransferCancel: (TransferCancelPayload) -> Void = { _ in }
        var onTransferProgress: (TransferProgressPayload) -> Void = { _ in }
        var onTransferComplete: (TransferCompletePayload) -> Void = { _ in }
        var onUrlShare: (UrlSharePayload) -> Void = { _ in }
        var onTextShare: (TextSharePayload) -> Void = { _ in }
        var onCapabilitiesNegotiated: (NegotiatedSessionCapabilities) -> Void = { _ in }
        var onTrustResetRequired: (String) -> Void = { _ in }
        var onV2Envelope: (Data) -> Void = { _ in }
    }

    var callbacks = Callbacks()
    var lanOnlyStrictModeProvider: (@Sendable () -> Bool)?
    private(set) var negotiatedCapabilities: NegotiatedSessionCapabilities = .v1Fallback

    private let queue = DispatchQueue(label: "com.droidlink.session", qos: .userInitiated)
    private let keychain: DroidLinkKeychain
    private var listener: NWListener?
    private var activeConnection: PeerConnection?
    private var pendingConnections: [UUID: PeerConnection] = [:]
    private var pendingPairingAnswers: [UUID: (Bool) -> Void] = [:]
    private var activeQRToken: String = PairingQRCode.randomString(16, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")
    private var activePairingPIN: String = PairingQRCode.randomString(6, from: "0123456789")
    private var heartbeatTimer: DispatchSourceTimer?
    private var heartbeatIntervalSeconds: TimeInterval = 8.0
    private var transferPort: Int = Int(DroidLinkProtocol.defaultTransferPort)
    private var listeningPort: UInt16 = DroidLinkProtocol.defaultControlPort
    private var dialingHosts: Set<String> = []

    init(keychain: DroidLinkKeychain = .shared) {
        self.keychain = keychain
    }

    /// Builds a Protocol V2/V3 `dl2://` compact QR pairing URI carrying the full 64-hex SHA-256 DER fingerprint.
    func buildCompactQRURI(hosts: [String]) throws -> String {
        let identity = try keychain.ensureIdentity()
        let token = currentQRToken
        let port = queue.sync { Int(listeningPort) }
        let sanitizedHosts = hosts.filter { Validation.isPrivateLANIPv4($0) }
        let payload = CompactQRPayload(
            v: DroidLinkPorts.protocolVersion,
            id: keychain.localDeviceId,
            n: String(QuickShareReceiver.macName().prefix(24)),
            h: sanitizedHosts.isEmpty ? ["192.168.1.2"] : Array(sanitizedHosts.prefix(4)),
            p: port,
            fp: identity.fingerprint,
            t: token
        )
        return try payload.encodeURI()
    }

    /// Adjusts heartbeat keep-alive cadence dynamically from `EcoPowerCoordinator` (`[FEAT-12]`).
    func updateHeartbeatInterval(ms: Int) {
        let clampedSeconds = max(5.0, min(180.0, Double(ms) / 1000.0))
        queue.async { [self] in
            guard abs(self.heartbeatIntervalSeconds - clampedSeconds) >= 0.5 else { return }
            self.heartbeatIntervalSeconds = clampedSeconds
            if self.activeConnection?.isOpen == true {
                self.startHeartbeatIfConnected()
            }
        }
    }

    var isHeartbeatTimerRunning: Bool {
        queue.sync { heartbeatTimer != nil }
    }

    var currentQRToken: String {
        queue.sync { activeQRToken }
    }

    var currentPairingPIN: String {
        queue.sync { activePairingPIN }
    }

    func rotateQRToken() -> String {
        queue.sync {
            activeQRToken = PairingQRCode.randomString(16, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")
            activePairingPIN = PairingQRCode.randomString(6, from: "0123456789")
            return activeQRToken
        }
    }

    func setTransferPort(_ port: Int) {
        queue.async { [self] in
            self.transferPort = port
            self.updateBonjourTXT()
        }
    }

    func startServer() {
        queue.async { [self] in
            guard listener == nil else { return }
            let identityInfo: (secIdentity: SecIdentity, certDER: Data, fingerprint: String)
            do {
                identityInfo = try keychain.ensureIdentity()
            } catch {
                let msg = "Could not initialize Mac TLS identity: \(error.localizedDescription)"
                DispatchQueue.main.async { self.callbacks.onPairingFailed(msg) }
                return
            }
            guard let secIdentity = sec_identity_create(identityInfo.secIdentity) else { return }

            let parameters = Self.makeRawTLSStreamParameters(secIdentity: secIdentity, peerCertBox: nil, isServer: true)
            let port = NWEndpoint.Port(rawValue: DroidLinkProtocol.defaultControlPort) ?? .any
            let created = (try? NWListener(using: parameters, on: port)) ?? (try? NWListener(using: parameters))
            guard let listener = created else { return }

            listener.newConnectionHandler = { [weak self] nwConn in
                self?.handleInboundConnection(nwConn, localFingerprint: identityInfo.fingerprint)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener, self.listener === listener else { return }
                if case .ready = state, let actualPort = listener.port?.rawValue {
                    self.listeningPort = actualPort
                    self.updateBonjourTXT()
                    DispatchQueue.main.async { self.callbacks.onListening(actualPort) }
                }
            }
            self.listener = listener
            updateBonjourTXT()
            listener.start(queue: queue)
            // Heartbeat timer stays paused while disconnected so macOS App Nap activates cleanly ([OPT-2]).
        }
    }

    func stop() {
        queue.async { [self] in
            heartbeatTimer?.cancel()
            heartbeatTimer = nil
            listener?.cancel()
            listener = nil
            activeConnection?.close()
            activeConnection = nil
            for c in pendingConnections.values { c.close() }
            pendingConnections.removeAll()
            pendingPairingAnswers.removeAll()
            dialingHosts.removeAll()
        }
    }

    func stopAndWait() {
        queue.sync {
            heartbeatTimer?.cancel()
            heartbeatTimer = nil
            listener?.cancel()
            listener = nil
            activeConnection?.close()
            activeConnection = nil
            for c in pendingConnections.values { c.close() }
            pendingConnections.removeAll()
            pendingPairingAnswers.removeAll()
            dialingHosts.removeAll()
        }
    }

    /// Cleanly wipes all active/pending sockets, revokes trust, rotates tokens, and restarts the TLS listener.
    func resetAllTrustAndRestart() {
        stopAndWait()
        keychain.resetAllTrustedDevices()
        _ = rotateQRToken()
        DispatchQueue.main.async {
            self.callbacks.onDisconnected()
            self.callbacks.onPhaseChanged(.disconnected)
        }
        startServer()
    }

    func disconnectActive() {
        queue.async { [self] in
            stopHeartbeat()
            activeConnection?.close()
            activeConnection = nil
            DispatchQueue.main.async { self.callbacks.onDisconnected() }
        }
    }

    func revokeAndDisconnect(deviceId: String) {
        queue.async { [self] in
            if activeConnection?.trustedDevice?.deviceId == deviceId {
                sendEnvelope(type: .pairRevoke, payload: EmptyPayload(), on: activeConnection)
                stopHeartbeat()
                activeConnection?.close()
                activeConnection = nil
                DispatchQueue.main.async { self.callbacks.onDisconnected() }
            }
            keychain.revokeTrustedDevice(deviceId: deviceId)
        }
    }

    func answerPairing(requestId: UUID, accept: Bool) {
        queue.async { [self] in
            let handler = pendingPairingAnswers.removeValue(forKey: requestId)
            handler?(accept)
        }
    }

    // MARK: Outbound Dialing (Wired USB Direct preferred over Wi-Fi)

    func connectToUSB(localPort: Int = DroidLinkProtocol.usbForwardedControlPort) {
        queue.async { [self] in
            if let active = activeConnection, active.transport == .usb, active.isOpen { return }
            dial(host: "127.0.0.1", port: localPort, transport: .usb, initiatePairing: false, userInitiated: false)
        }
    }

    /// Event-driven Wired USB Direct Mode dialer targeting `:47931` (`DroidLinkPorts.usbWsPort`).
    func connectToUsbDirect() {
        connectToUSB(localPort: Int(DroidLinkPorts.usbWsPort))
    }

    func connectToPeer(host: String, port: Int, initiatePairing: Bool = false, userInitiated: Bool = false) {
        let lanOnlyStrict = lanOnlyStrictModeProvider?() ?? false
        guard Validation.isDirectContinuityPeerIPv4(host, lanOnlyStrict: lanOnlyStrict), Validation.isValidPort(port) else { return }
        queue.async { [self] in
            if initiatePairing {
                // Force-clear any stale dial locks or zombie sessions so clean re-pairing never blocks!
                dialingHosts.remove("\(host):\(port)")
                if let active = activeConnection, active.explicitHost == host {
                    active.close()
                    activeConnection = nil
                }
            } else if activeConnection?.isOpen == true {
                return
            }
            dial(host: host, port: port, transport: .wifi, initiatePairing: initiatePairing, userInitiated: userInitiated)
        }
    }

    func connectToBonjourEndpoint(_ peer: DiscoveredDroidLinkPeer, initiatePairing: Bool = false, userInitiated: Bool = false) {
        queue.async { [self] in
            // Detect reinstalled app / changed certificate on a previously paired deviceId:
            var shouldPair = initiatePairing
            if let existing = keychain.trustedDevice(byId: peer.deviceId),
               !peer.shortFingerprint.isEmpty,
               !existing.certFingerprint.uppercased().hasPrefix(peer.shortFingerprint.uppercased()) {
                if userInitiated || initiatePairing {
                    shouldPair = true
                } else {
                    // Do not spam dead-cert HELLO loops during background probe; wait for 1-tap or QR re-pair.
                    return
                }
            }

            if shouldPair {
                if let ip = peer.hostIP { dialingHosts.remove("\(ip):\(peer.controlPort)") }
                dialingHosts.remove("bonjour:\(peer.deviceId)")
                if let active = activeConnection, active.trustedDevice?.deviceId == peer.deviceId {
                    active.close()
                    activeConnection = nil
                }
            } else if activeConnection?.isOpen == true {
                return
            }

            // If Android advertised its exact LAN or Mesh VPN IPv4 in TXT / UDP beacon, prefer direct IPv4 dial so explicitHost is immediately set!
            let lanOnlyStrict = lanOnlyStrictModeProvider?() ?? false
            if let ip = peer.hostIP, Validation.isDirectContinuityPeerIPv4(ip, lanOnlyStrict: lanOnlyStrict) {
                dial(host: ip, port: peer.controlPort, transport: .wifi, initiatePairing: shouldPair, userInitiated: userInitiated)
                return
            }

            let identityInfo: (secIdentity: SecIdentity, certDER: Data, fingerprint: String)
            do {
                identityInfo = try keychain.ensureIdentity()
            } catch {
                DispatchQueue.main.async { self.callbacks.onPairingFailed(error.localizedDescription) }
                return
            }
            guard let secIdentity = sec_identity_create(identityInfo.secIdentity) else { return }

            let key = "bonjour:\(peer.deviceId)"
            guard !dialingHosts.contains(key) else { return }
            dialingHosts.insert(key)
            if shouldPair || userInitiated {
                DispatchQueue.main.async { self.callbacks.onPhaseChanged(.handshaking) }
            }

            let certBox = PeerCertBox()
            let params = Self.makeRawTLSStreamParameters(secIdentity: secIdentity, peerCertBox: certBox, isServer: false)
            let nwConn = NWConnection(to: peer.endpoint, using: params)
            let wrapper = PeerConnection(nwConnection: nwConn, certBox: certBox, transport: .wifi,
                                         isOutbound: true, initiatePairing: shouldPair, userInitiated: userInitiated,
                                         localFingerprint: identityInfo.fingerprint)
            pendingConnections[wrapper.id] = wrapper
            setupHandlers(for: wrapper)
            scheduleHandshakeWatchdog(for: wrapper, dialKey: key)
            nwConn.start(queue: queue)
        }
    }

    private func dial(host: String, port: Int, transport: ContinuityTransportKind, initiatePairing: Bool, userInitiated: Bool) {
        let key = "\(host):\(port)"
        guard !dialingHosts.contains(key),
              let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return }

        let identityInfo: (secIdentity: SecIdentity, certDER: Data, fingerprint: String)
        do {
            identityInfo = try keychain.ensureIdentity()
        } catch {
            if initiatePairing || userInitiated {
                DispatchQueue.main.async { self.callbacks.onPairingFailed(error.localizedDescription) }
            }
            return
        }
        guard let secIdentity = sec_identity_create(identityInfo.secIdentity) else { return }
        dialingHosts.insert(key)
        if initiatePairing || userInitiated {
            DispatchQueue.main.async { self.callbacks.onPhaseChanged(.handshaking) }
        }

        let certBox = PeerCertBox()
        let params = Self.makeRawTLSStreamParameters(secIdentity: secIdentity, peerCertBox: certBox, isServer: false)
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        let nwConn = NWConnection(to: endpoint, using: params)
        let wrapper = PeerConnection(nwConnection: nwConn, certBox: certBox, transport: transport,
                                     isOutbound: true, initiatePairing: initiatePairing, userInitiated: userInitiated,
                                     localFingerprint: identityInfo.fingerprint)
        wrapper.explicitHost = host
        wrapper.dialPort = port
        pendingConnections[wrapper.id] = wrapper
        setupHandlers(for: wrapper)
        scheduleHandshakeWatchdog(for: wrapper, dialKey: key)
        nwConn.start(queue: queue)
    }

    private func scheduleHandshakeWatchdog(for wrapper: PeerConnection, dialKey: String?) {
        queue.asyncAfter(deadline: .now() + 4.5) { [weak self, weak wrapper] in
            if let dialKey { self?.dialingHosts.remove(dialKey) }
            guard let self, let wrapper else { return }
            // If still unauthenticated and not waiting on user SAS prompt, force-cancel stale half-open socket!
            if self.pendingConnections[wrapper.id] != nil, !wrapper.awaitingUserPairingPrompt {
                wrapper.close()
                self.pendingConnections.removeValue(forKey: wrapper.id)
                if self.activeConnection == nil {
                    let fallbackPhase: ContinuityConnectionPhase = (wrapper.userInitiated || wrapper.initiatePairing || self.keychain.loadTrustedDevices().isEmpty)
                        ? .disconnected
                        : .probing
                    DispatchQueue.main.async { self.callbacks.onPhaseChanged(fallbackPhase) }
                }
            }
        }
    }

    private func handleInboundConnection(_ nwConn: NWConnection, localFingerprint: String) {
        guard pendingConnections.count < 8 else {
            nwConn.cancel()
            return
        }
        let certBox = PeerCertBox()
        let remoteHost = Self.extractHostString(nwConn.endpoint)
        let transport: ContinuityTransportKind = (remoteHost == "127.0.0.1" || remoteHost == "::1") ? .usb : .wifi
        let lanOnlyStrict = lanOnlyStrictModeProvider?() ?? false
        if transport == .wifi {
            if lanOnlyStrict {
                guard let remoteHost, Validation.isPrivateLANIPv4(remoteHost) else {
                    nwConn.cancel()
                    return
                }
            } else {
                let isLocal = LocalPeer.isLocal(nwConn.endpoint, ownIPv6Prefixes: LocalPeer.ownIPv6Prefixes())
                let isDirectMeshPeer = remoteHost.map { Validation.isDirectContinuityPeerIPv4($0, lanOnlyStrict: false) } ?? false
                guard isLocal || isDirectMeshPeer else {
                    nwConn.cancel()
                    return
                }
            }
        }
        let wrapper = PeerConnection(nwConnection: nwConn, certBox: certBox, transport: transport,
                                     isOutbound: false, initiatePairing: false, userInitiated: false,
                                     localFingerprint: localFingerprint)
        wrapper.explicitHost = remoteHost
        pendingConnections[wrapper.id] = wrapper
        setupHandlers(for: wrapper)
        scheduleHandshakeWatchdog(for: wrapper, dialKey: nil)
        nwConn.start(queue: queue)
    }

    // MARK: Sending Typed Messages over RFC 6455 WebSocket

    func send<P: Codable>(type: DroidLinkProtocol.MessageType, payload: P) {
        queue.async { [self] in
            sendEnvelope(type: type, payload: payload, on: activeConnection)
        }
    }

    private func sendEnvelope<P: Codable>(type: DroidLinkProtocol.MessageType, payload: P, on conn: PeerConnection?) {
        guard let conn, conn.isOpen, conn.wsReady else { return }
        let env = DroidLinkEnvelope(type: type, deviceId: keychain.localDeviceId, payload: payload)
        guard let json = try? JSONEncoder().encode(env), json.count <= DroidLinkProtocol.maxControlFrameBytes else { return }
        sendWebSocketFrame(opcode: 0x01, payload: json, on: conn)
    }

    private func sendWebSocketFrame(opcode: UInt8, payload: Data, on conn: PeerConnection) {
        guard conn.isOpen else { return }
        let maskClient = conn.isOutbound // RFC 6455: client->server frames MUST be masked; server->client MUST NOT.
        var frame = Data()
        frame.reserveCapacity(14 + payload.count)
        frame.append(0x80 | (opcode & 0x0F))

        let maskBit: UInt8 = maskClient ? 0x80 : 0x00
        if payload.count <= 125 {
            frame.append(maskBit | UInt8(payload.count))
        } else if payload.count <= 65535 {
            frame.append(maskBit | 126)
            frame.append(UInt8((payload.count >> 8) & 0xFF))
            frame.append(UInt8(payload.count & 0xFF))
        } else {
            frame.append(maskBit | 127)
            let len = UInt64(payload.count)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((len >> shift) & 0xFF))
            }
        }

        if maskClient {
            let mask = [UInt8](Data.random(4))
            frame.append(contentsOf: mask)
            var masked = [UInt8](payload)
            for i in masked.indices {
                masked[i] ^= mask[i & 3]
            }
            frame.append(contentsOf: masked)
        } else {
            frame.append(payload)
        }

        conn.nwConnection.send(content: frame, completion: .contentProcessed { _ in })
    }

    // MARK: Connection Lifecycle, RFC 6455 Upgrade & Frame Loop

    private func setupHandlers(for conn: PeerConnection) {
        conn.nwConnection.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, let conn else { return }
            switch state {
            case .ready:
                conn.isOpen = true
                if conn.peerCertFingerprint == nil {
                    conn.peerCertFingerprint = Self.extractPeerFingerprintFromMetadata(conn.nwConnection) ?? conn.certBox.fingerprint
                }
                if conn.peerCertDER == nil {
                    conn.peerCertDER = Self.extractPeerCertificateDERFromMetadata(conn.nwConnection) ?? conn.certBox.certDER
                }
                if conn.explicitHost == nil, let ep = conn.nwConnection.currentPath?.remoteEndpoint {
                    conn.explicitHost = Self.extractHostString(ep)
                }
                if conn.isOutbound {
                    self.startClientWebSocketHandshake(on: conn)
                }
                self.readNextChunk(on: conn)
            case .failed(let err):
                if conn.isOutbound && conn.initiatePairing && !conn.wsReady {
                    let msg = "Could not connect to Android device (\(err.localizedDescription)). Make sure DroidLink is open on your phone and on the same Wi-Fi."
                    DispatchQueue.main.async { self.callbacks.onPairingFailed(msg) }
                }
                self.connectionClosed(conn)
            case .cancelled:
                self.connectionClosed(conn)
            default:
                break
            }
        }
    }

    private func startClientWebSocketHandshake(on conn: PeerConnection) {
        let wsKey = Data.random(16).base64EncodedString()
        let hostHeader = conn.explicitHost ?? "droidlink.local"
        let req = "GET / HTTP/1.1\r\n" +
                  "Host: \(hostHeader):\(DroidLinkProtocol.defaultControlPort)\r\n" +
                  "Upgrade: websocket\r\n" +
                  "Connection: Upgrade\r\n" +
                  "Sec-WebSocket-Key: \(wsKey)\r\n" +
                  "Sec-WebSocket-Version: 13\r\n\r\n"
        conn.nwConnection.send(content: Data(req.utf8), completion: .contentProcessed { _ in })
    }

    private func readNextChunk(on conn: PeerConnection) {
        guard conn.isOpen else { return }
        conn.nwConnection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak conn] data, _, isComplete, error in
            guard let self, let conn, conn.isOpen else { return }
            if error != nil {
                self.connectionClosed(conn)
                return
            }
            if let data, !data.isEmpty {
                conn.rxBuffer.append(data)
                if !self.processRxBuffer(on: conn) {
                    self.connectionClosed(conn)
                    return
                }
            }
            if isComplete {
                self.connectionClosed(conn)
                return
            }
            if conn.isOpen {
                self.readNextChunk(on: conn)
            }
        }
    }

    private func processRxBuffer(on conn: PeerConnection) -> Bool {
        if !conn.wsReady {
            guard let sepRange = conn.rxBuffer.range(of: Data("\r\n\r\n".utf8)) else {
                return conn.rxBuffer.count <= 8192
            }
            let headerData = conn.rxBuffer.subdata(in: conn.rxBuffer.startIndex..<sepRange.lowerBound)
            conn.rxBuffer.removeSubrange(conn.rxBuffer.startIndex..<sepRange.upperBound)
            guard let headerStr = String(data: headerData, encoding: .utf8) else { return false }

            if conn.isOutbound {
                let firstLine = headerStr.components(separatedBy: "\r\n").first ?? ""
                guard firstLine.hasPrefix("HTTP/1.1 101") else { return false }
                conn.wsReady = true
                if conn.initiatePairing {
                    sendPairRequest(on: conn)
                } else {
                    sendHello(on: conn, isAck: false)
                }
            } else {
                let lines = headerStr.components(separatedBy: "\r\n")
                guard let first = lines.first, first.hasPrefix("GET ") else { return false }
                var secKey: String?
                var hasUpgrade = false
                for line in lines.dropFirst() {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if k == "sec-websocket-key" { secKey = v }
                    if k == "upgrade", v.lowercased().contains("websocket") { hasUpgrade = true }
                }
                guard let key = secKey, !key.isEmpty, hasUpgrade else { return false }
                let magic = key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
                let accept = Data(Insecure.SHA1.hash(data: Data(magic.utf8))).base64EncodedString()
                let resp = "HTTP/1.1 101 Switching Protocols\r\n" +
                           "Upgrade: websocket\r\n" +
                           "Connection: Upgrade\r\n" +
                           "Sec-WebSocket-Accept: \(accept)\r\n\r\n"
                conn.wsReady = true
                conn.nwConnection.send(content: Data(resp.utf8), completion: .contentProcessed { _ in })
            }
        }

        // Parse RFC 6455 WebSocket frames
        while conn.isOpen, conn.rxBuffer.count >= 2 {
            let b0 = conn.rxBuffer[conn.rxBuffer.startIndex]
            let b1 = conn.rxBuffer[conn.rxBuffer.startIndex + 1]
            let fin = (b0 & 0x80) != 0
            let opcode = b0 & 0x0F
            let masked = (b1 & 0x80) != 0
            var payloadLen = Int(b1 & 0x7F)
            var headerSize = 2

            if payloadLen == 126 {
                guard conn.rxBuffer.count >= 4 else { return true }
                let hi = Int(conn.rxBuffer[conn.rxBuffer.startIndex + 2])
                let lo = Int(conn.rxBuffer[conn.rxBuffer.startIndex + 3])
                payloadLen = (hi << 8) | lo
                headerSize = 4
            } else if payloadLen == 127 {
                guard conn.rxBuffer.count >= 10 else { return true }
                var len64: UInt64 = 0
                for idx in 2..<10 {
                    len64 = (len64 << 8) | UInt64(conn.rxBuffer[conn.rxBuffer.startIndex + idx])
                }
                guard len64 <= UInt64(DroidLinkProtocol.maxControlFrameBytes) else { return false }
                payloadLen = Int(len64)
                headerSize = 10
            }

            guard payloadLen >= 0 && payloadLen <= DroidLinkProtocol.maxControlFrameBytes else { return false }
            let maskBytesCount = masked ? 4 : 0
            let totalFrameSize = headerSize + maskBytesCount + payloadLen
            guard conn.rxBuffer.count >= totalFrameSize else { return true }

            let base = conn.rxBuffer.startIndex
            var payload: Data
            if masked {
                let m0 = conn.rxBuffer[base + headerSize]
                let m1 = conn.rxBuffer[base + headerSize + 1]
                let m2 = conn.rxBuffer[base + headerSize + 2]
                let m3 = conn.rxBuffer[base + headerSize + 3]
                let mask = [m0, m1, m2, m3]
                let rawSlice = conn.rxBuffer.subdata(in: (base + headerSize + 4)..<(base + totalFrameSize))
                var bytes = [UInt8](rawSlice)
                for i in bytes.indices {
                    bytes[i] ^= mask[i & 3]
                }
                payload = Data(bytes)
            } else {
                payload = conn.rxBuffer.subdata(in: (base + headerSize)..<(base + totalFrameSize))
            }
            conn.rxBuffer.removeSubrange(base..<(base + totalFrameSize))

            switch opcode {
            case 0x01: // Text frame
                if fin {
                    handleMessage(payload, on: conn)
                } else {
                    conn.fragmentBuffer = payload
                    conn.assemblingText = true
                }
            case 0x00: // Continuation frame
                guard conn.assemblingText else { return false }
                guard conn.fragmentBuffer.count + payload.count <= DroidLinkProtocol.maxControlFrameBytes else { return false }
                conn.fragmentBuffer.append(payload)
                if fin {
                    conn.assemblingText = false
                    let complete = conn.fragmentBuffer
                    conn.fragmentBuffer.removeAll(keepingCapacity: false)
                    handleMessage(complete, on: conn)
                }
            case 0x08: // Close
                return false
            case 0x09: // Ping -> reply Pong
                sendWebSocketFrame(opcode: 0x0A, payload: payload.prefix(125), on: conn)
            case 0x0A: // Pong
                conn.lastSeenAt = Date()
            default:
                break
            }
        }
        return true
    }

    private func handleMessage(_ data: Data, on conn: PeerConnection) {
        guard let header = try? JSONDecoder().decode(DroidLinkEnvelopeHeader.self, from: data),
              (1...3).contains(header.v),
              !header.type.isEmpty,
              Validation.isSafeIdentifier(header.deviceId) else {
            conn.close()
            return
        }
        conn.lastSeenAt = Date()

        guard let actualPeerFp = (conn.peerCertFingerprint ?? Self.extractPeerFingerprintFromMetadata(conn.nwConnection) ?? conn.certBox.fingerprint)?.uppercased(),
              Validation.isValidSHA256Hex(actualPeerFp) else {
            NSLog("[DroidLink][Session] Closing connection: missing or invalid peer TLS certificate fingerprint")
            conn.close()
            return
        }
        conn.peerCertFingerprint = actualPeerFp
        if conn.peerCertDER == nil {
            conn.peerCertDER = Self.extractPeerCertificateDERFromMetadata(conn.nwConnection) ?? conn.certBox.certDER
        }

        // Consolidated Protocol V2/V3 control-plane handshake (`auth_hello` / `auth_ack`) alongside legacy v1 (`[FIX-2]`)
        if header.type == DroidLinkCore.MessageType.authHello.rawValue {
            handleV2AuthHello(data, actualPeerFp: actualPeerFp, on: conn)
            return
        }
        if header.type == DroidLinkCore.MessageType.authAck.rawValue {
            handleV2AuthAck(data, actualPeerFp: actualPeerFp, on: conn)
            return
        }

        let knownType = DroidLinkProtocol.MessageType(rawValue: header.type)
        switch knownType {
        case .hello:
            guard let env = try? JSONDecoder().decode(DroidLinkEnvelope<HelloPayload>.self, from: data),
                  env.payload.certFingerprint.uppercased() == actualPeerFp else {
                conn.close()
                return
            }
            guard let trusted = keychain.isTrusted(fingerprint: actualPeerFp) else {
                // Tell peer explicitly that our trust store was reset/unpaired so it can cleanly escalate to re-pairing!
                sendEnvelope(type: .helloUntrusted, payload: EmptyPayload(), on: conn)
                queue.asyncAfter(deadline: .now() + 0.25) { [weak conn] in conn?.close() }
                return
            }
            var updated = trusted
            updated.deviceId = env.deviceId
            updated.name = QuickShareInbound.cleanLabel(env.payload.deviceName, fallback: trusted.name)
            updated.model = QuickShareInbound.cleanLabel(env.payload.model, fallback: trusted.model)
            updated.controlPort = env.payload.controlPort
            updated.transferPort = env.payload.transferPort
            updated.lastSeenAt = Date()
            if let certDER = conn.peerCertDER {
                updated.certDERBase64 = certDER.base64EncodedString()
            }
            if conn.transport != .usb, let ip = conn.explicitHost, ip != "127.0.0.1",
               Validation.isDirectContinuityPeerIPv4(ip, lanOnlyStrict: lanOnlyStrictModeProvider?() ?? false) {
                updated.lastKnownIP = ip
            }
            let localCaps = Array(Set(DroidLinkProtocol.Capability.defaultMacCapabilities + DroidLinkCapabilities.defaultFullV3))
            let negotiated = ProtocolNegotiator.negotiate(
                localVersion: DroidLinkPorts.protocolMaxVersion,
                localCapabilities: localCaps,
                remoteVersion: env.payload.protocolVersion,
                remoteCapabilities: env.payload.capabilities
            )
            conn.negotiatedCapabilities = negotiated
            self.negotiatedCapabilities = negotiated
            DispatchQueue.main.async { self.callbacks.onCapabilitiesNegotiated(negotiated) }
            keychain.saveTrustedDevice(updated)
            promoteToActive(conn, device: updated)
            sendHello(on: conn, isAck: true)

        case .helloUntrusted:
            // Peer wiped its trust store or reinstalled: if user initiated this connection, automatically escalate to PAIR_REQUEST!
            let host = conn.explicitHost
            let port = conn.dialPort
            let shouldEscalate = conn.userInitiated
            conn.close()
            if shouldEscalate, let host,
               Validation.isDirectContinuityPeerIPv4(host, lanOnlyStrict: lanOnlyStrictModeProvider?() ?? false) {
                dialingHosts.remove("\(host):\(port)")
                dial(host: host, port: port, transport: .wifi, initiatePairing: true, userInitiated: true)
            } else {
                let reason = "Trust Reset — Re-pair required (Android does not recognize this Mac)"
                DispatchQueue.main.async {
                    self.callbacks.onPairingFailed(reason)
                    self.callbacks.onTrustResetRequired(reason)
                }
            }

        case .helloAck:
            guard let env = try? JSONDecoder().decode(DroidLinkEnvelope<HelloPayload>.self, from: data),
                  env.payload.certFingerprint.uppercased() == actualPeerFp,
                  let trusted = keychain.isTrusted(fingerprint: actualPeerFp) else {
                conn.close()
                return
            }
            var updated = trusted
            updated.name = QuickShareInbound.cleanLabel(env.payload.deviceName, fallback: trusted.name)
            updated.model = QuickShareInbound.cleanLabel(env.payload.model, fallback: trusted.model)
            updated.controlPort = env.payload.controlPort
            updated.transferPort = env.payload.transferPort
            updated.lastSeenAt = Date()
            if let certDER = conn.peerCertDER {
                updated.certDERBase64 = certDER.base64EncodedString()
            }
            if conn.transport == .wifi, let ip = conn.explicitHost, ip != "127.0.0.1",
               Validation.isDirectContinuityPeerIPv4(ip, lanOnlyStrict: lanOnlyStrictModeProvider?() ?? false) {
                updated.lastKnownIP = ip
            }
            let localCaps = Array(Set(DroidLinkProtocol.Capability.defaultMacCapabilities + DroidLinkCapabilities.defaultFullV3))
            let negotiated = ProtocolNegotiator.negotiate(
                localVersion: DroidLinkPorts.protocolMaxVersion,
                localCapabilities: localCaps,
                remoteVersion: env.payload.protocolVersion,
                remoteCapabilities: env.payload.capabilities
            )
            conn.negotiatedCapabilities = negotiated
            self.negotiatedCapabilities = negotiated
            DispatchQueue.main.async { self.callbacks.onCapabilitiesNegotiated(negotiated) }
            keychain.saveTrustedDevice(updated)
            promoteToActive(conn, device: updated)

        case .pairRequest:
            if let env = try? JSONDecoder().decode(DroidLinkEnvelope<V1PairRequestPayload>.self, from: data),
               env.payload.certFingerprint.uppercased() == actualPeerFp {
                handlePairRequest(env, actualPeerFp: actualPeerFp, on: conn)
            } else if let rawV2 = try? ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: data),
                      let v2Req = try? ProtocolCodec.decodePayload(rawV2.payload, as: PairRequestPayload.self),
                      DroidLinkCrypto.normalizeFingerprint(v2Req.certFingerprint) == actualPeerFp {
                handleV2PairRequest(deviceId: rawV2.deviceId, payload: v2Req, actualPeerFp: actualPeerFp, on: conn)
            } else {
                conn.close()
            }

        case .pairResponse:
            if let env = try? JSONDecoder().decode(DroidLinkEnvelope<V1PairResponsePayload>.self, from: data),
               env.payload.certFingerprint.uppercased() == actualPeerFp {
                if env.payload.accepted {
                    let trusted = TrustedAndroidDevice(
                        deviceId: env.deviceId,
                        name: QuickShareInbound.cleanLabel(env.payload.deviceName, fallback: "Android Phone"),
                        model: QuickShareInbound.cleanLabel(env.payload.model, fallback: "Android"),
                        certFingerprint: actualPeerFp,
                        lastKnownIP: conn.transport == .wifi ? conn.explicitHost : nil,
                        controlPort: Int(DroidLinkProtocol.defaultControlPort),
                        transferPort: env.payload.transferPort,
                        pairedAt: Date(),
                        lastSeenAt: Date(),
                        certDERBase64: conn.peerCertDER?.base64EncodedString()
                    )
                    keychain.saveTrustedDevice(trusted)
                    promoteToActive(conn, device: trusted)
                } else {
                    let reason = env.payload.reason ?? "Android declined pairing"
                    DispatchQueue.main.async { self.callbacks.onPairingFailed(reason) }
                    conn.close()
                }
            } else if let rawV2 = try? ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: data),
                      let v2Resp = try? ProtocolCodec.decodePayload(rawV2.payload, as: PairResponsePayload.self),
                      DroidLinkCrypto.normalizeFingerprint(v2Resp.certFingerprint) == actualPeerFp {
                if v2Resp.accepted {
                    let trusted = TrustedAndroidDevice(
                        deviceId: v2Resp.deviceId.isEmpty ? rawV2.deviceId : v2Resp.deviceId,
                        name: QuickShareInbound.cleanLabel(v2Resp.deviceName, fallback: "Android Phone"),
                        model: QuickShareInbound.cleanLabel(v2Resp.deviceModel, fallback: "Android"),
                        certFingerprint: actualPeerFp,
                        lastKnownIP: conn.transport == .wifi ? conn.explicitHost : nil,
                        controlPort: v2Resp.wsPort,
                        transferPort: v2Resp.filePort,
                        pairedAt: Date(),
                        lastSeenAt: Date(),
                        certDERBase64: conn.peerCertDER?.base64EncodedString() ?? DroidLinkKeychain.derBase64(fromPEM: v2Resp.certPem)
                    )
                    keychain.saveTrustedDevice(trusted)
                    promoteToActive(conn, device: trusted)
                } else {
                    let reason = v2Resp.reason ?? "Android declined pairing"
                    DispatchQueue.main.async { self.callbacks.onPairingFailed(reason) }
                    conn.close()
                }
            } else {
                conn.close()
            }

        default:
            guard conn === activeConnection, conn.trustedDevice != nil else {
                conn.close()
                return
            }
            if let knownType {
                handleAuthenticatedMessage(knownType, raw: data, on: conn)
            } else {
                DispatchQueue.main.async { self.callbacks.onV2Envelope(data) }
            }
        }
    }

    private func handleV2AuthHello(_ data: Data, actualPeerFp: String, on conn: PeerConnection) {
        guard let rawV2 = try? ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: data),
              let hello = try? ProtocolCodec.decodePayload(rawV2.payload, as: AuthHelloPayload.self),
              DroidLinkCrypto.normalizeFingerprint(hello.certFingerprint) == actualPeerFp else {
            conn.close()
            return
        }
        guard let trusted = keychain.isTrusted(fingerprint: actualPeerFp) else {
            let rejectAck = AuthAckPayload(
                protocolVersion: DroidLinkPorts.protocolVersion,
                minProtocolVersion: 1,
                maxProtocolVersion: DroidLinkPorts.protocolMaxVersion,
                authenticated: false,
                deviceId: keychain.localDeviceId,
                deviceName: QuickShareReceiver.macName(),
                platform: DroidLinkPlatform.macos.rawValue,
                reason: "Device not paired or trust revoked",
                requiresRepair: true,
                negotiatedCapabilities: []
            )
            if let encoded = try? ProtocolCodec.encode(type: .authAck, deviceId: keychain.localDeviceId, targetDeviceId: rawV2.deviceId, payload: rejectAck) {
                sendWebSocketFrame(opcode: 0x01, payload: encoded, on: conn)
            }
            queue.asyncAfter(deadline: .now() + 0.25) { [weak conn] in conn?.close() }
            return
        }

        var updated = trusted
        updated.deviceId = hello.deviceId.isEmpty ? rawV2.deviceId : hello.deviceId
        updated.name = QuickShareInbound.cleanLabel(hello.deviceName, fallback: trusted.name)
        updated.model = QuickShareInbound.cleanLabel(hello.deviceModel, fallback: trusted.model)
        updated.lastSeenAt = Date()
        if let certDER = conn.peerCertDER {
            updated.certDERBase64 = certDER.base64EncodedString()
        }
        if conn.transport != .usb, let ip = conn.explicitHost, ip != "127.0.0.1",
           Validation.isDirectContinuityPeerIPv4(ip, lanOnlyStrict: lanOnlyStrictModeProvider?() ?? false) {
            updated.lastKnownIP = ip
        }

        let localCaps = Array(Set(DroidLinkProtocol.Capability.defaultMacCapabilities + DroidLinkCapabilities.defaultFullV3))
        let remoteMaxVer = max(hello.protocolVersion, hello.maxProtocolVersion ?? hello.protocolVersion)
        let negotiated = ProtocolNegotiator.negotiate(
            localVersion: DroidLinkPorts.protocolMaxVersion,
            localCapabilities: localCaps,
            remoteVersion: remoteMaxVer,
            remoteCapabilities: hello.capabilities
        )
        conn.negotiatedCapabilities = negotiated
        self.negotiatedCapabilities = negotiated
        DispatchQueue.main.async { self.callbacks.onCapabilitiesNegotiated(negotiated) }
        keychain.saveTrustedDevice(updated)
        promoteToActive(conn, device: updated)

        let ack = AuthAckPayload(
            protocolVersion: negotiated.protocolVersion,
            minProtocolVersion: 1,
            maxProtocolVersion: DroidLinkPorts.protocolMaxVersion,
            authenticated: true,
            deviceId: keychain.localDeviceId,
            deviceName: QuickShareReceiver.macName(),
            platform: DroidLinkPlatform.macos.rawValue,
            requiresRepair: false,
            negotiatedCapabilities: Array(negotiated.capabilities).sorted()
        )
        if let encoded = try? ProtocolCodec.encode(type: .authAck, deviceId: keychain.localDeviceId, targetDeviceId: updated.deviceId, payload: ack) {
            sendWebSocketFrame(opcode: 0x01, payload: encoded, on: conn)
        }
    }

    private func handleV2AuthAck(_ data: Data, actualPeerFp: String, on conn: PeerConnection) {
        guard let rawV2 = try? ProtocolCodec.decoder.decode(RawWireEnvelope.self, from: data),
              let ack = try? ProtocolCodec.decodePayload(rawV2.payload, as: AuthAckPayload.self) else {
            conn.close()
            return
        }
        guard ack.authenticated, let trusted = keychain.isTrusted(fingerprint: actualPeerFp) else {
            if ack.requiresRepair {
                let reason = ack.reason ?? "Trust Reset — Re-pair required"
                DispatchQueue.main.async {
                    self.callbacks.onPairingFailed(reason)
                    self.callbacks.onTrustResetRequired(reason)
                }
            }
            conn.close()
            return
        }
        var updated = trusted
        updated.name = QuickShareInbound.cleanLabel(ack.deviceName, fallback: trusted.name)
        updated.lastSeenAt = Date()
        if let certDER = conn.peerCertDER {
            updated.certDERBase64 = certDER.base64EncodedString()
        }
        if conn.transport != .usb, let ip = conn.explicitHost, ip != "127.0.0.1",
           Validation.isDirectContinuityPeerIPv4(ip, lanOnlyStrict: lanOnlyStrictModeProvider?() ?? false) {
            updated.lastKnownIP = ip
        }
        let localCaps = Array(Set(DroidLinkProtocol.Capability.defaultMacCapabilities + DroidLinkCapabilities.defaultFullV3))
        let remoteMaxVer = max(ack.protocolVersion, ack.maxProtocolVersion ?? ack.protocolVersion)
        let negotiated = ProtocolNegotiator.negotiate(
            localVersion: DroidLinkPorts.protocolMaxVersion,
            localCapabilities: localCaps,
            remoteVersion: remoteMaxVer,
            remoteCapabilities: ack.negotiatedCapabilities
        )
        conn.negotiatedCapabilities = negotiated
        self.negotiatedCapabilities = negotiated
        DispatchQueue.main.async { self.callbacks.onCapabilitiesNegotiated(negotiated) }
        keychain.saveTrustedDevice(updated)
        promoteToActive(conn, device: updated)
    }

    private func handleV2PairRequest(deviceId: String, payload: PairRequestPayload, actualPeerFp: String, on conn: PeerConnection) {
        let tokenMatches = !payload.pairingToken.isEmpty &&
            (payload.pairingToken == activeQRToken || payload.pairingToken == activePairingPIN)
        let expectedQRProof = DroidLinkProtocol.qrPairingProof(
            token: activeQRToken,
            clientFingerprint: actualPeerFp,
            serverFingerprint: conn.localFingerprint
        )
        let expectedPINProof = DroidLinkProtocol.qrPairingProof(
            token: activePairingPIN,
            clientFingerprint: actualPeerFp,
            serverFingerprint: conn.localFingerprint
        )
        let proofMatches = payload.pairingToken.uppercased() == expectedQRProof || payload.pairingToken.uppercased() == expectedPINProof

        let completeDecision: (Bool) -> Void = { [weak self, weak conn] accepted in
            guard let self, let conn, conn.isOpen else { return }
            let resp = PairResponsePayload(
                accepted: accepted,
                deviceId: self.keychain.localDeviceId,
                deviceName: QuickShareReceiver.macName(),
                deviceModel: MacNetwork.computerModel(),
                platform: DroidLinkPlatform.macos.rawValue,
                certFingerprint: conn.localFingerprint,
                certPem: "",
                wsPort: Int(self.listeningPort),
                filePort: self.transferPort,
                reason: accepted ? nil : "Declined on Mac"
            )
            if let encoded = try? ProtocolCodec.encode(type: .pairResponse, deviceId: self.keychain.localDeviceId, targetDeviceId: deviceId, payload: resp) {
                self.sendWebSocketFrame(opcode: 0x01, payload: encoded, on: conn)
            }
            if accepted {
                self.activeQRToken = PairingQRCode.randomString(16, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")
                self.activePairingPIN = PairingQRCode.randomString(6, from: "0123456789")
                let trusted = TrustedAndroidDevice(
                    deviceId: payload.deviceId.isEmpty ? deviceId : payload.deviceId,
                    name: QuickShareInbound.cleanLabel(payload.deviceName, fallback: "Android Phone"),
                    model: QuickShareInbound.cleanLabel(payload.deviceModel, fallback: "Android"),
                    certFingerprint: actualPeerFp,
                    lastKnownIP: conn.transport == .wifi ? conn.explicitHost : nil,
                    controlPort: payload.wsPort,
                    transferPort: payload.filePort,
                    pairedAt: Date(),
                    lastSeenAt: Date(),
                    certDERBase64: conn.peerCertDER?.base64EncodedString() ?? DroidLinkKeychain.derBase64(fromPEM: payload.certPem)
                )
                self.keychain.saveTrustedDevice(trusted)
                self.promoteToActive(conn, device: trusted)
            } else {
                conn.close()
            }
        }

        if tokenMatches || proofMatches || keychain.isTrusted(fingerprint: actualPeerFp) != nil {
            completeDecision(true)
            return
        }

        let reqId = UUID()
        let sas = DroidLinkProtocol.sasCode(fingerprintA: actualPeerFp, fingerprintB: conn.localFingerprint)
        let prompt = PendingPairingRequest(
            id: reqId,
            deviceId: payload.deviceId.isEmpty ? deviceId : payload.deviceId,
            deviceName: QuickShareInbound.cleanLabel(payload.deviceName, fallback: "Android Phone"),
            model: QuickShareInbound.cleanLabel(payload.deviceModel, fallback: "Android"),
            certFingerprint: actualPeerFp,
            sasCode: sas
        )
        conn.awaitingUserPairingPrompt = true
        pendingPairingAnswers[reqId] = completeDecision
        DispatchQueue.main.async { self.callbacks.onPairingPrompt(prompt) }
    }

    private func handlePairRequest(_ env: DroidLinkEnvelope<V1PairRequestPayload>, actualPeerFp: String, on conn: PeerConnection) {
        let expectedQRProof = DroidLinkProtocol.qrPairingProof(
            token: activeQRToken,
            clientFingerprint: actualPeerFp,
            serverFingerprint: conn.localFingerprint
        )
        let expectedPINProof = DroidLinkProtocol.qrPairingProof(
            token: activePairingPIN,
            clientFingerprint: actualPeerFp,
            serverFingerprint: conn.localFingerprint
        )

        let completeDecision: (Bool) -> Void = { [weak self, weak conn] accepted in
            guard let self, let conn, conn.isOpen else { return }
            let resp = V1PairResponsePayload(
                accepted: accepted,
                deviceName: QuickShareReceiver.macName(),
                model: MacNetwork.computerModel(),
                certFingerprint: conn.localFingerprint,
                reason: accepted ? nil : "Declined on Mac",
                transferPort: self.transferPort
            )
            self.sendEnvelope(type: .pairResponse, payload: resp, on: conn)
            if accepted {
                self.activeQRToken = PairingQRCode.randomString(16, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")
                self.activePairingPIN = PairingQRCode.randomString(6, from: "0123456789")
                let trusted = TrustedAndroidDevice(
                    deviceId: env.deviceId,
                    name: QuickShareInbound.cleanLabel(env.payload.deviceName, fallback: "Android Phone"),
                    model: QuickShareInbound.cleanLabel(env.payload.model, fallback: "Android"),
                    certFingerprint: actualPeerFp,
                    lastKnownIP: conn.transport == .wifi ? conn.explicitHost : nil,
                    controlPort: Int(DroidLinkProtocol.defaultControlPort),
                    transferPort: env.payload.transferPort,
                    pairedAt: Date(),
                    lastSeenAt: Date(),
                    certDERBase64: conn.peerCertDER?.base64EncodedString()
                )
                self.keychain.saveTrustedDevice(trusted)
                self.promoteToActive(conn, device: trusted)
            } else {
                conn.close()
            }
        }

        // Auto-trust if QR token proof, 6-digit PIN proof, or already-pinned X.509 certificate matches!
        if let proof = env.payload.qrProof?.uppercased(),
           (proof == expectedQRProof || proof == expectedPINProof) {
            completeDecision(true)
            return
        }
        if keychain.isTrusted(fingerprint: actualPeerFp) != nil {
            completeDecision(true)
            return
        }

        let reqId = UUID()
        let sas = DroidLinkProtocol.sasCode(fingerprintA: actualPeerFp, fingerprintB: conn.localFingerprint)
        let prompt = PendingPairingRequest(
            id: reqId,
            deviceId: env.deviceId,
            deviceName: QuickShareInbound.cleanLabel(env.payload.deviceName, fallback: "Android Phone"),
            model: QuickShareInbound.cleanLabel(env.payload.model, fallback: "Android"),
            certFingerprint: actualPeerFp,
            sasCode: sas
        )
        conn.awaitingUserPairingPrompt = true
        pendingPairingAnswers[reqId] = completeDecision
        DispatchQueue.main.async { self.callbacks.onPairingPrompt(prompt) }
    }

    /// Test-accessible entry point for routing an authenticated wire message through V1/V2 callbacks.
    func dispatchAuthenticatedMessageForTesting(_ type: DroidLinkProtocol.MessageType, raw: Data) {
        routeAuthenticatedMessage(type, raw: raw, on: nil)
    }

    private func handleAuthenticatedMessage(_ type: DroidLinkProtocol.MessageType, raw: Data, on conn: PeerConnection) {
        routeAuthenticatedMessage(type, raw: raw, on: conn)
    }

    private func routeAuthenticatedMessage(_ type: DroidLinkProtocol.MessageType, raw: Data, on conn: PeerConnection?) {
        let decoder = JSONDecoder()
        switch type {
        case .ping:
            if let env = try? decoder.decode(DroidLinkEnvelope<PingPongPayload>.self, from: raw) {
                if let conn {
                    sendEnvelope(type: .pong, payload: env.payload, on: conn)
                }
            }
        case .pong:
            if let env = try? decoder.decode(DroidLinkEnvelope<PingPongPayload>.self, from: raw) {
                let rtt = max(1, Int(Int64(Date().timeIntervalSince1970 * 1000) - env.payload.sentAtMs))
                DispatchQueue.main.async { self.callbacks.onLatencyMs(rtt) }
            }
        case .pairRevoke:
            // Always forward raw pair_revoke to V2 PrivacyShield / trustStore / auditLog BEFORE revoking & closing.
            DispatchQueue.main.async { self.callbacks.onV2Envelope(raw) }
            if let devId = conn?.trustedDevice?.deviceId {
                keychain.revokeTrustedDevice(deviceId: devId)
            }
            DispatchQueue.main.async {
                self.callbacks.onTrustResetRequired("Trust Reset — Re-pair required (unpaired by Android)")
            }
            conn?.close()
        case .batteryStatus:
            if let env = try? decoder.decode(DroidLinkEnvelope<V1BatteryStatusPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onBattery(env.payload) }
            }
            DispatchQueue.main.async { self.callbacks.onV2Envelope(raw) }
        case .clipboardUpdate:
            do {
                let env = try decoder.decode(DroidLinkEnvelope<ClipboardUpdatePayload>.self, from: raw)
                DispatchQueue.main.async { self.callbacks.onClipboard(env.payload) }
            } catch {
                NSLog("[DroidLink][Session] Failed to decode clipboard_update frame: %@", "\(error)")
            }
            DispatchQueue.main.async { self.callbacks.onV2Envelope(raw) }
        case .notificationPost:
            if let env = try? decoder.decode(DroidLinkEnvelope<V1NotificationPostPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onNotificationPost(env.payload) }
            }
            DispatchQueue.main.async { self.callbacks.onV2Envelope(raw) }
        case .notificationDismiss:
            if let env = try? decoder.decode(DroidLinkEnvelope<V1NotificationDismissPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onNotificationDismiss(env.payload.notifKey) }
            }
            DispatchQueue.main.async { self.callbacks.onV2Envelope(raw) }
        case .callEvent:
            if let env = try? decoder.decode(DroidLinkEnvelope<CallEventPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onCallEvent(env.payload) }
            } else {
                NSLog("[DroidLink][Session] Failed to decode call_event frame")
            }
        case .smsEvent:
            if let env = try? decoder.decode(DroidLinkEnvelope<SmsEventPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onSmsEvent(env.payload) }
            } else {
                NSLog("[DroidLink][Session] Failed to decode sms_event frame")
            }
        case .transferOffer:
            if let env = try? decoder.decode(DroidLinkEnvelope<TransferOfferPayload>.self, from: raw) {
                let host = conn?.transport == .usb ? "127.0.0.1" : (conn?.explicitHost ?? "")
                DispatchQueue.main.async { self.callbacks.onTransferOffer(env.payload, host) }
            } else {
                NSLog("[DroidLink][Session] Failed to decode transfer_offer frame")
            }
        case .transferAccept, .transferReject:
            if let env = try? decoder.decode(DroidLinkEnvelope<TransferDecisionPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onTransferDecision(env.payload) }
            }
        case .transferCancel:
            if let env = try? decoder.decode(DroidLinkEnvelope<TransferCancelPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onTransferCancel(env.payload) }
            }
        case .transferProgress:
            if let env = try? decoder.decode(DroidLinkEnvelope<TransferProgressPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onTransferProgress(env.payload) }
            }
        case .transferComplete:
            if let env = try? decoder.decode(DroidLinkEnvelope<TransferCompletePayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onTransferComplete(env.payload) }
            }
        case .urlShare:
            if let env = try? decoder.decode(DroidLinkEnvelope<UrlSharePayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onUrlShare(env.payload) }
            }
        case .textShare:
            if let env = try? decoder.decode(DroidLinkEnvelope<TextSharePayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onTextShare(env.payload) }
            }
        default:
            DispatchQueue.main.async { self.callbacks.onV2Envelope(raw) }
        }
    }

    private func promoteToActive(_ conn: PeerConnection, device: TrustedAndroidDevice) {
        pendingConnections.removeValue(forKey: conn.id)
        conn.trustedDevice = device

        if let existing = activeConnection, existing !== conn, existing.isOpen {
            if existing.transport == .usb && conn.transport == .wifi {
                conn.close()
                return
            }
            // Deterministic tie-breaker when Mac and Android dial each other simultaneously on the same transport:
            // keep the socket whose initiator has the lexicographically smaller deviceId so both sides pick the same socket.
            if existing.transport == conn.transport, !conn.initiatePairing, !conn.userInitiated {
                let existingInitiator = existing.isOutbound ? keychain.localDeviceId : (existing.trustedDevice?.deviceId ?? device.deviceId)
                let incomingInitiator = conn.isOutbound ? keychain.localDeviceId : device.deviceId
                if existingInitiator <= incomingInitiator {
                    conn.close()
                    return
                }
            }
            existing.close()
        }
        activeConnection = conn
        startHeartbeatIfConnected()
        let peerHost = conn.transport == .usb ? "127.0.0.1" : (conn.explicitHost ?? device.lastKnownIP ?? "")
        DispatchQueue.main.async {
            self.callbacks.onPhaseChanged(.connected)
            self.callbacks.onConnected(device, conn.transport, peerHost)
        }
    }

    private func connectionClosed(_ conn: PeerConnection) {
        conn.isOpen = false
        conn.wsReady = false
        pendingConnections.removeValue(forKey: conn.id)
        if activeConnection === conn {
            activeConnection = nil
            stopHeartbeat()
            negotiatedCapabilities = .v1Fallback
            DispatchQueue.main.async {
                self.callbacks.onPhaseChanged(.disconnected)
                self.callbacks.onDisconnected()
            }
        }
    }

    @discardableResult
    func sendRawData(_ jsonData: Data) -> Bool {
        switch sendRawDataChecked(jsonData) {
        case .success:
            return true
        case .failure:
            return false
        }
    }

    func sendRawDataChecked(_ jsonData: Data) -> Result<Void, Error> {
        queue.sync {
            guard jsonData.count <= DroidLinkProtocol.maxControlFrameBytes else {
                let msg = "Control frame exceeds maxControlFrameBytes (\(jsonData.count) > \(DroidLinkProtocol.maxControlFrameBytes))"
                NSLog("[DroidLink][Transport] Dropped frame: %@", msg)
                return .failure(NSError(
                    domain: "DroidLink.Transport",
                    code: 413,
                    userInfo: [NSLocalizedDescriptionKey: msg]
                ))
            }
            guard let conn = activeConnection, conn.isOpen else {
                let msg = "No active Android Continuity connection"
                NSLog("[DroidLink][Transport] Dropped frame (%d bytes): %@", jsonData.count, msg)
                return .failure(NSError(
                    domain: "DroidLink.Transport",
                    code: 503,
                    userInfo: [NSLocalizedDescriptionKey: msg]
                ))
            }
            guard conn.wsReady else {
                let msg = "Control-plane WebSocket handshake is not ready"
                NSLog("[DroidLink][Transport] Dropped frame (%d bytes): %@", jsonData.count, msg)
                return .failure(NSError(
                    domain: "DroidLink.Transport",
                    code: 504,
                    userInfo: [NSLocalizedDescriptionKey: msg]
                ))
            }
            sendWebSocketFrame(opcode: 0x01, payload: jsonData, on: conn)
            return .success(())
        }
    }

    private func sendHello(on conn: PeerConnection, isAck: Bool) {
        let localCaps = Array(Set(DroidLinkProtocol.Capability.defaultMacCapabilities + DroidLinkCapabilities.defaultFullV3))
        let payload = HelloPayload(
            deviceName: QuickShareReceiver.macName(),
            platform: "macos",
            model: MacNetwork.computerModel(),
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            controlPort: Int(listeningPort),
            transferPort: transferPort,
            certFingerprint: conn.localFingerprint,
            capabilities: localCaps,
            protocolVersion: DroidLinkPorts.protocolMaxVersion
        )
        sendEnvelope(type: isAck ? .helloAck : .hello, payload: payload, on: conn)
    }

    private func sendPairRequest(on conn: PeerConnection) {
        let payload = V1PairRequestPayload(
            deviceName: QuickShareReceiver.macName(),
            model: MacNetwork.computerModel(),
            platform: "macos",
            certFingerprint: conn.localFingerprint,
            qrProof: nil,
            transferPort: transferPort
        )
        sendEnvelope(type: .pairRequest, payload: payload, on: conn)
    }

    private func updateBonjourTXT() {
        guard let listener, let identity = try? keychain.ensureIdentity() else { return }
        let shortFp = String(identity.fingerprint.prefix(16))
        let macName = QuickShareReceiver.macName()
        let lanIP = MacNetwork.localLANIPv4Addresses().first ?? ""
        var dict: [String: String] = [
            "v": String(DroidLinkProtocol.version),
            "id": keychain.localDeviceId,
            "name": macName,
            "plat": "macos",
            "model": MacNetwork.computerModel(),
            "ws": String(listeningPort),
            "xfer": String(transferPort),
            "fp": shortFp,
        ]
        if !lanIP.isEmpty { dict["ip"] = lanIP }
        listener.service = NWListener.Service(
            name: "DroidLink-\(macName)",
            type: DroidLinkProtocol.bonjourServiceType,
            domain: nil,
            txtRecord: NWTXTRecord(dict)
        )
    }

    private func startHeartbeatIfConnected() {
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        guard activeConnection?.isOpen == true else { return }
        let interval = heartbeatIntervalSeconds
        let leewayMs = max(500, Int(interval * 250))
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(leewayMs))
        timer.setEventHandler { [weak self] in
            guard let self, let active = self.activeConnection, active.isOpen else {
                self?.stopHeartbeat()
                return
            }
            let staleTimeout = max(25.0, self.heartbeatIntervalSeconds * 3.1)
            if Date().timeIntervalSince(active.lastSeenAt) > staleTimeout {
                active.close()
                return
            }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            self.sendEnvelope(type: .ping, payload: PingPongPayload(sentAtMs: nowMs), on: active)
        }
        timer.resume()
        heartbeatTimer = timer
    }

    private func stopHeartbeat() {
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
    }

    // MARK: TLS Stream Configuration

    static func makeTLSParameters(secIdentity: sec_identity_t, peerCertBox: PeerCertBox?, isServer: Bool) -> NWProtocolTLS.Options {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        if isServer {
            sec_protocol_options_set_peer_authentication_required(tls.securityProtocolOptions, true)
        }
        let verifyQueue = DispatchQueue(label: "com.droidlink.tls-verify")
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, secTrust, complete in
            let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
            if let chain = SecTrustCopyCertificateChain(trust),
               CFArrayGetCount(chain) > 0,
               let rawPtr = CFArrayGetValueAtIndex(chain, 0) {
                let leaf = Unmanaged<SecCertificate>.fromOpaque(rawPtr).takeUnretainedValue()
                let der = SecCertificateCopyData(leaf) as Data
                peerCertBox?.certDER = der
                peerCertBox?.fingerprint = DroidLinkKeychain.sha256Fingerprint(ofDER: der)
                complete(true)
            } else {
                complete(false)
            }
        }, verifyQueue)
        return tls
    }

    private static func makeRawTLSStreamParameters(secIdentity: sec_identity_t, peerCertBox: PeerCertBox?, isServer: Bool) -> NWParameters {
        let tls = makeTLSParameters(secIdentity: secIdentity, peerCertBox: peerCertBox, isServer: isServer)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        let params = NWParameters(tls: tls, tcp: tcp)
        params.includePeerToPeer = true
        params.allowLocalEndpointReuse = true
        return params
    }

    static func extractPeerCertificateDERFromMetadata(_ conn: NWConnection) -> Data? {
        guard let meta = conn.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        var derData: Data?
        _ = sec_protocol_metadata_access_peer_certificate_chain(meta.securityProtocolMetadata) { secCert in
            if derData == nil {
                let cert = sec_certificate_copy_ref(secCert).takeRetainedValue()
                derData = SecCertificateCopyData(cert) as Data
            }
        }
        return derData
    }

    static func extractPeerFingerprintFromMetadata(_ conn: NWConnection) -> String? {
        guard let der = extractPeerCertificateDERFromMetadata(conn) else { return nil }
        return DroidLinkKeychain.sha256Fingerprint(ofDER: der)
    }

    static func extractHostString(_ endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let v4):
            let b = [UInt8](v4.rawValue)
            return b.count == 4 ? "\(b[0]).\(b[1]).\(b[2]).\(b[3])" : nil
        case .name(let n, _):
            return Validation.isDirectContinuityPeerIPv4(n, lanOnlyStrict: false) ? n : nil
        default:
            return nil
        }
    }
}

final class PeerCertBox: @unchecked Sendable {
    private let lock = NSLock()
    private var fingerprintValue: String?
    private var certDERValue: Data?
    var fingerprint: String? {
        get { lock.lock(); defer { lock.unlock() }; return fingerprintValue }
        set { lock.lock(); fingerprintValue = newValue; lock.unlock() }
    }
    var certDER: Data? {
        get { lock.lock(); defer { lock.unlock() }; return certDERValue }
        set { lock.lock(); certDERValue = newValue; lock.unlock() }
    }
}

private final class PeerConnection {
    let id = UUID()
    let nwConnection: NWConnection
    let certBox: PeerCertBox
    let transport: ContinuityTransportKind
    let isOutbound: Bool
    let initiatePairing: Bool
    let userInitiated: Bool
    let localFingerprint: String

    var explicitHost: String?
    var dialPort: Int = Int(DroidLinkProtocol.defaultControlPort)
    var peerCertFingerprint: String?
    var peerCertDER: Data?
    var trustedDevice: TrustedAndroidDevice?
    var negotiatedCapabilities: NegotiatedSessionCapabilities = .v1Fallback
    var awaitingUserPairingPrompt = false
    var isOpen = false
    var wsReady = false
    var rxBuffer = Data()
    var fragmentBuffer = Data()
    var assemblingText = false
    var lastSeenAt = Date()

    init(nwConnection: NWConnection, certBox: PeerCertBox, transport: ContinuityTransportKind,
         isOutbound: Bool, initiatePairing: Bool, userInitiated: Bool, localFingerprint: String) {
        self.nwConnection = nwConnection
        self.certBox = certBox
        self.transport = transport
        self.isOutbound = isOutbound
        self.initiatePairing = initiatePairing
        self.userInitiated = userInitiated
        self.localFingerprint = localFingerprint
    }

    func close() {
        isOpen = false
        wsReady = false
        nwConnection.cancel()
    }
}
