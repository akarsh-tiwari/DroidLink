// Built with DroidLink by Vaibhav Tripathi.

import Combine
import DroidLinkCore
import Foundation
import Network

/// Pure deterministic pointer acceleration curve & packet builder (unit-testable).
public enum TrackpadGestureMath {
    public static func applyAcceleration(dx: Float, dy: Float, sensitivity: Double) -> (dx: Float, dy: Float) {
        let magnitude = hypot(dx, dy)
        let accel: Float = magnitude < 4.0 ? 0.85 : (magnitude > 28.0 ? 1.65 : 1.15)
        let scale = Float(max(0.4, min(3.0, sensitivity))) * accel
        return (dx * scale, dy * scale)
    }
}

/// Low-latency Wireless Mac Trackpad & Keyboard controller over UDP port 47928
/// with automatic WebSocket `trackpad_packet` fallback when UDP is unavailable.
@MainActor
public final class IOSTrackpadService: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var isSessionActive: Bool = false
    @Published public private(set) var macAccessibilityGranted: Bool = true
    @Published public private(set) var guidanceMessage: String?
    @Published public private(set) var lastRttMs: Int?
    @Published public var sensitivity: Double = 1.35
    @Published public var naturalScroll: Bool = true

    public let handledTypes: Set<MessageType> = [
        .trackpadStatus
    ]

    private weak var router: DroidLinkTransportRouter?
    private let udpQueue = DispatchQueue(label: "com.droidlink.ios.trackpad.udp", qos: .userInteractive)
    private var udpConnection: NWConnection?
    private var udpReady: Bool = false
    private var targetHost: String?
    private var targetPort: UInt16 = DroidLinkPorts.trackpadUdpPort
    private var seqCounter: Int32 = 0
    private var heartbeatTask: Task<Void, Never>?

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func configureTarget(host: String, port: UInt16 = DroidLinkPorts.trackpadUdpPort) {
        self.targetHost = host
        self.targetPort = port
    }

    public func startSession() {
        guard !isSessionActive else { return }
        isSessionActive = true
        openUdpSocketIfPossible()
        Task {
            try? await router?.send(
                type: .trackpadStart,
                payload: TrackpadStartPayload(
                    udpPort: Int(targetPort),
                    sensitivity: sensitivity,
                    naturalScroll: naturalScroll
                ),
                toDeviceId: nil
            )
        }
        startHeartbeatLoop()
    }

    public func stopSession(reason: String = "user_stopped") {
        guard isSessionActive else { return }
        isSessionActive = false
        heartbeatTask?.cancel()
        heartbeatTask = nil
        udpConnection?.cancel()
        udpConnection = nil
        udpReady = false
        Task {
            try? await router?.send(
                type: .trackpadStop,
                payload: TrackpadStopPayload(reason: reason),
                toDeviceId: nil
            )
        }
    }

    public func sendCursorMove(dx: Float, dy: Float, dragging: Bool = false) {
        let adjusted = TrackpadGestureMath.applyAcceleration(dx: dx, dy: dy, sensitivity: sensitivity)
        sendPacket(.move(seq: nextSeq(), dx: adjusted.dx, dy: adjusted.dy, flags: dragging ? 1 : 0))
    }

    public func sendLeftClick(clickCount: UInt8 = 1) {
        sendPacket(.leftClick(seq: nextSeq(), clickCount: clickCount))
    }

    public func sendRightClick(clickCount: UInt8 = 1) {
        sendPacket(.rightClick(seq: nextSeq(), clickCount: clickCount))
    }

    public func sendLeftDown() {
        sendPacket(.leftDown(seq: nextSeq()))
    }

    public func sendLeftUp() {
        sendPacket(.leftUp(seq: nextSeq()))
    }

    public func sendScroll(dx: Float, dy: Float, phase: UInt8 = 1) {
        let sign: Float = naturalScroll ? 1.0 : -1.0
        sendPacket(.scroll(seq: nextSeq(), dx: dx * sign, dy: dy * sign, phase: phase))
    }

    public func sendPinchZoom(scaleDelta: Float) {
        sendPacket(.pinchZoom(seq: nextSeq(), scaleDelta: scaleDelta))
    }

    public func sendKeyShortcut(macKeyCode: UInt16, modifiers: MacKeyModifiers = []) {
        let mask = modifiers.rawValue
        sendPacket(.keyEvent(seq: nextSeq(), macKeyCode: macKeyCode, modifiersMask: mask, isDown: true))
        sendPacket(.keyEvent(seq: nextSeq(), macKeyCode: macKeyCode, modifiersMask: mask, isDown: false))
    }

    public func sendUnicodeText(_ text: String) {
        guard !text.isEmpty else { return }
        sendPacket(.unicodeText(seq: nextSeq(), text: text))
    }

    public func sendMediaKey(_ nxKeyType: UInt16) {
        sendPacket(.mediaKey(seq: nextSeq(), nxKeyType: nxKeyType))
    }

    public func handle(envelope: RawWireEnvelope) async {
        guard envelope.type == .trackpadStatus,
              let status = try? envelope.decodePayload(TrackpadStatusPayload.self) else { return }
        macAccessibilityGranted = status.accessibilityGranted
        guidanceMessage = status.guidanceMessage
        if let rtt = status.lastRttMs {
            lastRttMs = rtt
        }
        if status.udpPort > 1024 && status.udpPort <= 65535 {
            targetPort = UInt16(status.udpPort)
        }
    }

    private func nextSeq() -> Int32 {
        seqCounter &+= 1
        return seqCounter
    }

    private func openUdpSocketIfPossible() {
        udpConnection?.cancel()
        udpConnection = nil
        udpReady = false
        guard let host = targetHost, !host.isEmpty,
              let nwPort = NWEndpoint.Port(rawValue: targetPort) else { return }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.udpReady = true
                    self.receivePongLoop(on: conn)
                case .failed, .cancelled:
                    self.udpReady = false
                default:
                    break
                }
            }
        }
        conn.start(queue: udpQueue)
        self.udpConnection = conn
    }

    private nonisolated func receivePongLoop(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil else { return }
            if let data,
               let packet = TrackpadBinaryCodec.decode(data),
               case .heartbeatPong(_, let echoTs) = packet {
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                let rtt = max(1, Int(nowMs - echoTs))
                Task { @MainActor [weak self] in
                    self?.lastRttMs = rtt
                }
            }
            self.receivePongLoop(on: conn)
        }
    }

    private func startHeartbeatLoop() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let self, !Task.isCancelled, self.isSessionActive else { break }
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                self.sendPacket(.heartbeatPing(seq: self.nextSeq(), timestampMs: nowMs))
            }
        }
    }

    private func sendPacket(_ packet: TrackpadPacket) {
        let encoded = TrackpadBinaryCodec.encode(packet)
        if udpReady, let conn = udpConnection {
            conn.send(content: encoded, completion: .contentProcessed { _ in })
        } else {
            let fallback = TrackpadPacketFallbackPayload(
                binaryBase64: encoded.base64EncodedString(),
                seq: Int(seqCounter)
            )
            Task {
                try? await router?.send(type: .trackpadPacket, payload: fallback, toDeviceId: nil)
            }
        }
    }
}
