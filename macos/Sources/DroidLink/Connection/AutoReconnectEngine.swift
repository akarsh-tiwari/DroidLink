import Combine
import Foundation
import Network
import Security

public enum DeviceConnectionState: Equatable, Sendable {
    case disconnected
    case probing(attempt: Int, nextRetrySeconds: Int)
    case handshaking(endpoint: String)
    case connected(endpoint: String, transport: String)
    case repairRequired(reason: String)
}

public struct DiscoveredPeerEndpoint: Equatable, Sendable {
    public let deviceId: String
    public let host: String
    public let port: UInt16
    public let discoveredAt: Date
}

/// Dual-engine auto-reconnect & multi-device WebSocket/mTLS router for macOS.
/// - Connects simultaneously to 2-3+ paired Android phones, keyed by `deviceId`.
/// - Probes USB (`127.0.0.1:47931`), cached `lastKnownIp:47921`, and mDNS (`_droidlink._tcp`) endpoints.
/// - Backoff progression: 2s -> 4s -> 8s (capped at 8s), with immediate reset on mDNS discovery or network changes.
/// - Supports seamless certificate pin overwrite when a device re-pairs after reinstall.
@MainActor
public final class AutoReconnectEngine: ObservableObject, DroidLinkTransportRouter {
    @Published public private(set) var connectionStates: [String: DeviceConnectionState] = [:]
    @Published public private(set) var activeDeviceId: String?

    public nonisolated let localDeviceId: String
    private let localDeviceName: String
    private let localCertFingerprint: String
    private let trustStore: DeviceTrustStore
    private let pairingController: QRPairingController
    private let tlsIdentityProvider: (() -> SecIdentity?)?

    private var modules: [DroidLinkFeatureModule] = []
    private var connections: [String: NWConnection] = [:]
    private var retryTasks: [String: Task<Void, Never>] = [:]
    private var heartbeatTasks: [String: Task<Void, Never>] = [:]
    private var discoveredEndpoints: [String: DiscoveredPeerEndpoint] = [:]

    private var mdnsBrowser: NWBrowser?
    private var pathMonitor: NWPathMonitor?
    private var serverListener: NWListener?
    private let networkQueue = DispatchQueue(label: "com.droidlink.macos.reconnect", qos: .userInitiated)
    private let backoffSteps: [UInt64] = [2, 4, 8]

    public init(
        localDeviceId: String,
        localDeviceName: String = Host.current().localizedName ?? "Mac",
        localCertFingerprint: String,
        trustStore: DeviceTrustStore,
        pairingController: QRPairingController,
        tlsIdentityProvider: (() -> SecIdentity?)? = nil
    ) {
        self.localDeviceId = localDeviceId
        self.localDeviceName = localDeviceName
        self.localCertFingerprint = DeviceTrustStore.normalizeFingerprint(localCertFingerprint)
        self.trustStore = trustStore
        self.pairingController = pairingController
        self.tlsIdentityProvider = tlsIdentityProvider
    }

    public func register(module: DroidLinkFeatureModule) {
        modules.append(module)
    }

    public func start() {
        startIncomingServer()
        startMdnsBrowser()
        startPathMonitor()

        for device in trustStore.pairedDevices {
            startReconnectLoop(for: device.deviceId, resetBackoff: true)
        }
    }

    public func stop() {
        mdnsBrowser?.cancel()
        mdnsBrowser = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        serverListener?.cancel()
        serverListener = nil

        for task in retryTasks.values { task.cancel() }
        retryTasks.removeAll()
        for task in heartbeatTasks.values { task.cancel() }
        heartbeatTasks.removeAll()
        for conn in connections.values { conn.cancel() }
        connections.removeAll()
        connectionStates.removeAll()
    }

    public func triggerImmediateReconnectAll() {
        for device in trustStore.pairedDevices {
            if case .connected = connectionStates[device.deviceId] {
                continue
            }
            startReconnectLoop(for: device.deviceId, resetBackoff: true)
        }
    }

    // MARK: - DroidLinkTransportRouter

    public func send<P: Codable & Sendable>(
        type: MessageType,
        payload: P,
        toDeviceId targetDeviceId: String? = nil
    ) async throws {
        let resolvedTarget = await MainActor.run { () -> String? in
            if let targetDeviceId { return targetDeviceId }
            if let active = self.activeDeviceId, self.connections[active] != nil { return active }
            return self.connections.keys.first
        }

        guard let deviceId = resolvedTarget else {
            throw NSError(domain: "DroidLink.Router", code: 404, userInfo: [NSLocalizedDescriptionKey: "No connected Android device"])
        }

        let data = try ProtocolCodec.encode(
            type: type,
            deviceId: localDeviceId,
            targetDeviceId: deviceId,
            payload: payload
        )

        try await sendRawFrame(data, toDeviceId: deviceId)
    }

    private func sendRawFrame(_ data: Data, toDeviceId deviceId: String) async throws {
        guard let conn = connections[deviceId] else {
            throw NSError(domain: "DroidLink.Router", code: 503, userInfo: [NSLocalizedDescriptionKey: "Device \(deviceId) is disconnected"])
        }
        try await sendWebSocketText(data, on: conn)
    }

    // MARK: - Dual-Engine Reconnect Loop (2s -> 4s -> 8s)

    public func startReconnectLoop(for deviceId: String, resetBackoff: Bool) {
        retryTasks[deviceId]?.cancel()
        retryTasks[deviceId] = Task { [weak self] in
            guard let self else { return }
            var attempt = resetBackoff ? 0 : 1

            while !Task.isCancelled {
                guard let record = self.trustStore.device(for: deviceId) else {
                    self.connectionStates[deviceId] = .disconnected
                    return
                }

                if case .connected = self.connectionStates[deviceId] {
                    return
                }

                let backoffIdx = min(attempt, self.backoffSteps.count - 1)
                let delaySeconds = self.backoffSteps[backoffIdx]
                self.connectionStates[deviceId] = .probing(attempt: attempt + 1, nextRetrySeconds: Int(delaySeconds))

                let candidates = self.buildCandidateEndpoints(for: record)
                var connected = false

                for candidate in candidates {
                    if Task.isCancelled { return }
                    let success = await self.attemptConnection(
                        deviceId: deviceId,
                        host: candidate.host,
                        port: candidate.port,
                        transport: candidate.transport
                    )
                    if success {
                        connected = true
                        break
                    }
                }

                if connected {
                    return
                }

                attempt += 1
                try? await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
            }
        }
    }

    private func buildCandidateEndpoints(for record: PairedDeviceRecord) -> [(host: String, port: UInt16, transport: String)] {
        var list: [(String, UInt16, String)] = []

        // 1. USB adb forward probe (lowest latency & immune to Wi-Fi sleep)
        list.append(("127.0.0.1", DroidLinkPorts.usbWsPort, "usb"))

        // 2. Fresh mDNS discovered endpoint
        if let mdns = discoveredEndpoints[record.deviceId] {
            list.append((mdns.host, mdns.port, "wifi"))
        }

        // 3. Cached lastKnownIp
        if let ip = record.lastKnownIp, !ip.isEmpty {
            let duplicate = list.contains { $0.0 == ip && $0.1 == record.wsPort }
            if !duplicate {
                list.append((ip, record.wsPort, "wifi"))
            }
        }
        return list
    }

    private func attemptConnection(
        deviceId: String,
        host: String,
        port: UInt16,
        transport: String
    ) async -> Bool {
        let params = makeWebSocketTLSParameters(expectedDeviceId: deviceId, allowPairingTrust: false)
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        let connection = NWConnection(to: endpoint, using: params)

        connectionStates[deviceId] = .handshaking(endpoint: "\(host):\(port)")

        let established: Bool = await withCheckedContinuation { continuation in
            let once = ReconnectContinuationOnceFlag()
            let finish: @Sendable (Bool) -> Void = { ok in
                guard once.tryClaim() else { return }
                continuation.resume(returning: ok)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed, .cancelled:
                    finish(false)
                default:
                    break
                }
            }

            connection.start(queue: networkQueue)

            networkQueue.asyncAfter(deadline: .now() + 1.8) {
                finish(false)
            }
        }

        guard established else {
            connection.cancel()
            return false
        }

        attachConnection(connection, deviceId: deviceId, host: host, port: port, transport: transport)
        await sendAuthHello(to: deviceId, on: connection)
        return true
    }

    private func attachConnection(
        _ connection: NWConnection,
        deviceId: String,
        host: String,
        port: UInt16,
        transport: String
    ) {
        connections[deviceId]?.cancel()
        connections[deviceId] = connection
        connectionStates[deviceId] = .connected(endpoint: "\(host):\(port)", transport: transport)
        if activeDeviceId == nil {
            activeDeviceId = deviceId
        }

        trustStore.updateEndpoint(
            deviceId: deviceId,
            lastKnownIp: transport == "wifi" ? host : nil,
            wsPort: transport == "wifi" ? port : nil,
            connectedNow: true
        )

        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .failed, .cancelled:
                    self.handleDisconnect(deviceId: deviceId)
                default:
                    break
                }
            }
        }

        receiveLoop(for: deviceId, on: connection)
        startHeartbeat(for: deviceId)
    }

    private func handleDisconnect(deviceId: String) {
        heartbeatTasks[deviceId]?.cancel()
        heartbeatTasks[deviceId] = nil
        connections[deviceId] = nil

        if activeDeviceId == deviceId {
            activeDeviceId = connections.keys.first
        }

        if trustStore.device(for: deviceId) != nil {
            connectionStates[deviceId] = .disconnected
            startReconnectLoop(for: deviceId, resetBackoff: true)
        } else {
            connectionStates.removeValue(forKey: deviceId)
        }
    }

    // MARK: - Incoming Server (Accepts Android Pairing & Reconnects)

    private func startIncomingServer() {
        guard serverListener == nil else { return }
        do {
            let params = makeWebSocketTLSParameters(expectedDeviceId: nil, allowPairingTrust: true)
            guard let port = NWEndpoint.Port(rawValue: DroidLinkPorts.wsPort) else { return }
            let listener = try NWListener(using: params, on: port)

            listener.newConnectionHandler = { [weak self] incoming in
                Task { @MainActor [weak self] in
                    self?.handleIncomingConnection(incoming)
                }
            }
            listener.start(queue: networkQueue)
            serverListener = listener
        } catch {
            NSLog("[DroidLink][Server] Failed to start listener on \(DroidLinkPorts.wsPort): \(error.localizedDescription)")
        }
    }

    private func handleIncomingConnection(_ connection: NWConnection) {
        let sourceIp = extractIPv4(from: connection.endpoint)
        connection.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                Task { @MainActor [weak self] in
                    self?.readFirstHandshakeFrame(from: connection, sourceIp: sourceIp)
                }
            }
        }
        connection.start(queue: networkQueue)
    }

    private func readFirstHandshakeFrame(from connection: NWConnection, sourceIp: String?) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, let data, error == nil else {
                connection.cancel()
                return
            }
            Task { @MainActor in
                await self.processHandshakeFrame(data, connection: connection, sourceIp: sourceIp)
            }
        }
    }

    private func processHandshakeFrame(_ data: Data, connection: NWConnection, sourceIp: String?) async {
        guard let envelope = try? ProtocolCodec.decodeRaw(from: data) else {
            connection.cancel()
            return
        }

        switch envelope.type {
        case .pairRequest:
            guard let req = try? envelope.decodePayload(PairRequestPayload.self) else {
                connection.cancel()
                return
            }
            if let resp = pairingController.handlePairRequest(req, sourceIp: sourceIp) {
                if let respData = try? ProtocolCodec.encode(
                    type: .pairResponse,
                    deviceId: localDeviceId,
                    targetDeviceId: req.deviceId,
                    payload: resp
                ) {
                    try? await sendWebSocketText(respData, on: connection)
                }
                if resp.accepted {
                    attachConnection(
                        connection,
                        deviceId: req.deviceId,
                        host: sourceIp ?? "wifi",
                        port: UInt16(clamping: req.wsPort),
                        transport: sourceIp == "127.0.0.1" ? "usb" : "wifi"
                    )
                } else {
                    connection.cancel()
                }
            }

        case .authHello:
            guard let hello = try? envelope.decodePayload(AuthHelloPayload.self) else {
                connection.cancel()
                return
            }
            let verified = trustStore.verifyPinnedCertificate(
                deviceId: hello.deviceId,
                presentedFingerprint: hello.certFingerprint
            )
            let ack = AuthAckPayload(
                authenticated: verified,
                deviceId: localDeviceId,
                deviceName: localDeviceName,
                reason: verified ? nil : "Certificate pin mismatch; please re-pair",
                requiresRepair: !verified
            )
            if let ackData = try? ProtocolCodec.encode(
                type: .authAck,
                deviceId: localDeviceId,
                targetDeviceId: hello.deviceId,
                payload: ack
            ) {
                try? await sendWebSocketText(ackData, on: connection)
            }

            if verified {
                attachConnection(
                    connection,
                    deviceId: hello.deviceId,
                    host: sourceIp ?? "wifi",
                    port: DroidLinkPorts.wsPort,
                    transport: sourceIp == "127.0.0.1" ? "usb" : "wifi"
                )
            } else {
                connectionStates[hello.deviceId] = .repairRequired(reason: "Device certificate changed after reinstall")
                connection.cancel()
            }

        default:
            connection.cancel()
        }
    }

    // MARK: - Receive & Dispatch Loop

    private func receiveLoop(for deviceId: String, on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let error {
                Task { @MainActor in
                    NSLog("[DroidLink][WS] Receive error for \(deviceId): \(error.localizedDescription)")
                    self.handleDisconnect(deviceId: deviceId)
                }
                return
            }

            if let data, !data.isEmpty {
                Task { @MainActor in
                    await self.dispatchIncomingFrame(data, fromDeviceId: deviceId, on: connection)
                }
            }

            Task { @MainActor in
                if self.connections[deviceId] === connection {
                    self.receiveLoop(for: deviceId, on: connection)
                }
            }
        }
    }

    private func dispatchIncomingFrame(_ data: Data, fromDeviceId deviceId: String, on connection: NWConnection) async {
        guard let envelope = try? ProtocolCodec.decodeRaw(from: data) else { return }

        switch envelope.type {
        case .ping:
            if let ping = try? envelope.decodePayload(PingPayload.self) {
                let pong = PongPayload(seq: ping.seq, echoTs: envelope.ts)
                if let out = try? ProtocolCodec.encode(type: .pong, deviceId: localDeviceId, targetDeviceId: deviceId, payload: pong) {
                    try? await sendWebSocketText(out, on: connection)
                }
            }
        case .authAck:
            if let ack = try? envelope.decodePayload(AuthAckPayload.self), !ack.authenticated, ack.requiresRepair {
                connectionStates[deviceId] = .repairRequired(reason: ack.reason ?? "Re-pair required")
                connection.cancel()
            }
        case .pairConfirm:
            if let confirm = try? envelope.decodePayload(PairConfirmPayload.self), confirm.paired {
                trustStore.updateEndpoint(deviceId: confirm.deviceId, lastKnownIp: nil, connectedNow: true)
            }
        default:
            for module in modules where module.handledTypes.contains(envelope.type) {
                await module.handle(envelope: envelope)
            }
        }
    }

    private func sendAuthHello(to deviceId: String, on connection: NWConnection) async {
        let hello = AuthHelloPayload(
            deviceId: localDeviceId,
            deviceName: localDeviceName,
            deviceModel: "AppleSiliconMac",
            platform: "macos",
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            appVersion: DroidLinkAppMetadata.appVersion,
            certFingerprint: localCertFingerprint,
            capabilities: [
                "notifications", "sms", "calls", "media", "presentation",
                "find_phone", "clipboard", "files", "photo_backup", "links", "battery_dnd", "av_stream",
                "wireless_trackpad_v2", "reverse_audio_v2", "native_virtual_mic_v2", "ble_proximity_autolock_v2"
            ]
        )
        if let data = try? ProtocolCodec.encode(
            type: .authHello,
            deviceId: localDeviceId,
            targetDeviceId: deviceId,
            payload: hello
        ) {
            try? await sendWebSocketText(data, on: connection)
        }
    }

    private func startHeartbeat(for deviceId: String) {
        heartbeatTasks[deviceId]?.cancel()
        heartbeatTasks[deviceId] = Task { [weak self] in
            var seq = 1
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, let conn = self.connections[deviceId] else { break }
                if let pingData = try? ProtocolCodec.encode(
                    type: .ping,
                    deviceId: self.localDeviceId,
                    targetDeviceId: deviceId,
                    payload: PingPayload(seq: seq)
                ) {
                    do {
                        try await self.sendWebSocketText(pingData, on: conn)
                    } catch {
                        self.handleDisconnect(deviceId: deviceId)
                        break
                    }
                }
                seq += 1
            }
        }
    }

    // MARK: - mDNS Browser & NWPathMonitor

    private func startMdnsBrowser() {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: DroidLinkPorts.mdnsServiceType, domain: "local."), using: params)

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for result in results {
                    if case let .bonjour(txt) = result.metadata,
                       let deviceId = txt["id"],
                       deviceId != self.localDeviceId {
                        self.resolveBonjourEndpoint(result.endpoint, for: deviceId)
                    }
                }
            }
        }
        browser.start(queue: networkQueue)
        mdnsBrowser = browser
    }

    private func resolveBonjourEndpoint(_ endpoint: NWEndpoint, for deviceId: String) {
        let tempConn = NWConnection(to: endpoint, using: .tcp)
        tempConn.stateUpdateHandler = { [weak self] state in
            if case .ready = state, let path = tempConn.currentPath, let remote = path.remoteEndpoint {
                if case let .hostPort(host, port) = remote {
                    let hostStr = "\(host)".components(separatedBy: "%").first ?? "\(host)"
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.discoveredEndpoints[deviceId] = DiscoveredPeerEndpoint(
                            deviceId: deviceId,
                            host: hostStr,
                            port: port.rawValue,
                            discoveredAt: Date()
                        )
                        if self.trustStore.device(for: deviceId) != nil {
                            if case .connected = self.connectionStates[deviceId] {
                                // Already connected
                            } else {
                                self.startReconnectLoop(for: deviceId, resetBackoff: true)
                            }
                        }
                    }
                }
                tempConn.cancel()
            } else if case .failed = state {
                tempConn.cancel()
            }
        }
        tempConn.start(queue: networkQueue)
    }

    private func startPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                self?.triggerImmediateReconnectAll()
            }
        }
        monitor.start(queue: networkQueue)
        pathMonitor = monitor
    }

    // MARK: - TLS 1.3 + WebSocket Parameters & Helpers

    private func makeWebSocketTLSParameters(expectedDeviceId: String?, allowPairingTrust: Bool) -> NWParameters {
        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv13)

        if let identity = tlsIdentityProvider?(), let secIdentity = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)
        }

        sec_protocol_options_set_verify_block(tlsOptions.securityProtocolOptions, { [weak self] _, secTrust, completion in
            guard let self else {
                completion(false)
                return
            }
            if allowPairingTrust {
                // During QR/1-tap pairing, certificate pinning is validated at the application layer against QR fp + token
                completion(true)
                return
            }
            guard let deviceId = expectedDeviceId else {
                completion(false)
                return
            }
            let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  let leaf = chain.first else {
                completion(false)
                return
            }
            let derData = SecCertificateCopyData(leaf) as Data
            let presentedFp = DeviceTrustStore.sha256Fingerprint(derData: derData)

            Task { @MainActor in
                let ok = self.trustStore.verifyPinnedCertificate(deviceId: deviceId, presentedFingerprint: presentedFp)
                completion(ok)
            }
        }, networkQueue)

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 10
        tcpOptions.keepaliveInterval = 5

        let params = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = 8 * 1024 * 1024
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        return params
    }

    private func sendWebSocketText(_ data: Data, on connection: NWConnection) async throws {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "DroidLinkFrame", metadata: [metadata])
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private func extractIPv4(from endpoint: NWEndpoint) -> String? {
        if case let .hostPort(host, _) = endpoint {
            let raw = "\(host)".components(separatedBy: "%").first ?? "\(host)"
            return raw.replacingOccurrences(of: "::ffff:", with: "")
        }
        return nil
    }
}

private final class ReconnectContinuationOnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func tryClaim() -> Bool {
        lock.withLock {
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }
}

