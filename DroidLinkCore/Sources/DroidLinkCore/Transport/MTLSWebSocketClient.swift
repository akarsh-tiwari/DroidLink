// Built with DroidLink by Vaibhav Tripathi.

import Foundation
import Network
import Security

public enum MTLSConnectionState: Equatable, Sendable {
    case disconnected
    case connecting(host: String, port: UInt16)
    case connected(host: String, port: UInt16, peerFingerprint: String)
    case failed(String)
}

public struct MTLSWebSocketConfiguration: Sendable {
    public let host: String
    public let port: UInt16
    public let expectedPeerFingerprint: String?
    public let allowUnpinnedForPairing: Bool
    public let localIdentity: DroidLinkIdentityMaterial
    public let heartbeatIntervalSeconds: TimeInterval

    public init(
        host: String,
        port: UInt16 = DroidLinkPorts.wsPort,
        expectedPeerFingerprint: String?,
        allowUnpinnedForPairing: Bool = false,
        localIdentity: DroidLinkIdentityMaterial,
        heartbeatIntervalSeconds: TimeInterval = 15.0
    ) {
        self.host = host
        self.port = port
        self.expectedPeerFingerprint = expectedPeerFingerprint
        self.allowUnpinnedForPairing = allowUnpinnedForPairing
        self.localIdentity = localIdentity
        self.heartbeatIntervalSeconds = heartbeatIntervalSeconds
    }
}

/// Shared TLS parameter builder used by both `MTLSWebSocketClient` and parallel chunked TCP streams.
public enum DroidLinkTLSParameters {
    public static func makeTLSOptions(
        localIdentity: SecIdentity?,
        expectedPeerFingerprint: String?,
        allowUnpinnedForPairing: Bool,
        verifyQueue: DispatchQueue,
        onObservedFingerprint: ((String) -> Void)? = nil
    ) -> NWProtocolTLS.Options {
        let tlsOptions = NWProtocolTLS.Options()
        let secOptions = tlsOptions.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(secOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(secOptions, .TLSv13)
        if let localIdentity, let secId = sec_identity_create(localIdentity) {
            sec_protocol_options_set_local_identity(secOptions, secId)
        }
        sec_protocol_options_set_verify_block(secOptions, { _, trustRef, completion in
            let ok = CertificatePinValidator.verify(
                secProtocolTrust: trustRef,
                expectedFingerprint: expectedPeerFingerprint,
                allowUnpinnedForPairing: allowUnpinnedForPairing,
                onObservedFingerprint: onObservedFingerprint
            )
            completion(ok)
        }, verifyQueue)
        return tlsOptions
    }

    public static func makeWebSocketParameters(
        localIdentity: SecIdentity?,
        expectedPeerFingerprint: String?,
        allowUnpinnedForPairing: Bool,
        verifyQueue: DispatchQueue,
        onObservedFingerprint: ((String) -> Void)? = nil
    ) -> NWParameters {
        let tls = makeTLSOptions(
            localIdentity: localIdentity,
            expectedPeerFingerprint: expectedPeerFingerprint,
            allowUnpinnedForPairing: allowUnpinnedForPairing,
            verifyQueue: verifyQueue,
            onObservedFingerprint: onObservedFingerprint
        )
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.noDelay = true
        tcp.connectionTimeout = 10

        let params = NWParameters(tls: tls, tcp: tcp)
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 4 * 1024 * 1024
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        return params
    }
}

/// Production mutual-TLS RFC 6455 WebSocket client built on Apple's `Network.framework`.
/// Works identically on iOS 16+ and macOS 14+ with strict SHA-256 certificate pinning and automatic RTT heartbeat.
public final class MTLSWebSocketClient: DroidLinkTransportRouter, @unchecked Sendable {
    public let localDeviceId: String
    public var onStateChanged: (@Sendable (MTLSConnectionState) -> Void)?
    public var onEnvelopeReceived: (@Sendable (RawWireEnvelope) -> Void)?
    public var onRawTextReceived: (@Sendable (Data) -> Void)?
    public var onLatencySampleMs: (@Sendable (Int) -> Void)?

    private let queue = DispatchQueue(label: "com.droidlink.core.mtls.ws", qos: .userInitiated)
    private let lock = NSLock()
    private var connection: NWConnection?
    private var observedPeerFingerprint: String = ""
    private var heartbeatTask: Task<Void, Never>?
    private var pingSeq: Int = 0
    private var pendingPingSentAtMs: [Int: Int64] = [:]
    private var activeConfig: MTLSWebSocketConfiguration?
    private var currentState: MTLSConnectionState = .disconnected

    public init(localDeviceId: String) {
        self.localDeviceId = localDeviceId
    }

    public var state: MTLSConnectionState {
        lock.withLock { currentState }
    }

    public var connectedPeerFingerprint: String {
        lock.withLock { observedPeerFingerprint }
    }

    public func connect(configuration: MTLSWebSocketConfiguration) {
        disconnect()
        lock.withLock {
            activeConfig = configuration
            observedPeerFingerprint = ""
            currentState = .connecting(host: configuration.host, port: configuration.port)
        }
        onStateChanged?(.connecting(host: configuration.host, port: configuration.port))

        guard let nwPort = NWEndpoint.Port(rawValue: configuration.port) else {
            transitionState(.failed("Invalid port \(configuration.port)"))
            return
        }

        let params = DroidLinkTLSParameters.makeWebSocketParameters(
            localIdentity: configuration.localIdentity.secIdentity,
            expectedPeerFingerprint: configuration.expectedPeerFingerprint,
            allowUnpinnedForPairing: configuration.allowUnpinnedForPairing,
            verifyQueue: queue
        ) { [weak self] fp in
            guard let self else { return }
            self.lock.withLock {
                self.observedPeerFingerprint = fp
            }
        }

        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(configuration.host), port: nwPort)
        let conn = NWConnection(to: endpoint, using: params)
        lock.withLock {
            self.connection = conn
        }

        conn.stateUpdateHandler = { [weak self] nwState in
            guard let self else { return }
            switch nwState {
            case .ready:
                let fp = self.connectedPeerFingerprint
                self.transitionState(.connected(host: configuration.host, port: configuration.port, peerFingerprint: fp))
                self.receiveNextFrame(on: conn)
                self.startHeartbeat(interval: configuration.heartbeatIntervalSeconds)
            case .failed(let error):
                self.stopHeartbeat()
                self.transitionState(.failed(error.localizedDescription))
            case .waiting(let error):
                self.transitionState(.failed("Waiting for network: \(error.localizedDescription)"))
            case .cancelled:
                self.stopHeartbeat()
                self.transitionState(.disconnected)
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    public func disconnect() {
        stopHeartbeat()
        let existing: NWConnection? = lock.withLock {
            let previous = connection
            connection = nil
            currentState = .disconnected
            return previous
        }
        existing?.stateUpdateHandler = nil
        existing?.cancel()
        onStateChanged?(.disconnected)
    }

    public func send<P: Codable & Sendable>(
        type: MessageType,
        payload: P,
        toDeviceId targetDeviceId: String? = nil
    ) async throws {
        let data = try ProtocolCodec.encode(
            type: type,
            deviceId: localDeviceId,
            targetDeviceId: targetDeviceId,
            payload: payload
        )
        try await sendRawTextData(data)
    }

    public func sendRawTextData(_ data: Data) async throws {
        let conn = lock.withLock { connection }
        guard let conn else {
            throw NSError(domain: "DroidLink.WS", code: 10, userInfo: [NSLocalizedDescriptionKey: "Not connected to Mac"])
        }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "DroidLinkText", metadata: [metadata])
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            conn.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private func receiveNextFrame(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            if let error {
                self.transitionState(.failed(error.localizedDescription))
                return
            }
            if let data, !data.isEmpty {
                let isClose = (context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata)?.opcode == .close
                if isClose {
                    self.disconnect()
                    return
                }
                self.onRawTextReceived?(data)
                if let envelope = try? ProtocolCodec.decodeRaw(from: data) {
                    if envelope.type == .pong, let pong = try? envelope.decodePayload(PongPayload.self) {
                        self.recordPong(seq: pong.seq)
                    } else if envelope.type == .ping, let ping = try? envelope.decodePayload(PingPayload.self) {
                        Task { [weak self] in
                            try? await self?.send(type: .pong, payload: PongPayload(seq: ping.seq, echoTs: envelope.ts))
                        }
                    }
                    self.onEnvelopeReceived?(envelope)
                }
            }
            self.receiveNextFrame(on: conn)
        }
    }

    private func startHeartbeat(interval: TimeInterval) {
        stopHeartbeat()
        guard interval > 0 else { return }
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard let self, !Task.isCancelled else { break }
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                let seq: Int = self.lock.withLock {
                    self.pingSeq += 1
                    let nextSeq = self.pingSeq
                    self.pendingPingSentAtMs[nextSeq] = nowMs
                    if self.pendingPingSentAtMs.count > 16 {
                        self.pendingPingSentAtMs.removeAll()
                        self.pendingPingSentAtMs[nextSeq] = nowMs
                    }
                    return nextSeq
                }
                try? await self.send(type: .ping, payload: PingPayload(seq: seq))
            }
        }
    }

    private func stopHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }

    private func recordPong(seq: Int) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let sent = lock.withLock { pendingPingSentAtMs.removeValue(forKey: seq) }
        if let sent {
            let rtt = max(1, Int(nowMs - sent))
            onLatencySampleMs?(rtt)
        }
    }

    private func transitionState(_ newState: MTLSConnectionState) {
        lock.withLock {
            currentState = newState
        }
        onStateChanged?(newState)
    }
}

// MARK: - Pinned URLSessionWebSocketTask Adapter

/// Secondary `URLSessionWebSocketTask` transport with strict X.509 SHA-256 certificate pinning
/// and mutual-TLS client credential handling (`URLAuthenticationMethodClientCertificate`).
public final class PinnedURLSessionWebSocketClient: NSObject, URLSessionDelegate, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let expectedFingerprint: String?
    private let allowUnpinnedForPairing: Bool
    private let clientIdentity: SecIdentity?
    private var session: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var observedFingerprint: String?

    public var onMessageData: (@Sendable (Data) -> Void)?
    public var onClosed: (@Sendable (Error?) -> Void)?

    public init(
        expectedFingerprint: String?,
        allowUnpinnedForPairing: Bool = false,
        clientIdentity: SecIdentity? = nil
    ) {
        self.expectedFingerprint = expectedFingerprint
        self.allowUnpinnedForPairing = allowUnpinnedForPairing
        self.clientIdentity = clientIdentity
        super.init()
    }

    public func connect(host: String, port: UInt16 = DroidLinkPorts.wsPort) {
        disconnect()
        guard let url = URL(string: "wss://\(host):\(port)/") else { return }
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 12
        let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        let task = urlSession.webSocketTask(with: url)
        lock.withLock {
            self.session = urlSession
            self.webSocketTask = task
        }
        task.resume()
        receiveLoop(task: task)
    }

    public func disconnect() {
        let (task, sess): (URLSessionWebSocketTask?, URLSession?) = lock.withLock {
            let currentTask = webSocketTask
            let currentSession = session
            webSocketTask = nil
            session = nil
            return (currentTask, currentSession)
        }
        task?.cancel(with: .normalClosure, reason: nil)
        sess?.invalidateAndCancel()
    }

    public func sendText(_ text: String) async throws {
        let task = lock.withLock { webSocketTask }
        guard let task else {
            throw NSError(domain: "DroidLink.URLSessionWS", code: 1, userInfo: [NSLocalizedDescriptionKey: "WebSocket not connected"])
        }
        try await task.send(.string(text))
    }

    private func receiveLoop(task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    if let data = text.data(using: .utf8) { self.onMessageData?(data) }
                case .data(let data):
                    self.onMessageData?(data)
                @unknown default:
                    break
                }
                self.receiveLoop(task: task)
            case .failure(let error):
                self.onClosed?(error)
            }
        }
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust, let trust = challenge.protectionSpace.serverTrust {
            if let fp = CertificatePinValidator.leafFingerprint(from: trust) {
                lock.withLock {
                    observedFingerprint = fp
                }
            }
            if let expectedFingerprint, !expectedFingerprint.isEmpty {
                if CertificatePinValidator.verify(trust: trust, expectedFingerprint: expectedFingerprint) {
                    completionHandler(.useCredential, URLCredential(trust: trust))
                } else {
                    completionHandler(.cancelAuthenticationChallenge, nil)
                }
            } else if allowUnpinnedForPairing {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
            return
        }

        if method == NSURLAuthenticationMethodClientCertificate, let clientIdentity {
            let credential = URLCredential(identity: clientIdentity, certificates: nil, persistence: .forSession)
            completionHandler(.useCredential, credential)
            return
        }

        completionHandler(.performDefaultHandling, nil)
    }
}
