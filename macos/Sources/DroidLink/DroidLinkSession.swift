import CryptoKit
import Foundation
import Network
import Security

/// Pending pairing prompt displayed in macOS UI when an un-paired Android device initiates pairing without a QR token.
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
    case usb = "USB Tunnel"
    case wifi = "Wi-Fi TLS"
}

/// Manages the encrypted TLS 1.2/1.3 WebSocket control plane (`NWListener` + `NWConnection`),
/// Bonjour service advertisement (`_droidlink._tcp`), mutual X.509 certificate pinning,
/// USB `adb forward` automatic transport preference, and exponential-backoff reconnection.
final class DroidLinkSessionManager: @unchecked Sendable {

    struct Callbacks {
        var onListening: (UInt16) -> Void = { _ in }
        var onConnected: (_ device: TrustedAndroidDevice, _ transport: ContinuityTransportKind, _ peerHost: String) -> Void = { _, _, _ in }
        var onDisconnected: () -> Void = {}
        var onPairingPrompt: (PendingPairingRequest) -> Void = { _ in }
        var onLatencyMs: (Int) -> Void = { _ in }
        var onBattery: (BatteryStatusPayload) -> Void = { _ in }
        var onClipboard: (ClipboardUpdatePayload) -> Void = { _ in }
        var onNotificationPost: (NotificationPostPayload) -> Void = { _ in }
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
    }

    var callbacks = Callbacks()

    private let queue = DispatchQueue(label: "com.droidlink.session", qos: .userInitiated)
    private let keychain: DroidLinkKeychain
    private var listener: NWListener?
    private var activeConnection: PeerConnection?
    private var pendingConnections: [UUID: PeerConnection] = [:]
    private var pendingPairingAnswers: [UUID: (Bool) -> Void] = [:]
    private var activeQRToken: String = PairingQRCode.randomString(24, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")
    private var heartbeatTimer: DispatchSourceTimer?
    private var transferPort: Int = Int(DroidLinkProtocol.defaultTransferPort)
    private var listeningPort: UInt16 = DroidLinkProtocol.defaultControlPort
    private var dialingHosts: Set<String> = []

    init(keychain: DroidLinkKeychain = .shared) {
        self.keychain = keychain
    }

    var currentQRToken: String {
        queue.sync { activeQRToken }
    }

    func rotateQRToken() -> String {
        queue.sync {
            activeQRToken = PairingQRCode.randomString(24, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")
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
            guard let identityInfo = try? keychain.ensureIdentity(),
                  let secIdentity = sec_identity_create(identityInfo.secIdentity) else { return }

            let peerCertBox = PeerCertBox()
            let parameters = Self.makeWebSocketTLSParameters(secIdentity: secIdentity, peerCertBox: peerCertBox, isServer: true)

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
            startHeartbeat()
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
        }
    }

    func disconnectActive() {
        queue.async { [self] in
            activeConnection?.close()
            activeConnection = nil
            DispatchQueue.main.async { self.callbacks.onDisconnected() }
        }
    }

    func revokeAndDisconnect(deviceId: String) {
        queue.async { [self] in
            if activeConnection?.trustedDevice?.deviceId == deviceId {
                sendEnvelope(type: .pairRevoke, payload: EmptyPayload(), on: activeConnection)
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

    // MARK: Outbound Dialing (USB Tunnel preferred over Wi-Fi!)

    func connectToUSB(localPort: Int = DroidLinkProtocol.usbForwardedControlPort) {
        queue.async { [self] in
            // If already connected over USB, keep it! If connected over Wi-Fi, upgrade seamlessly to USB!
            if let active = activeConnection, active.transport == .usb, active.isOpen { return }
            dial(host: "127.0.0.1", port: localPort, transport: .usb, initiatePairing: false)
        }
    }

    func connectToPeer(host: String, port: Int, initiatePairing: Bool = false) {
        guard Validation.isPrivateLANIPv4(host), Validation.isValidPort(port) else { return }
        queue.async { [self] in
            if activeConnection?.isOpen == true { return }
            dial(host: host, port: port, transport: .wifi, initiatePairing: initiatePairing)
        }
    }

    func connectToBonjourEndpoint(_ peer: DiscoveredDroidLinkPeer, initiatePairing: Bool = false) {
        queue.async { [self] in
            if activeConnection?.isOpen == true, !initiatePairing { return }
            guard let identityInfo = try? keychain.ensureIdentity(),
                  let secIdentity = sec_identity_create(identityInfo.secIdentity) else { return }

            let key = "bonjour:\(peer.deviceId)"
            guard !dialingHosts.contains(key) else { return }
            dialingHosts.insert(key)

            let certBox = PeerCertBox()
            let params = Self.makeWebSocketTLSParameters(secIdentity: secIdentity, peerCertBox: certBox, isServer: false)
            let nwConn = NWConnection(to: peer.endpoint, using: params)
            let wrapper = PeerConnection(nwConnection: nwConn, certBox: certBox, transport: .wifi,
                                         isOutbound: true, initiatePairing: initiatePairing,
                                         localFingerprint: identityInfo.fingerprint)
            pendingConnections[wrapper.id] = wrapper
            setupHandlers(for: wrapper)
            nwConn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 8) { [weak self] in
                self?.dialingHosts.remove(key)
            }
        }
    }

    private func dial(host: String, port: Int, transport: ContinuityTransportKind, initiatePairing: Bool) {
        let key = "\(host):\(port)"
        guard !dialingHosts.contains(key),
              let nwPort = NWEndpoint.Port(rawValue: UInt16(port)),
              let identityInfo = try? keychain.ensureIdentity(),
              let secIdentity = sec_identity_create(identityInfo.secIdentity) else { return }
        dialingHosts.insert(key)

        let certBox = PeerCertBox()
        let params = Self.makeWebSocketTLSParameters(secIdentity: secIdentity, peerCertBox: certBox, isServer: false)
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        let nwConn = NWConnection(to: endpoint, using: params)
        let wrapper = PeerConnection(nwConnection: nwConn, certBox: certBox, transport: transport,
                                     isOutbound: true, initiatePairing: initiatePairing,
                                     localFingerprint: identityInfo.fingerprint)
        wrapper.explicitHost = host
        pendingConnections[wrapper.id] = wrapper
        setupHandlers(for: wrapper)
        nwConn.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 6) { [weak self] in
            self?.dialingHosts.remove(key)
        }
    }

    private func handleInboundConnection(_ nwConn: NWConnection, localFingerprint: String) {
        guard pendingConnections.count < 8 else {
            nwConn.cancel()
            return
        }
        // Extract peer certificate from this connection's own TLS metadata upon ready!
        let certBox = PeerCertBox()
        let remoteHost = Self.extractHostString(nwConn.endpoint)
        let transport: ContinuityTransportKind = (remoteHost == "127.0.0.1" || remoteHost == "::1") ? .usb : .wifi
        if transport == .wifi, !LocalPeer.isLocal(nwConn.endpoint, ownIPv6Prefixes: LocalPeer.ownIPv6Prefixes()) {
            nwConn.cancel()
            return
        }
        let wrapper = PeerConnection(nwConnection: nwConn, certBox: certBox, transport: transport,
                                     isOutbound: false, initiatePairing: false,
                                     localFingerprint: localFingerprint)
        wrapper.explicitHost = remoteHost
        pendingConnections[wrapper.id] = wrapper
        setupHandlers(for: wrapper)
        nwConn.start(queue: queue)
    }

    // MARK: Sending Typed Messages

    func send<P: Codable>(type: DroidLinkProtocol.MessageType, payload: P) {
        queue.async { [self] in
            sendEnvelope(type: type, payload: payload, on: activeConnection)
        }
    }

    private func sendEnvelope<P: Codable>(type: DroidLinkProtocol.MessageType, payload: P, on conn: PeerConnection?) {
        guard let conn, conn.isOpen else { return }
        let env = DroidLinkEnvelope(type: type, deviceId: keychain.localDeviceId, payload: payload)
        guard let json = try? JSONEncoder().encode(env), json.count <= DroidLinkProtocol.maxControlFrameBytes else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "ws-text", metadata: [metadata])
        conn.nwConnection.send(content: json, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    // MARK: Connection Lifecycle & TLS Certificate Pinning

    private func setupHandlers(for conn: PeerConnection) {
        conn.nwConnection.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, let conn else { return }
            switch state {
            case .ready:
                conn.isOpen = true
                if conn.peerCertFingerprint == nil {
                    conn.peerCertFingerprint = Self.extractPeerFingerprintFromMetadata(conn.nwConnection) ?? conn.certBox.fingerprint
                }
                if conn.explicitHost == nil, let ep = conn.nwConnection.currentPath?.remoteEndpoint {
                    conn.explicitHost = Self.extractHostString(ep)
                }
                self.receiveNextWebSocketMessage(on: conn)
                if conn.isOutbound {
                    if conn.initiatePairing {
                        self.sendPairRequest(on: conn)
                    } else {
                        self.sendHello(on: conn, isAck: false)
                    }
                }
            case .failed, .cancelled:
                self.connectionClosed(conn)
            default:
                break
            }
        }
    }

    private func receiveNextWebSocketMessage(on conn: PeerConnection) {
        guard conn.isOpen else { return }
        conn.nwConnection.receiveMessage { [weak self, weak conn] data, context, _, error in
            guard let self, let conn, conn.isOpen else { return }
            if error != nil {
                self.connectionClosed(conn)
                return
            }
            if let data, !data.isEmpty, data.count <= DroidLinkProtocol.maxControlFrameBytes {
                self.handleMessage(data, on: conn)
            }
            if conn.isOpen {
                self.receiveNextWebSocketMessage(on: conn)
            }
        }
    }

    private func handleMessage(_ data: Data, on conn: PeerConnection) {
        guard let header = try? JSONDecoder().decode(DroidLinkEnvelopeHeader.self, from: data),
              header.v == DroidLinkProtocol.version,
              Validation.isSafeIdentifier(header.deviceId) else {
            conn.close()
            return
        }
        conn.lastSeenAt = Date()

        // Ensure TLS peer certificate fingerprint was verified during handshake!
        guard let actualPeerFp = (conn.peerCertFingerprint ?? Self.extractPeerFingerprintFromMetadata(conn.nwConnection))?.uppercased(),
              Validation.isValidSHA256Hex(actualPeerFp) else {
            conn.close()
            return
        }
        conn.peerCertFingerprint = actualPeerFp

        switch header.type {
        case .hello:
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
            if conn.transport == .wifi, let ip = conn.explicitHost, Validation.isPrivateLANIPv4(ip) {
                updated.lastKnownIP = ip
            }
            keychain.saveTrustedDevice(updated)
            promoteToActive(conn, device: updated)
            sendHello(on: conn, isAck: true)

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
            if conn.transport == .wifi, let ip = conn.explicitHost, Validation.isPrivateLANIPv4(ip) {
                updated.lastKnownIP = ip
            }
            keychain.saveTrustedDevice(updated)
            promoteToActive(conn, device: updated)

        case .pairRequest:
            guard let env = try? JSONDecoder().decode(DroidLinkEnvelope<PairRequestPayload>.self, from: data),
                  env.payload.certFingerprint.uppercased() == actualPeerFp else {
                conn.close()
                return
            }
            handlePairRequest(env, actualPeerFp: actualPeerFp, on: conn)

        case .pairResponse:
            guard let env = try? JSONDecoder().decode(DroidLinkEnvelope<PairResponsePayload>.self, from: data),
                  env.payload.certFingerprint.uppercased() == actualPeerFp else {
                conn.close()
                return
            }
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
                    lastSeenAt: Date()
                )
                keychain.saveTrustedDevice(trusted)
                promoteToActive(conn, device: trusted)
            } else {
                conn.close()
            }

        default:
            // ALL other messages strictly require an already-authenticated & promoted trusted session!
            guard conn === activeConnection, conn.trustedDevice != nil else {
                conn.close()
                return
            }
            handleAuthenticatedMessage(header.type, raw: data, on: conn)
        }
    }

    private func handlePairRequest(_ env: DroidLinkEnvelope<PairRequestPayload>, actualPeerFp: String, on conn: PeerConnection) {
        let expectedQRProof = DroidLinkProtocol.qrPairingProof(
            token: activeQRToken,
            clientFingerprint: actualPeerFp,
            serverFingerprint: conn.localFingerprint
        )

        let completeDecision: (Bool) -> Void = { [weak self, weak conn] accepted in
            guard let self, let conn, conn.isOpen else { return }
            let resp = PairResponsePayload(
                accepted: accepted,
                deviceName: QuickShareReceiver.macName(),
                model: MacNetwork.computerModel(),
                certFingerprint: conn.localFingerprint,
                reason: accepted ? nil : "Declined on Mac",
                transferPort: self.transferPort
            )
            self.sendEnvelope(type: .pairResponse, payload: resp, on: conn)
            if accepted {
                // Rotate one-time QR token after successful pairing!
                self.activeQRToken = PairingQRCode.randomString(24, from: "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789")
                let trusted = TrustedAndroidDevice(
                    deviceId: env.deviceId,
                    name: QuickShareInbound.cleanLabel(env.payload.deviceName, fallback: "Android Phone"),
                    model: QuickShareInbound.cleanLabel(env.payload.model, fallback: "Android"),
                    certFingerprint: actualPeerFp,
                    lastKnownIP: conn.transport == .wifi ? conn.explicitHost : nil,
                    controlPort: Int(DroidLinkProtocol.defaultControlPort),
                    transferPort: env.payload.transferPort,
                    pairedAt: Date(),
                    lastSeenAt: Date()
                )
                self.keychain.saveTrustedDevice(trusted)
                self.promoteToActive(conn, device: trusted)
            } else {
                conn.close()
            }
        }

        // If valid one-time QR proof was scanned directly from Mac screen, user already explicitly initiated QR pairing!
        if let proof = env.payload.qrProof?.uppercased(), proof == expectedQRProof {
            completeDecision(true)
            return
        }

        // Otherwise prompt Mac user with 6-digit SAS verification dialog!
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
        pendingPairingAnswers[reqId] = completeDecision
        DispatchQueue.main.async { self.callbacks.onPairingPrompt(prompt) }
    }

    private func handleAuthenticatedMessage(_ type: DroidLinkProtocol.MessageType, raw: Data, on conn: PeerConnection) {
        let decoder = JSONDecoder()
        switch type {
        case .ping:
            if let env = try? decoder.decode(DroidLinkEnvelope<PingPongPayload>.self, from: raw) {
                sendEnvelope(type: .pong, payload: env.payload, on: conn)
            }
        case .pong:
            if let env = try? decoder.decode(DroidLinkEnvelope<PingPongPayload>.self, from: raw) {
                let rtt = max(1, Int(Int64(Date().timeIntervalSince1970 * 1000) - env.payload.sentAtMs))
                DispatchQueue.main.async { self.callbacks.onLatencyMs(rtt) }
            }
        case .pairRevoke:
            if let devId = conn.trustedDevice?.deviceId {
                keychain.revokeTrustedDevice(deviceId: devId)
            }
            conn.close()
        case .batteryStatus:
            if let env = try? decoder.decode(DroidLinkEnvelope<BatteryStatusPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onBattery(env.payload) }
            }
        case .clipboardUpdate:
            if let env = try? decoder.decode(DroidLinkEnvelope<ClipboardUpdatePayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onClipboard(env.payload) }
            }
        case .notificationPost:
            if let env = try? decoder.decode(DroidLinkEnvelope<NotificationPostPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onNotificationPost(env.payload) }
            }
        case .notificationDismiss:
            if let env = try? decoder.decode(DroidLinkEnvelope<NotificationDismissPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onNotificationDismiss(env.payload.notifKey) }
            }
        case .callEvent:
            if let env = try? decoder.decode(DroidLinkEnvelope<CallEventPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onCallEvent(env.payload) }
            }
        case .smsEvent:
            if let env = try? decoder.decode(DroidLinkEnvelope<SmsEventPayload>.self, from: raw) {
                DispatchQueue.main.async { self.callbacks.onSmsEvent(env.payload) }
            }
        case .transferOffer:
            if let env = try? decoder.decode(DroidLinkEnvelope<TransferOfferPayload>.self, from: raw) {
                let host = conn.transport == .usb ? "127.0.0.1" : (conn.explicitHost ?? "")
                DispatchQueue.main.async { self.callbacks.onTransferOffer(env.payload, host) }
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
            break
        }
    }

    private func promoteToActive(_ conn: PeerConnection, device: TrustedAndroidDevice) {
        pendingConnections.removeValue(forKey: conn.id)
        conn.trustedDevice = device

        // Automatic USB preference: if we already have an active USB connection and a Wi-Fi connection arrives, keep USB!
        if let existing = activeConnection, existing !== conn, existing.isOpen {
            if existing.transport == .usb && conn.transport == .wifi {
                conn.close()
                return
            }
            existing.close()
        }
        activeConnection = conn
        let peerHost = conn.transport == .usb ? "127.0.0.1" : (conn.explicitHost ?? device.lastKnownIP ?? "")
        DispatchQueue.main.async {
            self.callbacks.onConnected(device, conn.transport, peerHost)
        }
    }

    private func connectionClosed(_ conn: PeerConnection) {
        conn.isOpen = false
        pendingConnections.removeValue(forKey: conn.id)
        if activeConnection === conn {
            activeConnection = nil
            DispatchQueue.main.async { self.callbacks.onDisconnected() }
        }
    }

    private func sendHello(on conn: PeerConnection, isAck: Bool) {
        let payload = HelloPayload(
            deviceName: QuickShareReceiver.macName(),
            platform: "macos",
            model: MacNetwork.computerModel(),
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            controlPort: Int(listeningPort),
            transferPort: transferPort,
            certFingerprint: conn.localFingerprint,
            capabilities: ["files", "clipboard", "notifications", "calls", "sms", "battery", "scrcpy", "share_extension"]
        )
        sendEnvelope(type: isAck ? .helloAck : .hello, payload: payload, on: conn)
    }

    private func sendPairRequest(on conn: PeerConnection) {
        let payload = PairRequestPayload(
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
        let txt = NWTXTRecord([
            "v": String(DroidLinkProtocol.version),
            "id": keychain.localDeviceId,
            "name": macName,
            "plat": "macos",
            "model": MacNetwork.computerModel(),
            "ws": String(listeningPort),
            "xfer": String(transferPort),
            "fp": shortFp,
        ])
        listener.service = NWListener.Service(
            name: "DroidLink-\(macName)",
            type: DroidLinkProtocol.bonjourServiceType,
            domain: nil,
            txtRecord: txt
        )
    }

    private func startHeartbeat() {
        heartbeatTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 10, repeating: 10)
        timer.setEventHandler { [weak self] in
            guard let self, let active = self.activeConnection, active.isOpen else { return }
            if Date().timeIntervalSince(active.lastSeenAt) > 35 {
                active.close()
                return
            }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            self.sendEnvelope(type: .ping, payload: PingPongPayload(sentAtMs: nowMs), on: active)
        }
        timer.resume()
        heartbeatTimer = timer
    }

    // MARK: TLS + WebSocket Network.framework Configuration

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
                peerCertBox?.fingerprint = DroidLinkKeychain.sha256Fingerprint(ofDER: der)
                complete(true)
            } else {
                complete(false)
            }
        }, verifyQueue)
        return tls
    }

    private static func makeWebSocketTLSParameters(secIdentity: sec_identity_t, peerCertBox: PeerCertBox, isServer: Bool) -> NWParameters {
        let tls = makeTLSParameters(secIdentity: secIdentity, peerCertBox: peerCertBox, isServer: isServer)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        let params = NWParameters(tls: tls, tcp: tcp)
        params.includePeerToPeer = true

        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = DroidLinkProtocol.maxControlFrameBytes
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        return params
    }

    static func extractPeerFingerprintFromMetadata(_ conn: NWConnection) -> String? {
        guard let meta = conn.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        var fp: String?
        _ = sec_protocol_metadata_access_peer_certificate_chain(meta.securityProtocolMetadata) { secCert in
            if fp == nil {
                let cert = sec_certificate_copy_ref(secCert).takeRetainedValue()
                let der = SecCertificateCopyData(cert) as Data
                fp = DroidLinkKeychain.sha256Fingerprint(ofDER: der)
            }
        }
        return fp
    }

    private static func extractHostString(_ endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let v4):
            let b = [UInt8](v4.rawValue)
            return b.count == 4 ? "\(b[0]).\(b[1]).\(b[2]).\(b[3])" : nil
        case .name(let n, _):
            return Validation.isLoopbackOrPrivateLANIPv4(n) ? n : nil
        default:
            return nil
        }
    }
}

final class PeerCertBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    var fingerprint: String? {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

private final class PeerConnection {
    let id = UUID()
    let nwConnection: NWConnection
    let certBox: PeerCertBox
    let transport: ContinuityTransportKind
    let isOutbound: Bool
    let initiatePairing: Bool
    let localFingerprint: String

    var explicitHost: String?
    var peerCertFingerprint: String?
    var trustedDevice: TrustedAndroidDevice?
    var isOpen = false
    var lastSeenAt = Date()

    init(nwConnection: NWConnection, certBox: PeerCertBox, transport: ContinuityTransportKind,
         isOutbound: Bool, initiatePairing: Bool, localFingerprint: String) {
        self.nwConnection = nwConnection
        self.certBox = certBox
        self.transport = transport
        self.isOutbound = isOutbound
        self.initiatePairing = initiatePairing
        self.localFingerprint = localFingerprint
    }

    func close() {
        isOpen = false
        nwConnection.cancel()
    }
}
