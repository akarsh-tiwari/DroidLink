// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import Foundation

#if os(macOS)
#if canImport(AppKit)
import AppKit
#endif
#if canImport(ApplicationServices)
import ApplicationServices
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import SwiftUI

/// Modifier bitmask shared between macOS `UniversalControlManager` and Android `UniversalControlReceiver`.
public struct UniversalControlModifierMask: OptionSet, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let shift = UniversalControlModifierMask(rawValue: 1 << 0)
    public static let control = UniversalControlModifierMask(rawValue: 1 << 1)
    public static let option = UniversalControlModifierMask(rawValue: 1 << 2)
    public static let command = UniversalControlModifierMask(rawValue: 1 << 3)

    #if canImport(CoreGraphics)
    public static func from(cgFlags: CGEventFlags) -> UniversalControlModifierMask {
        var mask: UniversalControlModifierMask = []
        if cgFlags.contains(.maskShift) { mask.insert(.shift) }
        if cgFlags.contains(.maskControl) { mask.insert(.control) }
        if cgFlags.contains(.maskAlternate) { mask.insert(.option) }
        if cgFlags.contains(.maskCommand) { mask.insert(.command) }
        return mask
    }
    #endif
}

/// Deterministic screen-edge transition result emitted by `UniversalControlEdgeEngine`.
public enum UniversalControlTransition: Equatable, Sendable {
    case entered(sessionId: String, edge: DisplayArrangementEdge, normPosition: Double)
    case exited(sessionId: String, edge: DisplayArrangementEdge, normPosition: Double, reason: String)
}

/// Pure, hardware-independent state machine governing Universal Control edge detection,
/// coordinate clamping, return placement, and the global `Ctrl+Option+Esc` safety release hotkey.
public struct UniversalControlEdgeEngine: Equatable, Sendable {
    /// macOS virtual key code for the Escape key (`kVK_Escape`).
    public static let escapeVirtualKeyCode: Int = 53

    public var arrangedEdge: DisplayArrangementEdge
    public var edgeThresholdPoints: Double
    public var pushPressureRequired: Double
    public var cursorSpeedScale: Double

    public private(set) var isCaptured: Bool = false
    public private(set) var activeSessionId: String?
    public private(set) var accumulatedPush: Double = 0
    public private(set) var lastNormPosition: Double = 0.5

    public init(
        arrangedEdge: DisplayArrangementEdge = .right,
        edgeThresholdPoints: Double = 2.0,
        pushPressureRequired: Double = 16.0,
        cursorSpeedScale: Double = 1.0
    ) {
        self.arrangedEdge = arrangedEdge
        self.edgeThresholdPoints = max(0.5, edgeThresholdPoints)
        self.pushPressureRequired = max(1.0, pushPressureRequired)
        self.cursorSpeedScale = max(0.25, min(3.0, cursorSpeedScale))
    }

    public static func clampNormalized(_ value: Double) -> Double {
        guard value.isFinite else { return 0.5 }
        return min(1.0, max(0.0, value))
    }

    public static func oppositeEdge(of edge: DisplayArrangementEdge) -> DisplayArrangementEdge {
        switch edge {
        case .left: return .right
        case .right: return .left
        case .top: return .bottom
        case .bottom: return .top
        }
    }

    /// Global safety escape hotkey: `Ctrl+Option+Esc` immediately releases remote capture back to macOS.
    public static func isEscapeHotkey(keyCode: Int, modifiers: UniversalControlModifierMask) -> Bool {
        keyCode == escapeVirtualKeyCode && modifiers.contains(.control) && modifiers.contains(.option)
    }

    /// Evaluates a macOS pointer sample in CoreGraphics screen coordinates (top-left origin).
    /// Returns `.entered` once the cursor pushes past the configured edge by `pushPressureRequired`.
    public mutating func evaluateLocalPointer(
        point: CGPoint,
        deltaX: Double,
        deltaY: Double,
        screenBounds: CGRect,
        sessionIdFactory: () -> String = { UUID().uuidString }
    ) -> UniversalControlTransition? {
        guard !isCaptured, screenBounds.width > 0, screenBounds.height > 0 else {
            return nil
        }

        let pushingAcross: Bool
        let pushMagnitude: Double
        let rawNorm: Double

        switch arrangedEdge {
        case .right:
            pushingAcross = Double(point.x) >= Double(screenBounds.maxX) - edgeThresholdPoints && deltaX > 0
            pushMagnitude = max(0, deltaX)
            rawNorm = (Double(point.y) - Double(screenBounds.minY)) / Double(screenBounds.height)
        case .left:
            pushingAcross = Double(point.x) <= Double(screenBounds.minX) + edgeThresholdPoints && deltaX < 0
            pushMagnitude = max(0, -deltaX)
            rawNorm = (Double(point.y) - Double(screenBounds.minY)) / Double(screenBounds.height)
        case .bottom:
            pushingAcross = Double(point.y) >= Double(screenBounds.maxY) - edgeThresholdPoints && deltaY > 0
            pushMagnitude = max(0, deltaY)
            rawNorm = (Double(point.x) - Double(screenBounds.minX)) / Double(screenBounds.width)
        case .top:
            pushingAcross = Double(point.y) <= Double(screenBounds.minY) + edgeThresholdPoints && deltaY < 0
            pushMagnitude = max(0, -deltaY)
            rawNorm = (Double(point.x) - Double(screenBounds.minX)) / Double(screenBounds.width)
        }

        guard pushingAcross else {
            accumulatedPush = 0
            return nil
        }

        accumulatedPush += max(1.0, pushMagnitude)
        let norm = Self.clampNormalized(rawNorm)
        lastNormPosition = norm

        guard accumulatedPush >= pushPressureRequired else {
            return nil
        }

        let sessionId = sessionIdFactory()
        isCaptured = true
        activeSessionId = sessionId
        accumulatedPush = 0
        return .entered(sessionId: sessionId, edge: arrangedEdge, normPosition: norm)
    }

    /// Releases capture back to macOS (escape hotkey, remote edge exit, disconnect, or manual stop).
    public mutating func release(
        reason: String,
        normPosition: Double? = nil
    ) -> UniversalControlTransition? {
        guard isCaptured else {
            accumulatedPush = 0
            activeSessionId = nil
            return nil
        }
        let sessionId = activeSessionId ?? UUID().uuidString
        let norm = Self.clampNormalized(normPosition ?? lastNormPosition)
        isCaptured = false
        activeSessionId = nil
        accumulatedPush = 0
        lastNormPosition = norm
        return .exited(sessionId: sessionId, edge: arrangedEdge, normPosition: norm, reason: reason)
    }

    /// Computes a clamped macOS cursor restoration point inside `screenBounds` when returning from a peer.
    public static func returnCursorPoint(
        edge: DisplayArrangementEdge,
        normPosition: Double,
        screenBounds: CGRect,
        inset: Double = 14.0
    ) -> CGPoint {
        guard screenBounds.width > 0, screenBounds.height > 0 else { return .zero }
        let norm = clampNormalized(normPosition)
        let safeInsetX = min(inset, Double(screenBounds.width) * 0.25)
        let safeInsetY = min(inset, Double(screenBounds.height) * 0.25)

        let rawX: Double
        let rawY: Double
        switch edge {
        case .right:
            rawX = Double(screenBounds.maxX) - safeInsetX
            rawY = Double(screenBounds.minY) + norm * Double(screenBounds.height)
        case .left:
            rawX = Double(screenBounds.minX) + safeInsetX
            rawY = Double(screenBounds.minY) + norm * Double(screenBounds.height)
        case .bottom:
            rawX = Double(screenBounds.minX) + norm * Double(screenBounds.width)
            rawY = Double(screenBounds.maxY) - safeInsetY
        case .top:
            rawX = Double(screenBounds.minX) + norm * Double(screenBounds.width)
            rawY = Double(screenBounds.minY) + safeInsetY
        }

        let clampedX = min(Double(screenBounds.maxX) - 1.0, max(Double(screenBounds.minX), rawX))
        let clampedY = min(Double(screenBounds.maxY) - 1.0, max(Double(screenBounds.minY), rawY))
        return CGPoint(x: clampedX, y: clampedY)
    }
}

/// Thread-safe bridge passed via `userInfo` into the C `CGEventTap` callback without violating Swift 6 isolation.
private final class UniversalControlEventTapBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: UniversalControlEdgeEngine
    private var seq: UInt32 = 0
    private var cursorHidden: Bool = false
    var eventTap: CFMachPort?

    var onTransition: (@Sendable (UniversalControlTransition) -> Void)?
    var onForwardInput: (@Sendable (UcInputPayload) -> Void)?

    init(engine: UniversalControlEdgeEngine) {
        self.engine = engine
    }

    func updateConfiguration(edge: DisplayArrangementEdge, speedScale: Double) {
        lock.lock()
        engine.arrangedEdge = edge
        engine.cursorSpeedScale = max(0.25, min(3.0, speedScale))
        lock.unlock()
    }

    func forceRelease(reason: String, normPosition: Double? = nil) -> UniversalControlTransition? {
        lock.lock()
        let transition = engine.release(reason: reason, normPosition: normPosition)
        let shouldRestore = cursorHidden
        cursorHidden = false
        lock.unlock()

        if shouldRestore {
            restoreLocalCursor(for: transition)
        }
        return transition
    }

    func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        let currentlyCaptured = engine.isCaptured
        lock.unlock()

        if !currentlyCaptured {
            guard type == .mouseMoved || type == .leftMouseDragged || type == .rightMouseDragged else {
                return Unmanaged.passUnretained(event)
            }
            let dx = event.getDoubleValueField(.mouseEventDeltaX)
            let dy = event.getDoubleValueField(.mouseEventDeltaY)
            let point = event.location
            let bounds = CGDisplayBounds(CGMainDisplayID())

            lock.lock()
            let transition = engine.evaluateLocalPointer(
                point: point,
                deltaX: dx,
                deltaY: dy,
                screenBounds: bounds
            )
            if case .entered = transition {
                seq = 0
                cursorHidden = true
            }
            lock.unlock()

            if let transition, case .entered = transition {
                CGAssociateMouseAndMouseCursorPosition(boolean_t(0))
                CGDisplayHideCursor(CGMainDisplayID())
                onTransition?(transition)
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        // Captured mode: intercept global safety escape hotkey (`Ctrl+Option+Esc`) first.
        if type == .keyDown {
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            let modifiers = UniversalControlModifierMask.from(cgFlags: event.flags)
            if UniversalControlEdgeEngine.isEscapeHotkey(keyCode: keyCode, modifiers: modifiers) {
                if let exitTransition = forceRelease(reason: "escape_hotkey") {
                    onTransition?(exitTransition)
                }
                return nil
            }
        }

        if let inputPayload = buildInputPayload(type: type, event: event) {
            onForwardInput?(inputPayload)
        }

        // Suppress local macOS pointer/keyboard dispatch while remote device owns focus.
        return nil
    }

    private func buildInputPayload(type: CGEventType, event: CGEvent) -> UcInputPayload? {
        lock.lock()
        guard let sessionId = engine.activeSessionId else {
            lock.unlock()
            return nil
        }
        seq &+= 1
        let currentSeq = seq
        let speedScale = engine.cursorSpeedScale
        lock.unlock()

        let modifiers = UniversalControlModifierMask.from(cgFlags: event.flags).rawValue

        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let dx = event.getDoubleValueField(.mouseEventDeltaX) * speedScale
            let dy = event.getDoubleValueField(.mouseEventDeltaY) * speedScale
            guard dx != 0 || dy != 0 else { return nil }
            return UcInputPayload(
                sessionId: sessionId,
                seq: currentSeq,
                eventKind: "move",
                dx: dx,
                dy: dy,
                modifiersMask: modifiers
            )

        case .leftMouseDown:
            return UcInputPayload(sessionId: sessionId, seq: currentSeq, eventKind: "mouse_down", button: 0, modifiersMask: modifiers)
        case .leftMouseUp:
            return UcInputPayload(sessionId: sessionId, seq: currentSeq, eventKind: "mouse_up", button: 0, modifiersMask: modifiers)
        case .rightMouseDown:
            return UcInputPayload(sessionId: sessionId, seq: currentSeq, eventKind: "mouse_down", button: 1, modifiersMask: modifiers)
        case .rightMouseUp:
            return UcInputPayload(sessionId: sessionId, seq: currentSeq, eventKind: "mouse_up", button: 1, modifiersMask: modifiers)
        case .otherMouseDown:
            return UcInputPayload(sessionId: sessionId, seq: currentSeq, eventKind: "mouse_down", button: 2, modifiersMask: modifiers)
        case .otherMouseUp:
            return UcInputPayload(sessionId: sessionId, seq: currentSeq, eventKind: "mouse_up", button: 2, modifiersMask: modifiers)

        case .scrollWheel:
            let dy = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            let dx = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
            return UcInputPayload(
                sessionId: sessionId,
                seq: currentSeq,
                eventKind: "scroll",
                dx: dx,
                dy: dy,
                modifiersMask: modifiers
            )

        case .keyDown, .keyUp:
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            var unicodeLength = 0
            var chars = [UniChar](repeating: 0, count: 8)
            event.keyboardGetUnicodeString(maxStringLength: chars.count, actualStringLength: &unicodeLength, unicodeString: &chars)
            let text: String? = unicodeLength > 0 ? String(utf16CodeUnits: Array(chars.prefix(unicodeLength)), count: unicodeLength) : nil
            return UcInputPayload(
                sessionId: sessionId,
                seq: currentSeq,
                eventKind: type == .keyDown ? "key_down" : "key_up",
                keyCode: keyCode,
                modifiersMask: modifiers,
                text: text
            )

        default:
            return nil
        }
    }

    private func restoreLocalCursor(for transition: UniversalControlTransition?) {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        if case .exited(_, let edge, let normPosition, _) = transition {
            let returnPoint = UniversalControlEdgeEngine.returnCursorPoint(
                edge: edge,
                normPosition: normPosition,
                screenBounds: bounds
            )
            CGWarpMouseCursorPosition(returnPoint)
        }
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        CGDisplayShowCursor(CGMainDisplayID())
    }
}

private func universalControlEventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let bridge = Unmanaged<UniversalControlEventTapBridge>.fromOpaque(userInfo).takeUnretainedValue()
    return bridge.handleTapEvent(type: type, event: event)
}

/// `[FEAT-4]` Universal Control / Edge-Cursor Flow manager on macOS.
/// Uses an event-driven `CGEventTap` (0% idle polling) to glide the Mac pointer & keyboard
/// smoothly onto an adjacent Android or iPad device over mTLS (`uc_edge_enter`, `uc_input`, `uc_edge_exit`),
/// with automatic cross-edge clipboard handoff and an instant `Ctrl+Option+Esc` safety escape hotkey.
@MainActor
public final class UniversalControlManager: ObservableObject, DroidLinkFeatureModule {
    @Published public var isEnabled: Bool = false
    @Published public var arrangedEdge: DisplayArrangementEdge = .right {
        didSet {
            tapBridge.updateConfiguration(edge: arrangedEdge, speedScale: cursorSpeedScale)
        }
    }
    @Published public var cursorSpeedScale: Double = 1.0 {
        didSet {
            tapBridge.updateConfiguration(edge: arrangedEdge, speedScale: cursorSpeedScale)
        }
    }
    @Published public private(set) var isCapturingRemote: Bool = false
    @Published public private(set) var isEventTapActive: Bool = false
    @Published public private(set) var accessibilityGranted: Bool = false
    @Published public private(set) var activeSessionId: String?
    @Published public private(set) var lastEventSummary: String = "Standby · ⌃⌥Esc releases cursor"
    @Published public private(set) var statusError: String?

    public let handledTypes: Set<MessageType> = [
        .ucEdgeEnter,
        .ucEdgeExit,
        .ucState
    ]

    public var targetDeviceIdProvider: (@MainActor () -> String?)?
    public var onCrossEdgeClipboardHandoff: (@MainActor (_ enteringRemote: Bool) -> Void)?

    private weak var router: DroidLinkTransportRouter?
    private let tapBridge: UniversalControlEventTapBridge
    private nonisolated(unsafe) var runLoopSource: CFRunLoopSource?
    private nonisolated(unsafe) var eventTap: CFMachPort?
    private nonisolated(unsafe) var retainedBridgePointer: UnsafeMutableRawPointer?

    public init(
        router: DroidLinkTransportRouter? = nil,
        arrangedEdge: DisplayArrangementEdge = .right
    ) {
        self.router = router
        self.arrangedEdge = arrangedEdge
        self.tapBridge = UniversalControlEventTapBridge(
            engine: UniversalControlEdgeEngine(arrangedEdge: arrangedEdge)
        )
        wireBridgeCallbacks()
        refreshAccessibilityPermission(prompt: false)
    }

    deinit {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let ptr = retainedBridgePointer {
            Unmanaged<UniversalControlEventTapBridge>.fromOpaque(ptr).release()
        }
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    @discardableResult
    public func refreshAccessibilityPermission(prompt: Bool = false) -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: prompt] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        accessibilityGranted = trusted
        return trusted
    }

    public func setEnabled(_ enabled: Bool, promptForPermission: Bool = false) {
        if enabled {
            start(promptForPermission: promptForPermission)
        } else {
            stop(notifyPeer: true)
        }
    }

    public func start(promptForPermission: Bool = false) {
        isEnabled = true
        statusError = nil
        guard refreshAccessibilityPermission(prompt: promptForPermission) else {
            statusError = "Grant Accessibility permission in System Settings → Privacy & Security → Accessibility to enable Universal Control."
            lastEventSummary = "Accessibility permission required"
            isEventTapActive = false
            return
        }
        guard eventTap == nil else {
            isEventTapActive = true
            return
        }

        let maskBits: UInt64 =
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue)

        let bridgePtr = Unmanaged.passRetained(tapBridge).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(maskBits),
            callback: universalControlEventTapCallback,
            userInfo: bridgePtr
        ) else {
            Unmanaged<UniversalControlEventTapBridge>.fromOpaque(bridgePtr).release()
            statusError = "Unable to install macOS CGEventTap. Verify Accessibility & Input Monitoring permissions."
            lastEventSummary = "Event tap unavailable"
            isEventTapActive = false
            return
        }

        retainedBridgePointer = bridgePtr
        eventTap = tap
        tapBridge.eventTap = tap

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        isEventTapActive = true
        lastEventSummary = "Edge active (\(arrangedEdge.rawValue.capitalized)) · ⌃⌥Esc to release"
    }

    public func stop(notifyPeer: Bool = true) {
        releaseCapture(reason: "user_stop", notifyPeer: notifyPeer)
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
            tapBridge.eventTap = nil
        }
        if let ptr = retainedBridgePointer {
            Unmanaged<UniversalControlEventTapBridge>.fromOpaque(ptr).release()
            retainedBridgePointer = nil
        }
        isEventTapActive = false
        isEnabled = false
        lastEventSummary = "Standby · ⌃⌥Esc releases cursor"
    }

    public func releaseCapture(reason: String, normPosition: Double? = nil, notifyPeer: Bool = true) {
        let transition = tapBridge.forceRelease(reason: reason, normPosition: normPosition)
        isCapturingRemote = false
        activeSessionId = nil
        if let transition, case .exited(let sessionId, let edge, let norm, let exitReason) = transition {
            lastEventSummary = "Returned to Mac (\(exitReason))"
            if notifyPeer {
                sendEdgeExit(sessionId: sessionId, edge: edge, normPosition: norm, reason: exitReason)
                sendState(sessionId: sessionId, active: false, focusedDeviceId: router?.localDeviceId ?? "mac")
            }
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .ucEdgeExit:
            guard let exit = try? envelope.decodePayload(UcEdgeExitPayload.self) else { return }
            let transition = tapBridge.forceRelease(reason: exit.reason ?? "return_edge", normPosition: exit.normPosition)
            isCapturingRemote = false
            activeSessionId = nil
            if transition != nil {
                lastEventSummary = "Cursor returned from peer (\(exit.reason ?? "edge"))"
                onCrossEdgeClipboardHandoff?(false)
                sendState(sessionId: exit.sessionId, active: false, focusedDeviceId: router?.localDeviceId ?? "mac")
            }

        case .ucState:
            guard let state = try? envelope.decodePayload(UcStatePayload.self) else { return }
            if !state.active && isCapturingRemote {
                _ = tapBridge.forceRelease(reason: "peer_inactive")
                isCapturingRemote = false
                activeSessionId = nil
                lastEventSummary = "Peer released Universal Control"
            }

        case .ucEdgeEnter:
            if let enter = try? envelope.decodePayload(UcEdgeEnterPayload.self) {
                lastEventSummary = "Peer signaled entry on \(enter.edge.rawValue) edge"
            }

        default:
            break
        }
    }

    private func wireBridgeCallbacks() {
        tapBridge.onTransition = { [weak self] transition in
            Task { @MainActor [weak self] in
                self?.handleLocalTransition(transition)
            }
        }
        tapBridge.onForwardInput = { [weak self] input in
            Task { @MainActor [weak self] in
                self?.forwardInputToPeer(input)
            }
        }
    }

    private func handleLocalTransition(_ transition: UniversalControlTransition) {
        switch transition {
        case .entered(let sessionId, let edge, let normPosition):
            guard let targetId = targetDeviceIdProvider?(), !targetId.isEmpty else {
                _ = tapBridge.forceRelease(reason: "no_peer")
                isCapturingRemote = false
                activeSessionId = nil
                lastEventSummary = "No connected peer for Universal Control"
                return
            }
            isCapturingRemote = true
            activeSessionId = sessionId
            lastEventSummary = "Controlling peer · ⌃⌥Esc to return"
            onCrossEdgeClipboardHandoff?(true)

            let enterPayload = UcEdgeEnterPayload(
                sessionId: sessionId,
                edge: edge,
                normPosition: normPosition,
                sourcePlatform: DroidLinkPlatform.macos.rawValue,
                targetDeviceId: targetId,
                cursorSpeedScale: cursorSpeedScale
            )
            Task { [weak self] in
                guard let self, let router = self.router else { return }
                try? await router.send(type: .ucEdgeEnter, payload: enterPayload, toDeviceId: targetId)
            }
            sendState(sessionId: sessionId, active: true, focusedDeviceId: targetId)

        case .exited(let sessionId, let edge, let normPosition, let reason):
            isCapturingRemote = false
            activeSessionId = nil
            lastEventSummary = "Released (\(reason))"
            sendEdgeExit(sessionId: sessionId, edge: edge, normPosition: normPosition, reason: reason)
            sendState(sessionId: sessionId, active: false, focusedDeviceId: router?.localDeviceId ?? "mac")
        }
    }

    private func forwardInputToPeer(_ input: UcInputPayload) {
        let targetId = targetDeviceIdProvider?()
        Task { [weak self] in
            guard let self, let router = self.router else { return }
            try? await router.send(type: .ucInput, payload: input, toDeviceId: targetId)
        }
    }

    private func sendEdgeExit(sessionId: String, edge: DisplayArrangementEdge, normPosition: Double, reason: String) {
        let targetId = targetDeviceIdProvider?()
        let payload = UcEdgeExitPayload(
            sessionId: sessionId,
            edge: edge,
            normPosition: normPosition,
            reason: reason
        )
        Task { [weak self] in
            guard let self, let router = self.router else { return }
            try? await router.send(type: .ucEdgeExit, payload: payload, toDeviceId: targetId)
        }
    }

    private func sendState(sessionId: String, active: Bool, focusedDeviceId: String) {
        let targetId = targetDeviceIdProvider?()
        let payload = UcStatePayload(
            sessionId: sessionId,
            active: active,
            focusedDeviceId: focusedDeviceId,
            arrangedEdge: arrangedEdge
        )
        Task { [weak self] in
            guard let self, let router = self.router else { return }
            try? await router.send(type: .ucState, payload: payload, toDeviceId: targetId)
        }
    }
}
#endif
