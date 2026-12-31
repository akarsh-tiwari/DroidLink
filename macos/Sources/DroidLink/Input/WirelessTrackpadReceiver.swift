import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Network
import SwiftUI

/// High-frequency, sub-15ms macOS receiver for Android Wireless Trackpad & Keyboard (#6).
///
/// Accepts compact binary packets over UDP (`DroidLinkPorts.trackpadUdpPort = 47928`)
/// and WebSocket fallback (`trackpad_packet`), injecting native macOS pointer, scroll,
/// drag-and-drop, pinch-to-zoom, Unicode keyboard, and NX media key events via `CGEvent`.
@MainActor
public final class WirelessTrackpadReceiver: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var isListening: Bool = false
    @Published public private(set) var accessibilityGranted: Bool = false
    @Published public private(set) var packetsProcessed: UInt64 = 0
    @Published public private(set) var isDragging: Bool = false
    @Published public private(set) var lastEventSummary: String = "Idle"

    public let handledTypes: Set<MessageType> = [
        .trackpadStart,
        .trackpadStop,
        .trackpadPacket
    ]

    private weak var router: DroidLinkTransportRouter?
    private var udpListener: NWListener?
    private var listenerGeneration: Int = 0
    private let ioQueue = DispatchQueue(label: "com.droidlink.macos.trackpad", qos: .userInteractive)
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    private nonisolated(unsafe) var pinchAccumulator: Float = 0
    private nonisolated(unsafe) var dragActive: Bool = false
    private var lastRequesterDeviceId: String?
    private var lastAccessibilityGuidanceSentAt: Date = .distantPast
    private let port: UInt16
    private let accessibilityChecker: @Sendable () -> Bool
    private let customEventInjector: (@Sendable (TrackpadPacket) -> Void)?

    public init(
        router: DroidLinkTransportRouter? = nil,
        port: UInt16 = DroidLinkPorts.trackpadUdpPort,
        accessibilityChecker: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        customEventInjector: (@Sendable (TrackpadPacket) -> Void)? = nil
    ) {
        self.router = router
        self.port = port
        self.accessibilityChecker = accessibilityChecker
        self.customEventInjector = customEventInjector
        refreshAccessibilityStatus()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    @discardableResult
    public func refreshAccessibilityStatus() -> Bool {
        let trusted = accessibilityChecker()
        accessibilityGranted = trusted
        if trusted && lastEventSummary == "Accessibility permission required" {
            lastEventSummary = "Ready"
        }
        return trusted
    }

    /// Prompts macOS Accessibility approval dialog and opens System Settings → Privacy & Security → Accessibility.
    public func requestAccessibilityPermissionGuided() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)
        accessibilityGranted = trusted
        if !trusted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public func start() {
        refreshAccessibilityStatus()
        guard udpListener == nil, let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        do {
            let params = NWParameters.udp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: nwPort)
            listenerGeneration &+= 1
            let generation = listenerGeneration
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self, self.listenerGeneration == generation else { return }
                    switch state {
                    case .ready:
                        self.isListening = true
                    case .failed(let err):
                        NSLog("[DroidLink][Trackpad] UDP listener on \(self.port) failed: \(err.localizedDescription)")
                        self.isListening = false
                        self.udpListener?.cancel()
                        self.udpListener = nil
                    case .cancelled:
                        self.isListening = false
                        self.udpListener = nil
                    default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.attachUdpConnection(connection)
            }
            udpListener = listener
            listener.start(queue: ioQueue)
        } catch {
            isListening = false
            NSLog("[DroidLink][Trackpad] Failed to bind UDP port \(port): \(error.localizedDescription)")
        }
    }

    public func stop() {
        listenerGeneration &+= 1
        udpListener?.cancel()
        udpListener = nil
        activeConnections.values.forEach { $0.cancel() }
        activeConnections.removeAll()
        isListening = false
        dragActive = false
        isDragging = false
    }

    private nonisolated func attachUdpConnection(_ connection: NWConnection) {
        let connId = ObjectIdentifier(connection)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                Task { @MainActor [weak self] in
                    self?.activeConnections.removeValue(forKey: connId)
                }
            default:
                break
            }
        }
        connection.start(queue: ioQueue)
        Task { @MainActor [weak self] in
            self?.activeConnections[connId] = connection
        }
        receiveNextDatagram(on: connection, connId: connId)
    }

    private nonisolated func receiveNextDatagram(on connection: NWConnection, connId: ObjectIdentifier) {
        connection.receiveMessage { [weak self] content, _, _, error in
            guard let self else { return }
            if let data = content, let packet = TrackpadBinaryCodec.decode(data) {
                if case .heartbeatPing(let seq, let ts) = packet {
                    let pong = TrackpadBinaryCodec.encode(.heartbeatPong(seq: seq, echoTimestampMs: ts))
                    connection.send(content: pong, completion: .idempotent)
                } else {
                    self.injectPacket(packet)
                }
            }
            if error == nil {
                self.receiveNextDatagram(on: connection, connId: connId)
            } else {
                connection.cancel()
                Task { @MainActor [weak self] in
                    self?.activeConnections.removeValue(forKey: connId)
                }
            }
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .trackpadStart:
            lastRequesterDeviceId = envelope.deviceId
            start()
            // Wait briefly (up to 250ms) for NWListener to reach .ready so active reflects true UDP state.
            if !isListening && udpListener != nil {
                for _ in 0..<10 where !isListening && udpListener != nil {
                    try? await Task.sleep(nanoseconds: 25_000_000)
                }
            }
            let granted = refreshAccessibilityStatus()
            let guidance = granted ? nil : "Grant Accessibility permission to DroidLink in System Settings → Privacy & Security → Accessibility."
            if !granted {
                lastAccessibilityGuidanceSentAt = Date()
            }
            try? await router?.send(
                type: .trackpadStatus,
                payload: TrackpadStatusPayload(
                    active: isListening,
                    accessibilityGranted: granted,
                    udpPort: Int(port),
                    guidanceMessage: guidance
                ),
                toDeviceId: envelope.deviceId
            )

        case .trackpadStop:
            dragActive = false
            isDragging = false
            lastEventSummary = "Session ended"

        case .trackpadPacket:
            lastRequesterDeviceId = envelope.deviceId
            if let fallback = try? envelope.decodePayload(TrackpadPacketFallbackPayload.self),
               let raw = Data(base64Encoded: fallback.binaryBase64),
               let packet = TrackpadBinaryCodec.decode(raw) {
                if case .heartbeatPing = packet {
                    // Heartbeat over WebSocket fallback (e.g. USB or firewalled LAN): report current status.
                    let granted = refreshAccessibilityStatus()
                    if !granted {
                        notifyAccessibilityRequiredThrottled()
                    }
                    return
                }
                injectPacket(packet)
            }

        default:
            break
        }
    }

    // MARK: - Native CGEvent Injection

    private func notifyAccessibilityRequiredThrottled() {
        accessibilityGranted = false
        lastEventSummary = "Accessibility permission required"
        let now = Date()
        guard now.timeIntervalSince(lastAccessibilityGuidanceSentAt) >= 5.0 else { return }
        lastAccessibilityGuidanceSentAt = now
        let targetDeviceId = lastRequesterDeviceId
        let activeRouter = router
        let listening = isListening
        let udpPort = Int(port)
        Task {
            try? await activeRouter?.send(
                type: .trackpadStatus,
                payload: TrackpadStatusPayload(
                    active: listening,
                    accessibilityGranted: false,
                    udpPort: udpPort,
                    guidanceMessage: "Grant Accessibility permission to DroidLink in System Settings → Privacy & Security → Accessibility."
                ),
                toDeviceId: targetDeviceId
            )
        }
    }

    private nonisolated func summaryLabel(for packet: TrackpadPacket) -> String {
        switch packet {
        case .move: return dragActive ? "Drag Move" : "Cursor Move"
        case .leftClick(_, let clicks): return clicks > 1 ? "Double Click" : "Left Click"
        case .rightClick: return "Right Click"
        case .leftDown: return "Drag Start"
        case .leftUp: return "Drag Drop"
        case .scroll: return "Scroll"
        case .pinchZoom: return "Pinch Zoom"
        case .keyEvent: return "Key Combo"
        case .unicodeText: return "Keyboard Text"
        case .mediaKey: return "Media Key"
        case .heartbeatPing, .heartbeatPong: return "Heartbeat"
        }
    }

    private nonisolated func injectPacket(_ packet: TrackpadPacket) {
        guard accessibilityChecker() else {
            Task { @MainActor [weak self] in
                self?.notifyAccessibilityRequiredThrottled()
            }
            return
        }

        if let customEventInjector {
            if case .leftDown = packet {
                dragActive = true
                Task { @MainActor [weak self] in self?.isDragging = true }
            } else if case .leftUp = packet {
                dragActive = false
                Task { @MainActor [weak self] in self?.isDragging = false }
            }
            customEventInjector(packet)
            let summary = summaryLabel(for: packet)
            Task { @MainActor [weak self] in
                self?.accessibilityGranted = true
                self?.packetsProcessed += 1
                self?.lastEventSummary = summary
            }
            return
        }

        switch packet {
        case .move(_, let dx, let dy, _):
            let current = currentCursorLocation()
            let target = clampToDisplays(CGPoint(x: current.x + CGFloat(dx), y: current.y + CGFloat(dy)))
            let isDrag = dragActive
            let eventType: CGEventType = isDrag ? .leftMouseDragged : .mouseMoved
            let button: CGMouseButton = .left
            if let ev = CGEvent(mouseEventSource: nil, mouseType: eventType, mouseCursorPosition: target, mouseButton: button) {
                ev.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
                ev.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
                ev.post(tap: .cghidEventTap)
            }

        case .leftClick(_, let clicks):
            let loc = currentCursorLocation()
            for idx in 1...Int64(max(1, clicks)) {
                if let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: loc, mouseButton: .left),
                   let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: loc, mouseButton: .left) {
                    down.setIntegerValueField(.mouseEventClickState, value: idx)
                    up.setIntegerValueField(.mouseEventClickState, value: idx)
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                }
            }

        case .rightClick(_, let clicks):
            let loc = currentCursorLocation()
            for idx in 1...Int64(max(1, clicks)) {
                if let down = CGEvent(mouseEventSource: nil, mouseType: .rightMouseDown, mouseCursorPosition: loc, mouseButton: .right),
                   let up = CGEvent(mouseEventSource: nil, mouseType: .rightMouseUp, mouseCursorPosition: loc, mouseButton: .right) {
                    down.setIntegerValueField(.mouseEventClickState, value: idx)
                    up.setIntegerValueField(.mouseEventClickState, value: idx)
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                }
            }

        case .leftDown:
            dragActive = true
            let loc = currentCursorLocation()
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: loc, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            Task { @MainActor [weak self] in self?.isDragging = true }

        case .leftUp:
            dragActive = false
            let loc = currentCursorLocation()
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: loc, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            Task { @MainActor [weak self] in self?.isDragging = false }

        case .scroll(_, let dx, let dy, _):
            if let ev = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 2,
                wheel1: Int32(dy.rounded()),
                wheel2: Int32(dx.rounded()),
                wheel3: 0
            ) {
                ev.post(tap: .cghidEventTap)
            }

        case .pinchZoom(_, let scaleDelta):
            // Accumulate smooth pinch gestures and dispatch Cmd + / Cmd - zoom steps reliably across macOS apps
            pinchAccumulator += scaleDelta
            if pinchAccumulator >= 0.08 {
                pinchAccumulator = 0
                postKey(code: MacKeyCodes.keyPlus, modifiers: .maskCommand, isDown: true)
                postKey(code: MacKeyCodes.keyPlus, modifiers: .maskCommand, isDown: false)
            } else if pinchAccumulator <= -0.08 {
                pinchAccumulator = 0
                postKey(code: MacKeyCodes.keyMinus, modifiers: .maskCommand, isDown: true)
                postKey(code: MacKeyCodes.keyMinus, modifiers: .maskCommand, isDown: false)
            }

        case .keyEvent(_, let keyCode, let modifiersMask, let isDown):
            let flags = cgFlags(from: MacKeyModifiers(rawValue: modifiersMask))
            postKey(code: keyCode, modifiers: flags, isDown: isDown)

        case .unicodeText(_, let text):
            let utf16 = Array(text.utf16)
            guard !utf16.isEmpty else { return }
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                utf16.withUnsafeBufferPointer { buf in
                    down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
                    up.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
                }
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }

        case .mediaKey(_, let nxKey):
            postSystemMediaKey(nxKeyType: nxKey)

        case .heartbeatPing, .heartbeatPong:
            break
        }

        let summary = summaryLabel(for: packet)
        Task { @MainActor [weak self] in
            self?.accessibilityGranted = true
            self?.packetsProcessed += 1
            self?.lastEventSummary = summary
        }
    }

    private nonisolated func postKey(code: UInt16, modifiers: CGEventFlags, isDown: Bool) {
        guard let ev = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: isDown) else { return }
        ev.flags = modifiers
        ev.post(tap: .cghidEventTap)
    }

    private nonisolated func postSystemMediaKey(nxKeyType: UInt16) {
        func send(keyDown: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: keyDown ? 0xa00 : 0xb00)
            let data1 = Int((UInt32(nxKeyType) << 16) | (keyDown ? 0xa00 : 0xb00))
            let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )
            ev?.cgEvent?.post(tap: .cghidEventTap)
        }
        send(keyDown: true)
        send(keyDown: false)
    }

    private nonisolated func cgFlags(from mods: MacKeyModifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if mods.contains(.shift) { flags.insert(.maskShift) }
        if mods.contains(.control) { flags.insert(.maskControl) }
        if mods.contains(.option) { flags.insert(.maskAlternate) }
        if mods.contains(.command) { flags.insert(.maskCommand) }
        return flags
    }

    private nonisolated func currentCursorLocation() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    /// Keeps cursor movement bounded within the union of all active displays (multi-monitor safe).
    private nonisolated func clampToDisplays(_ point: CGPoint) -> CGPoint {
        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &displayCount)
        guard displayCount > 0 else { return point }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        CGGetActiveDisplayList(displayCount, &displays, &displayCount)

        var unionRect = CGRect.null
        for id in displays {
            let bounds = CGDisplayBounds(id)
            if bounds.contains(point) { return point }
            unionRect = unionRect.union(bounds)
        }
        guard !unionRect.isNull else { return point }
        return CGPoint(
            x: min(max(point.x, unionRect.minX), unionRect.maxX - 1),
            y: min(max(point.y, unionRect.minY), unionRect.maxY - 1)
        )
    }
}

public struct WirelessTrackpadStatusView: View {
    @ObservedObject var receiver: WirelessTrackpadReceiver

    public init(receiver: WirelessTrackpadReceiver) {
        self.receiver = receiver
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Wireless Trackpad & Keyboard", systemImage: "cursorarrow.motionlines")
                    .font(.headline)
                Spacer()
                Text(receiver.accessibilityGranted ? "Accessibility Ready" : "Permission Needed")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill((receiver.accessibilityGranted ? Color.green : Color.orange).opacity(0.16)))
                    .foregroundStyle(receiver.accessibilityGranted ? .green : .orange)
            }

            Text("Receives sub-15ms compact binary cursor, smooth scroll, pinch-to-zoom, drag-and-drop, and macOS keyboard shortcuts over UDP port \(DroidLinkPorts.trackpadUdpPort).")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Text(receiver.isListening ? "UDP Active • \(receiver.packetsProcessed) events" : "Receiver Standby")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                if !receiver.accessibilityGranted {
                    Button("Grant Accessibility…") {
                        receiver.requestAccessibilityPermissionGuided()
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button(receiver.isListening ? "Stop Receiver" : "Start Receiver") {
                        receiver.isListening ? receiver.stop() : receiver.start()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
        .onAppear { receiver.refreshAccessibilityStatus() }
    }
}
