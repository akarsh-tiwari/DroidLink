// Built with DroidLink by Vaibhav Tripathi.

import Combine
import DroidLinkCore
import Foundation
import SwiftUI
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
#if canImport(IOKit)
import IOKit
import IOKit.pwr_mgt
#endif
#if canImport(Network)
import Network
#endif
#if canImport(ScreenCaptureKit)
import ScreenCaptureKit
#endif
#if canImport(ServiceManagement)
import ServiceManagement
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

// MARK: - Display Mode & Resolution Presets

public enum MacRemoteDesktopDisplayMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "auto"
    case primary = "primary"
    case virtualHeadless = "virtual_headless"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto (Physical / Headless Mac mini)"
        case .primary: return "Primary Display"
        case .virtualHeadless: return "Virtual Display"
        }
    }

    public static func from(wireName: String) -> MacRemoteDesktopDisplayMode {
        switch wireName.lowercased() {
        case "primary": return .primary
        case "virtual_headless", "virtual": return .virtualHeadless
        default: return .auto
        }
    }
}

public enum MacRemoteDesktopResolutionPreset: String, CaseIterable, Identifiable, Sendable {
    case hd1080p = "1920x1080"
    case qhd1440p = "2560x1440"
    case retina1600p = "2560x1600"
    case uhd4k = "3840x2160"

    public var id: String { rawValue }

    public var width: Int {
        switch self {
        case .hd1080p: return 1920
        case .qhd1440p: return 2560
        case .retina1600p: return 2560
        case .uhd4k: return 3840
        }
    }

    public var height: Int {
        switch self {
        case .hd1080p: return 1080
        case .qhd1440p: return 1440
        case .retina1600p: return 1600
        case .uhd4k: return 2160
        }
    }

    public var label: String {
        switch self {
        case .hd1080p: return "1080p (1920×1080)"
        case .qhd1440p: return "1440p (2560×1440)"
        case .retina1600p: return "Retina (2560×1600)"
        case .uhd4k: return "4K UHD (3840×2160)"
        }
    }
}

// MARK: - Injectable Hardware & OS Protocols

/// Probes physical and logical macOS display topology for headless Mac mini detection.
public protocol DisplayTopologyProbing: Sendable {
    func physicalDisplayIDs() -> [CGDirectDisplayID]
    func mainDisplayID() -> CGDirectDisplayID
    func displayBounds(for displayID: CGDirectDisplayID) -> CGRect
}

/// Default CoreGraphics display topology probe excluding DroidLink virtual displays (`0x444C`)
/// and unbacked `0x0 mm` framebuffers so headless Mac mini systems are detected accurately.
public struct SystemDisplayTopologyProbe: DisplayTopologyProbing {
    public static let droidLinkVirtualVendorID: UInt32 = 0x444C

    public init() {}

    public func physicalDisplayIDs() -> [CGDirectDisplayID] {
        var displayCount: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        let onlineStatus = CGGetOnlineDisplayList(UInt32(ids.count), &ids, &displayCount)
        if onlineStatus != .success || displayCount == 0 {
            let activeStatus = CGGetActiveDisplayList(UInt32(ids.count), &ids, &displayCount)
            guard activeStatus == .success else { return [] }
        }
        return ids.prefix(Int(displayCount)).filter { id in
            guard CGDisplayIsActive(id) != 0 else { return false }
            if CGDisplayVendorNumber(id) == Self.droidLinkVirtualVendorID {
                return false
            }
            let physicalSizeMm = CGDisplayScreenSize(id)
            return physicalSizeMm.width > 0.0 && physicalSizeMm.height > 0.0
        }
    }

    public func mainDisplayID() -> CGDirectDisplayID {
        CGMainDisplayID()
    }

    public func displayBounds(for displayID: CGDirectDisplayID) -> CGRect {
        CGDisplayBounds(displayID)
    }
}

/// Scoped macOS power assertion preventing system/display idle sleep strictly while Remote Desktop is active.
public protocol RemoteDesktopPowerAsserting: Sendable {
    var isAsserted: Bool { get }
    @discardableResult
    func acquire(reason: String) -> Bool
    func release()
}

/// Thread-safe IOKit `IOPMAssertion` wrapper preventing user-idle system & display sleep during an active session.
/// Guarantees immediate release on `release()` and `deinit` to preserve 0% idle battery/CPU discipline.
public final class IOKitRemoteDesktopPowerAssertion: RemoteDesktopPowerAsserting, @unchecked Sendable {
    private let lock = NSLock()
    private var systemAssertionID: IOPMAssertionID = 0
    private var displayAssertionID: IOPMAssertionID = 0
    private var hasSystemAssertion: Bool = false
    private var hasDisplayAssertion: Bool = false

    public init() {}

    deinit {
        release()
    }

    public var isAsserted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hasSystemAssertion || hasDisplayAssertion
    }

    @discardableResult
    public func acquire(reason: String) -> Bool {
        release()
        #if canImport(IOKit)
        var sysID: IOPMAssertionID = 0
        let sysResult = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &sysID
        )

        var dispID: IOPMAssertionID = 0
        let dispResult = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &dispID
        )

        lock.lock()
        if sysResult == kIOReturnSuccess {
            systemAssertionID = sysID
            hasSystemAssertion = true
        }
        if dispResult == kIOReturnSuccess {
            displayAssertionID = dispID
            hasDisplayAssertion = true
        }
        let acquired = hasSystemAssertion || hasDisplayAssertion
        lock.unlock()
        return acquired
        #else
        return false
        #endif
    }

    public func release() {
        lock.lock()
        let sysID = systemAssertionID
        let hadSys = hasSystemAssertion
        let dispID = displayAssertionID
        let hadDisp = hasDisplayAssertion
        systemAssertionID = 0
        displayAssertionID = 0
        hasSystemAssertion = false
        hasDisplayAssertion = false
        lock.unlock()

        #if canImport(IOKit)
        if hadSys {
            _ = IOPMAssertionRelease(sysID)
        }
        if hadDisp {
            _ = IOPMAssertionRelease(dispID)
        }
        #endif
    }
}

/// Pure deterministic coordinate & modifier mapper shared by CoreGraphics input injection and unit tests.
public enum MacRemoteDesktopInputMapper {
    public static func clampPoint(_ point: CGPoint, within bounds: CGRect) -> CGPoint {
        guard bounds.width > 0, bounds.height > 0 else { return point }
        let maxX = max(bounds.minX, bounds.maxX - 1.0)
        let maxY = max(bounds.minY, bounds.maxY - 1.0)
        let clampedX = min(max(point.x, bounds.minX), maxX)
        let clampedY = min(max(point.y, bounds.minY), maxY)
        return CGPoint(x: clampedX, y: clampedY)
    }

    public static func applyRelativeMove(
        from current: CGPoint,
        dx: Double,
        dy: Double,
        within bounds: CGRect
    ) -> CGPoint {
        let safeDx = dx.isFinite ? dx : 0.0
        let safeDy = dy.isFinite ? dy : 0.0
        let raw = CGPoint(x: current.x + CGFloat(safeDx), y: current.y + CGFloat(safeDy))
        return clampPoint(raw, within: bounds)
    }

    public static func projectNormalized(
        normX: Double,
        normY: Double,
        within bounds: CGRect
    ) -> CGPoint {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        let safeX = normX.isFinite ? min(max(normX, 0.0), 1.0) : 0.5
        let safeY = normY.isFinite ? min(max(normY, 0.0), 1.0) : 0.5
        let x = bounds.minX + CGFloat(safeX) * max(0.0, bounds.width - 1.0)
        let y = bounds.minY + CGFloat(safeY) * max(0.0, bounds.height - 1.0)
        return clampPoint(CGPoint(x: x, y: y), within: bounds)
    }

    public static func cgEventFlags(fromModifiersMask mask: UInt32) -> CGEventFlags {
        let mods = MacKeyModifiers(rawValue: mask)
        var flags: CGEventFlags = []
        if mods.contains(.shift) { flags.insert(.maskShift) }
        if mods.contains(.control) { flags.insert(.maskControl) }
        if mods.contains(.option) { flags.insert(.maskAlternate) }
        if mods.contains(.command) { flags.insert(.maskCommand) }
        return flags
    }
}

/// Injectable Remote Desktop HID pointer, touch, scroll, and keyboard injector.
public protocol RemoteDesktopInputInjecting: Sendable {
    func moveRelative(dx: Double, dy: Double, displayBounds: CGRect)
    func moveAbsoluteNormalized(normX: Double, normY: Double, displayBounds: CGRect)
    func mouseDown(button: Int, point: CGPoint?, clickCount: Int)
    func mouseUp(button: Int, point: CGPoint?, clickCount: Int)
    func click(button: Int, point: CGPoint?, clickCount: Int)
    func scroll(dx: Double, dy: Double)
    func keyEvent(macKeyCode: UInt16, modifiersMask: UInt32, isDown: Bool)
    func injectUnicodeText(_ text: String)
}

/// Production CoreGraphics (`CGEvent`) HID injector supporting multi-button clicks, drags,
/// normalized touch projection, pixel scrolling, modifier keys, and Unicode text.
public final class CoreGraphicsRemoteDesktopInputInjector: RemoteDesktopInputInjecting, @unchecked Sendable {
    private let lock = NSLock()
    private var cursorPoint: CGPoint?
    private var pressedButtons: Set<Int> = []

    public init() {}

    public func moveRelative(dx: Double, dy: Double, displayBounds: CGRect) {
        let current = resolveCurrentPoint(defaultBounds: displayBounds)
        let target = MacRemoteDesktopInputMapper.applyRelativeMove(from: current, dx: dx, dy: dy, within: displayBounds)
        postPointerMotion(to: target)
    }

    public func moveAbsoluteNormalized(normX: Double, normY: Double, displayBounds: CGRect) {
        let target = MacRemoteDesktopInputMapper.projectNormalized(normX: normX, normY: normY, within: displayBounds)
        postPointerMotion(to: target)
    }

    public func mouseDown(button: Int, point: CGPoint?, clickCount: Int) {
        let target = resolvedPoint(explicit: point)
        lock.lock()
        cursorPoint = target
        pressedButtons.insert(button)
        lock.unlock()
        postMouseButtonEvent(button: button, point: target, isDown: true, clickCount: max(1, min(clickCount, 3)))
    }

    public func mouseUp(button: Int, point: CGPoint?, clickCount: Int) {
        let target = resolvedPoint(explicit: point)
        lock.lock()
        cursorPoint = target
        pressedButtons.remove(button)
        lock.unlock()
        postMouseButtonEvent(button: button, point: target, isDown: false, clickCount: max(1, min(clickCount, 3)))
    }

    public func click(button: Int, point: CGPoint?, clickCount: Int) {
        let target = resolvedPoint(explicit: point)
        let clampedCount = max(1, min(clickCount, 3))
        lock.lock()
        cursorPoint = target
        lock.unlock()
        for idx in 1...clampedCount {
            postMouseButtonEvent(button: button, point: target, isDown: true, clickCount: idx)
            postMouseButtonEvent(button: button, point: target, isDown: false, clickCount: idx)
        }
    }

    public func scroll(dx: Double, dy: Double) {
        let safeDx = dx.isFinite ? max(-2000.0, min(2000.0, dx)) : 0.0
        let safeDy = dy.isFinite ? max(-2000.0, min(2000.0, dy)) : 0.0
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: Int32(safeDy.rounded()),
            wheel2: Int32(safeDx.rounded()),
            wheel3: 0
        ) else { return }
        event.post(tap: .cghidEventTap)
    }

    public func keyEvent(macKeyCode: UInt16, modifiersMask: UInt32, isDown: Bool) {
        guard let event = CGEvent(
            keyboardEventSource: nil,
            virtualKey: CGKeyCode(macKeyCode),
            keyDown: isDown
        ) else { return }
        event.flags = MacRemoteDesktopInputMapper.cgEventFlags(fromModifiersMask: modifiersMask)
        event.post(tap: .cghidEventTap)
    }

    public func injectUnicodeText(_ text: String) {
        guard !text.isEmpty else { return }
        let limited = String(text.prefix(512))
        let utf16 = Array(limited.utf16)
        guard !utf16.isEmpty else { return }

        utf16.withUnsafeBufferPointer { buffer in
            guard let ptr = buffer.baseAddress else { return }
            if let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true) {
                keyDown.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: ptr)
                keyDown.post(tap: .cghidEventTap)
            }
            if let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                keyUp.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: ptr)
                keyUp.post(tap: .cghidEventTap)
            }
        }
    }

    private func resolveCurrentPoint(defaultBounds: CGRect) -> CGPoint {
        lock.lock()
        let cached = cursorPoint
        lock.unlock()
        if let cached { return cached }
        if let systemLoc = CGEvent(source: nil)?.location {
            return systemLoc
        }
        return CGPoint(x: defaultBounds.midX, y: defaultBounds.midY)
    }

    private func resolvedPoint(explicit: CGPoint?) -> CGPoint {
        if let explicit { return explicit }
        lock.lock()
        let cached = cursorPoint
        lock.unlock()
        if let cached { return cached }
        return CGEvent(source: nil)?.location ?? .zero
    }

    private func postPointerMotion(to target: CGPoint) {
        lock.lock()
        cursorPoint = target
        let activeButtons = pressedButtons
        lock.unlock()

        let eventType: CGEventType
        let mouseButton: CGMouseButton
        if activeButtons.contains(0) {
            eventType = .leftMouseDragged
            mouseButton = .left
        } else if activeButtons.contains(1) {
            eventType = .rightMouseDragged
            mouseButton = .right
        } else if activeButtons.contains(2) {
            eventType = .otherMouseDragged
            mouseButton = .center
        } else {
            eventType = .mouseMoved
            mouseButton = .left
        }

        if let event = CGEvent(
            mouseEventSource: nil,
            mouseType: eventType,
            mouseCursorPosition: target,
            mouseButton: mouseButton
        ) {
            if mouseButton == .center {
                event.setIntegerValueField(.mouseEventButtonNumber, value: 2)
            }
            event.post(tap: .cghidEventTap)
        }
    }

    private func postMouseButtonEvent(button: Int, point: CGPoint, isDown: Bool, clickCount: Int) {
        let (eventType, mouseButton): (CGEventType, CGMouseButton) = {
            switch button {
            case 1:
                return (isDown ? .rightMouseDown : .rightMouseUp, .right)
            case 2:
                return (isDown ? .otherMouseDown : .otherMouseUp, .center)
            default:
                return (isDown ? .leftMouseDown : .leftMouseUp, .left)
            }
        }()

        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: eventType,
            mouseCursorPosition: point,
            mouseButton: mouseButton
        ) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
        if mouseButton == .center {
            event.setIntegerValueField(.mouseEventButtonNumber, value: 2)
        }
        event.post(tap: .cghidEventTap)
    }
}

/// Manages opaque fullscreen Privacy Curtain windows on physical Mac monitors while excluding
/// those windows from ScreenCaptureKit capture so only the remote client sees the live desktop.
@MainActor
public protocol PrivacyCurtainControlling: AnyObject {
    var isCurtainVisible: Bool { get }
    var curtainWindowIDs: Set<CGWindowID> { get }
    func showCurtain(
        excludedVirtualDisplayID: CGDirectDisplayID?,
        onLocalEscapeRequested: @escaping @MainActor @Sendable () -> Void
    )
    func hideCurtain()
}

private struct PrivacyCurtainOverlayView: View {
    var body: some View {
        ZStack {
            Color(red: 0.020, green: 0.027, blue: 0.043) // #05070B
                .ignoresSafeArea()
            VStack(spacing: 10) {
                Image(systemName: "eye.slash.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color(red: 0.220, green: 0.741, blue: 0.973).opacity(0.65))
                Text("DroidLink Remote Workstation Active · Press ⌃⌥Esc on Mac to dismiss Privacy Curtain")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.42))
                    .multilineTextAlignment(.center)
            }
            .padding(24)
        }
    }
}

@MainActor
public final class MacPrivacyCurtainController: PrivacyCurtainControlling {
    public private(set) var isCurtainVisible: Bool = false
    public private(set) var curtainWindowIDs: Set<CGWindowID> = []

    private var windows: [NSWindow] = []
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?

    public init() {}

    private nonisolated static func isEscapeCombo(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.control, .option])
        return event.keyCode == 53 && mods == [.control, .option]
    }

    public func showCurtain(
        excludedVirtualDisplayID: CGDirectDisplayID?,
        onLocalEscapeRequested: @escaping @MainActor @Sendable () -> Void
    ) {
        hideCurtain()
        #if canImport(AppKit)
        var createdWindows: [NSWindow] = []
        var ids = Set<CGWindowID>()

        for screen in NSScreen.screens {
            if let excludedVirtualDisplayID,
               let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDirectDisplayID(screenNumber.uint32Value) == excludedVirtualDisplayID {
                continue
            }
            let window = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isOpaque = true
            window.backgroundColor = NSColor(srgbRed: 0.020, green: 0.027, blue: 0.043, alpha: 1.0)
            window.level = .screenSaver
            window.ignoresMouseEvents = true
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.contentView = NSHostingView(rootView: PrivacyCurtainOverlayView())
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()

            createdWindows.append(window)
            if window.windowNumber > 0 {
                ids.insert(CGWindowID(window.windowNumber))
            }
        }

        windows = createdWindows
        curtainWindowIDs = ids
        isCurtainVisible = !createdWindows.isEmpty

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if Self.isEscapeCombo(event) {
                Task { @MainActor [weak self] in
                    self?.hideCurtain()
                    onLocalEscapeRequested()
                }
                return nil
            }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if Self.isEscapeCombo(event) {
                Task { @MainActor [weak self] in
                    self?.hideCurtain()
                    onLocalEscapeRequested()
                }
            }
        }
        #endif
    }

    public func hideCurtain() {
        #if canImport(AppKit)
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
            self.globalKeyMonitor = nil
        }
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        #endif
        windows.removeAll()
        curtainWindowIDs.removeAll()
        isCurtainVisible = false
    }
}

/// Injectable macOS Login Item wrapper (`SMAppService.mainApp`).
public protocol LoginItemControlling: Sendable {
    var isEnabled: Bool { get }
    func setEnabled(_ enabled: Bool) throws
}

public struct SMAppServiceLoginItemController: LoginItemControlling {
    public init() {}

    public var isEnabled: Bool {
        #if canImport(ServiceManagement)
        return SMAppService.mainApp.status == .enabled
        #else
        return false
        #endif
    }

    public func setEnabled(_ enabled: Bool) throws {
        #if canImport(ServiceManagement)
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
        #endif
    }
}

/// Injectable stream server + ScreenCaptureKit/VideoToolbox capture controller so unit tests
/// verify display selection, window exclusion sets, and teardown without requiring GPU hardware.
public protocol RemoteDesktopStreamPipelineControlling: AnyObject, Sendable {
    var onFpsSample: (@Sendable (Double) -> Void)? { get set }
    var onPipelineError: (@Sendable (String) -> Void)? { get set }
    var onClientCountChanged: (@Sendable (Int) -> Void)? { get set }

    func startStreamServer(
        keychain: DroidLinkKeychain,
        port: UInt16,
        requireTls13: Bool,
        clientAuthorizer: (@Sendable (NWConnection) -> Bool)?
    ) -> Bool

    func startCapture(
        displayID: CGDirectDisplayID,
        width: Int,
        height: Int,
        fps: Int,
        bitrateBps: Int,
        preferredCodec: SidecarVideoCodec,
        excludingWindowIDs: Set<CGWindowID>
    ) async -> Result<SidecarVideoCodec, Error>

    func stopAll()
}

#if canImport(ScreenCaptureKit) && canImport(VideoToolbox) && canImport(CoreMedia) && canImport(Network)
final class SidecarRemoteDesktopStreamPipeline: RemoteDesktopStreamPipelineControlling, @unchecked Sendable {
    private let pipeline = SidecarVideoPipeline()

    var onFpsSample: (@Sendable (Double) -> Void)? {
        get { pipeline.onFpsSample }
        set { pipeline.onFpsSample = newValue }
    }

    var onPipelineError: (@Sendable (String) -> Void)? {
        get { pipeline.onPipelineError }
        set { pipeline.onPipelineError = newValue }
    }

    var onClientCountChanged: (@Sendable (Int) -> Void)? {
        get { pipeline.onClientCountChanged }
        set { pipeline.onClientCountChanged = newValue }
    }

    func startStreamServer(
        keychain: DroidLinkKeychain,
        port: UInt16,
        requireTls13: Bool,
        clientAuthorizer: (@Sendable (NWConnection) -> Bool)?
    ) -> Bool {
        pipeline.startStreamServer(
            keychain: keychain,
            port: port,
            requireTls13: requireTls13,
            clientAuthorizer: clientAuthorizer
        )
    }

    func startCapture(
        displayID: CGDirectDisplayID,
        width: Int,
        height: Int,
        fps: Int,
        bitrateBps: Int,
        preferredCodec: SidecarVideoCodec,
        excludingWindowIDs: Set<CGWindowID>
    ) async -> Result<SidecarVideoCodec, Error> {
        await pipeline.startCapture(
            displayID: displayID,
            width: width,
            height: height,
            fps: fps,
            bitrateBps: bitrateBps,
            preferredCodec: preferredCodec,
            excludingWindowIDs: excludingWindowIDs
        )
    }

    func stopAll() {
        pipeline.stopAll()
    }
}
#endif

// MARK: - [FEAT-23] Mac Remote Desktop & Headless Mac mini Manager

/// Native macOS Remote Workstation & Headless Mac mini Server (`[FEAT-23]`).
/// - Captures either the primary physical Mac display or an auto-allocated HiDPI `CGVirtualDisplay`
///   when running headless (Mac mini with no physical monitor attached), reusing `SidecarVideoPipeline`
///   over dedicated mTLS 1.3 TCP port `47930` (`DLE3` framing, HEVC with H.264 auto-fallback).
/// - Enforces pinned X.509 certificate verification and an opt-in unattended access security gate
///   audited through `PrivacyShieldManager`.
/// - Supports Privacy Curtain blackout on physical Mac monitors (excluded from capture via
///   `SCContentFilter(display:excludingWindows:)`), scoped `IOPMAssertion` sleep prevention,
///   and full HID pointer/touch/scroll/keyboard injection.
@MainActor
public final class MacRemoteDesktopManager: ObservableObject, DroidLinkFeatureModule {
    public static let unattendedPinnedDefaultsKey = "droidlink.remotedesktop.unattended_pinned.v31"
    public static let headlessFallbackGuidance = "macOS could not allocate a software CGVirtualDisplay in headless mode. Verify Screen Recording permission or plug an inexpensive HDMI/USB-C EDID dummy plug into the Mac mini."
    public static let unattendedDisabledMessage = "Unattended Remote Desktop is disabled on this Mac. Enable 'Allow Unattended Connection from Pinned Paired Peers' in DroidLink → Mirror & AV / Security on your Mac."
    public static let unpinnedRejectedMessage = "Rejected: peer certificate is not pinned."

    @Published public private(set) var isActive: Bool = false
    @Published public private(set) var activeSessionId: String?
    @Published public private(set) var activeDisplayID: CGDirectDisplayID?
    @Published public private(set) var usingVirtualDisplay: Bool = false
    @Published public private(set) var headlessDetected: Bool = false
    @Published public private(set) var physicalDisplayCount: Int = 0
    @Published public var selectedDisplayMode: MacRemoteDesktopDisplayMode = .auto
    @Published public var selectedResolution: MacRemoteDesktopResolutionPreset = .hd1080p {
        didSet {
            selectedWidth = selectedResolution.width
            selectedHeight = selectedResolution.height
        }
    }
    @Published public var selectedWidth: Int = 1920
    @Published public var selectedHeight: Int = 1080
    @Published public var hiDpiEnabled: Bool = true
    @Published public var selectedFps: Int = 60
    @Published public var bitrateBps: Int = 14_000_000
    @Published public var preferredCodec: SidecarVideoCodec = .hevc
    @Published public private(set) var activeCodec: SidecarVideoCodec = .hevc
    @Published public private(set) var actualWidth: Int = 0
    @Published public private(set) var actualHeight: Int = 0
    @Published public private(set) var actualFps: Double = 0.0
    @Published public private(set) var connectedClients: Int = 0
    @Published public var privacyCurtainEnabled: Bool = false
    @Published public private(set) var privacyCurtainActive: Bool = false
    @Published public private(set) var powerAssertionActive: Bool = false
    @Published public var reverseAudioRequested: Bool = false
    @Published public private(set) var launchAtLoginEnabled: Bool = false
    @Published public var allowUnattendedPinnedPeers: Bool = false {
        didSet {
            defaults.set(allowUnattendedPinnedPeers, forKey: Self.unattendedPinnedDefaultsKey)
            if oldValue != allowUnattendedPinnedPeers, !isInitializing {
                let summary = allowUnattendedPinnedPeers
                    ? "Enabled Unattended Mac Remote Desktop for pinned paired peers"
                    : "Disabled Unattended Mac Remote Desktop for pinned paired peers"
                onAuditEvent?("remote_desktop_policy", summary, targetDeviceIdProvider?())
                if isActive {
                    broadcastStatus(
                        sessionId: activeSessionId ?? "",
                        active: true,
                        toDeviceId: activePeerDeviceId ?? targetDeviceIdProvider?(),
                        message: summary
                    )
                }
            }
        }
    }
    @Published public private(set) var screenRecordingGranted: Bool = true
    @Published public private(set) var accessibilityGranted: Bool = true
    @Published public private(set) var statusMessage: String = "Standby · Ready on mTLS :47930"
    @Published public private(set) var statusError: String?
    @Published public private(set) var fallbackGuidance: String?
    @Published public private(set) var pendingRemoteDesktopRequest: PendingRemoteDesktopRequest?

    public struct PendingRemoteDesktopRequest: Equatable, Identifiable, Sendable {
        public let id: String
        public let sessionId: String
        public let peerDeviceId: String
        public let peerName: String
        public let displayMode: MacRemoteDesktopDisplayMode
        public let width: Int
        public let height: Int
        public let hiDpi: Bool
        public let fps: Int
        public let bitrateBps: Int
        public let codec: SidecarVideoCodec
        public let streamPort: UInt16
        public let privacyCurtainEnabled: Bool
        public let reverseAudioRequested: Bool
        public let requestedAt: Date

        public init(
            sessionId: String,
            peerDeviceId: String,
            peerName: String,
            displayMode: MacRemoteDesktopDisplayMode,
            width: Int,
            height: Int,
            hiDpi: Bool,
            fps: Int,
            bitrateBps: Int,
            codec: SidecarVideoCodec,
            streamPort: UInt16,
            privacyCurtainEnabled: Bool,
            reverseAudioRequested: Bool,
            requestedAt: Date = Date()
        ) {
            self.id = sessionId.isEmpty ? UUID().uuidString : sessionId
            self.sessionId = sessionId
            self.peerDeviceId = peerDeviceId
            self.peerName = peerName
            self.displayMode = displayMode
            self.width = width
            self.height = height
            self.hiDpi = hiDpi
            self.fps = fps
            self.bitrateBps = bitrateBps
            self.codec = codec
            self.streamPort = streamPort
            self.privacyCurtainEnabled = privacyCurtainEnabled
            self.reverseAudioRequested = reverseAudioRequested
            self.requestedAt = requestedAt
        }
    }

    public let handledTypes: Set<MessageType> = [
        .macRemoteDesktopConfig,
        .macRemoteDesktopInput
    ]

    public var targetDeviceIdProvider: (@MainActor () -> String?)?
    public var isPinnedPeerProvider: (@MainActor (String) -> Bool)?
    public var lanOnlyStrictModeProvider: (@Sendable () -> Bool)?
    public var onAuditEvent: (@MainActor (String, String, String?) -> Void)?
    public var onActiveStateChanged: (@MainActor (Bool) -> Void)?
    public var onReverseAudioRequested: (@MainActor (Bool, String?) -> Void)?
    public var onLaunchAtLoginChanged: (@MainActor (Bool) -> Void)?

    private weak var router: DroidLinkTransportRouter?
    private weak var trustStore: DeviceTrustStore?
    private let keychain: DroidLinkKeychain
    private let defaults: UserDefaults
    private let topologyProbe: DisplayTopologyProbing
    private let displayLoader: VirtualDisplayLoading
    private let powerAssertion: RemoteDesktopPowerAsserting
    private let inputInjector: RemoteDesktopInputInjecting
    private let privacyCurtain: PrivacyCurtainControlling
    private let loginItemController: LoginItemControlling
    private let streamPipeline: RemoteDesktopStreamPipelineControlling?
    private let screenRecordingProbe: @Sendable () -> Bool
    private let accessibilityProbe: @Sendable () -> Bool

    private var isInitializing: Bool = true
    private var locallyStartedOrArmed: Bool = false
    private var hasReceivedPointerMove: Bool = false
    private var activePeerDeviceId: String?
    private var activeDisplayBounds: CGRect = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private var virtualDisplayHandle: VirtualDisplayHandle?

    public init(
        router: DroidLinkTransportRouter? = nil,
        keychain: DroidLinkKeychain = .shared,
        trustStore: DeviceTrustStore? = nil,
        defaults: UserDefaults = .standard,
        topologyProbe: DisplayTopologyProbing = SystemDisplayTopologyProbe(),
        displayLoader: VirtualDisplayLoading = CGVirtualDisplayDynamicLoader(),
        powerAssertion: RemoteDesktopPowerAsserting = IOKitRemoteDesktopPowerAssertion(),
        inputInjector: RemoteDesktopInputInjecting = CoreGraphicsRemoteDesktopInputInjector(),
        privacyCurtain: PrivacyCurtainControlling? = nil,
        loginItemController: LoginItemControlling = SMAppServiceLoginItemController(),
        streamPipeline: RemoteDesktopStreamPipelineControlling? = nil,
        screenRecordingProbe: @escaping @Sendable () -> Bool = { CGPreflightScreenCaptureAccess() },
        accessibilityProbe: @escaping @Sendable () -> Bool = {
            #if canImport(ApplicationServices)
            return AXIsProcessTrusted()
            #else
            return true
            #endif
        }
    ) {
        self.router = router
        self.keychain = keychain
        self.trustStore = trustStore
        self.defaults = defaults
        self.topologyProbe = topologyProbe
        self.displayLoader = displayLoader
        self.powerAssertion = powerAssertion
        self.inputInjector = inputInjector
        self.privacyCurtain = privacyCurtain ?? MacPrivacyCurtainController()
        self.loginItemController = loginItemController
        #if canImport(ScreenCaptureKit) && canImport(VideoToolbox) && canImport(CoreMedia) && canImport(Network)
        self.streamPipeline = streamPipeline ?? SidecarRemoteDesktopStreamPipeline()
        #else
        self.streamPipeline = streamPipeline
        #endif
        self.screenRecordingProbe = screenRecordingProbe
        self.accessibilityProbe = accessibilityProbe

        self.allowUnattendedPinnedPeers = defaults.bool(forKey: Self.unattendedPinnedDefaultsKey)
        self.launchAtLoginEnabled = loginItemController.isEnabled
        self.screenRecordingGranted = screenRecordingProbe()
        self.accessibilityGranted = accessibilityProbe()
        let physical = topologyProbe.physicalDisplayIDs()
        self.physicalDisplayCount = physical.count
        self.headlessDetected = physical.isEmpty
        self.isInitializing = false

        bindPipelineCallbacks()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func attach(trustStore: DeviceTrustStore) {
        self.trustStore = trustStore
    }

    // MARK: - Dimension & Security Helpers

    /// Normalizes requested dimensions to even integers clamped to `640...3840` × `480...2400`.
    public static func normalizeDimensions(width: Int, height: Int) -> (width: Int, height: Int) {
        let clampedW = max(640, min(3840, width))
        let clampedH = max(480, min(2400, height))
        let evenW = clampedW - (clampedW % 2)
        let evenH = clampedH - (clampedH % 2)
        return (evenW, evenH)
    }

    public static func isValidPinnedFingerprint(_ fingerprint: String) -> Bool {
        let normalized = DeviceTrustStore.normalizeFingerprint(fingerprint)
        guard normalized.count == 64 else { return false }
        return normalized.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 97 && scalar.value <= 102)
        }
    }

    public func isPinnedPeerVerified(deviceId: String) -> Bool {
        let trimmed = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let provider = isPinnedPeerProvider {
            return provider(trimmed)
        }
        if let record = trustStore?.device(for: trimmed),
           Self.isValidPinnedFingerprint(record.certFingerprint) {
            return true
        }
        if let trusted = keychain.trustedDevice(byId: trimmed),
           Self.isValidPinnedFingerprint(trusted.certFingerprint) {
            return true
        }
        return false
    }

    public func refreshPermissionsAndTopology() {
        screenRecordingGranted = screenRecordingProbe()
        accessibilityGranted = accessibilityProbe()
        let physical = topologyProbe.physicalDisplayIDs()
        physicalDisplayCount = physical.count
        headlessDetected = physical.isEmpty
        launchAtLoginEnabled = loginItemController.isEnabled
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try loginItemController.setEnabled(enabled)
            launchAtLoginEnabled = loginItemController.isEnabled
            statusError = nil
            onLaunchAtLoginChanged?(launchAtLoginEnabled)
            onAuditEvent?(
                "remote_desktop_policy",
                launchAtLoginEnabled ? "Enabled Launch DroidLink at Login" : "Disabled Launch DroidLink at Login",
                targetDeviceIdProvider?()
            )
        } catch {
            launchAtLoginEnabled = loginItemController.isEnabled
            statusError = "Unable to update Login Item: \(error.localizedDescription)"
        }
    }

    public func setPrivacyCurtainEnabled(_ enabled: Bool) {
        privacyCurtainEnabled = enabled
        guard isActive else { return }
        if enabled {
            privacyCurtain.showCurtain(
                excludedVirtualDisplayID: usingVirtualDisplay ? activeDisplayID : nil,
                onLocalEscapeRequested: { [weak self] in
                    self?.handleLocalPrivacyCurtainEscape()
                }
            )
            privacyCurtainActive = privacyCurtain.isCurtainVisible
        } else {
            privacyCurtain.hideCurtain()
            privacyCurtainActive = false
        }
        if let displayID = activeDisplayID {
            let excluded = privacyCurtain.curtainWindowIDs
            let width = actualWidth > 0 ? actualWidth : selectedWidth
            let height = actualHeight > 0 ? actualHeight : selectedHeight
            let fps = selectedFps
            let bitrate = bitrateBps
            let codec = activeCodec
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                _ = await self.streamPipeline?.startCapture(
                    displayID: displayID,
                    width: width,
                    height: height,
                    fps: fps,
                    bitrateBps: bitrate,
                    preferredCodec: codec,
                    excludingWindowIDs: excluded
                )
            }
        }
        broadcastStatus(
            sessionId: activeSessionId ?? "",
            active: true,
            toDeviceId: activePeerDeviceId ?? targetDeviceIdProvider?(),
            message: privacyCurtainActive ? "Privacy Curtain active on physical monitor(s)" : "Privacy Curtain dismissed"
        )
    }

    // MARK: - Session Lifecycle

    /// Starts Mac Remote Desktop locally (user-initiated from Mac UI) or on behalf of a verified peer.
    @discardableResult
    public func startSession(
        sessionId: String = UUID().uuidString,
        deviceId: String? = nil,
        displayMode: MacRemoteDesktopDisplayMode? = nil,
        width: Int? = nil,
        height: Int? = nil,
        hiDpi: Bool? = nil,
        fps: Int? = nil,
        bitrateBps: Int? = nil,
        codec: SidecarVideoCodec? = nil,
        streamPort: UInt16 = DroidLinkPorts.macRemoteDesktopStreamPort,
        privacyCurtainEnabled: Bool? = nil,
        reverseAudioRequested: Bool? = nil,
        locallyInitiated: Bool = true
    ) async -> Bool {
        if locallyInitiated {
            locallyStartedOrArmed = true
        }

        let resolvedDeviceId = deviceId ?? targetDeviceIdProvider?()
        let mode = displayMode ?? selectedDisplayMode
        let norm = Self.normalizeDimensions(width: width ?? selectedWidth, height: height ?? selectedHeight)
        let effectiveHiDpi = hiDpi ?? hiDpiEnabled
        let effectiveFps = (fps ?? selectedFps) <= 30 ? 30 : 60
        let effectiveBitrate = max(2_000_000, min(40_000_000, bitrateBps ?? self.bitrateBps))
        let requestedCodec = codec ?? preferredCodec
        let wantCurtain = privacyCurtainEnabled ?? self.privacyCurtainEnabled
        let wantReverseAudio = reverseAudioRequested ?? self.reverseAudioRequested

        self.selectedDisplayMode = mode
        self.selectedWidth = norm.width
        self.selectedHeight = norm.height
        self.hiDpiEnabled = effectiveHiDpi
        self.selectedFps = effectiveFps
        self.bitrateBps = effectiveBitrate
        self.preferredCodec = requestedCodec
        self.privacyCurtainEnabled = wantCurtain
        self.reverseAudioRequested = wantReverseAudio
        self.statusError = nil
        self.fallbackGuidance = nil

        screenRecordingGranted = screenRecordingProbe()
        accessibilityGranted = accessibilityProbe()
        let physicalIDs = topologyProbe.physicalDisplayIDs()
        physicalDisplayCount = physicalIDs.count
        headlessDetected = physicalIDs.isEmpty

        guard screenRecordingGranted else {
            let msg = "Grant Screen & System Audio Recording permission in System Settings → Privacy & Security."
            statusError = msg
            statusMessage = "Screen Recording permission required"
            isActive = false
            broadcastStatus(sessionId: sessionId, active: false, toDeviceId: resolvedDeviceId, message: msg)
            return false
        }

        // Stop any previous capture cleanly before starting fresh.
        streamPipeline?.stopAll()
        privacyCurtain.hideCurtain()
        powerAssertion.release()
        virtualDisplayHandle = nil
        powerAssertionActive = false
        privacyCurtainActive = false
        hasReceivedPointerMove = false

        var resolvedDisplayID: CGDirectDisplayID = topologyProbe.mainDisplayID()
        var resolvedUsingVirtual = false
        var infoMessage: String?

        switch mode {
        case .auto:
            if physicalIDs.isEmpty {
                let spec = VirtualDisplaySpec(
                    width: norm.width,
                    height: norm.height,
                    refreshRateHz: effectiveFps,
                    scaleFactor: effectiveHiDpi ? 2.0 : 1.0,
                    name: "DroidLink Headless Workstation"
                )
                switch displayLoader.createVirtualDisplay(spec: spec) {
                case .success(let handle):
                    virtualDisplayHandle = handle
                    resolvedDisplayID = handle.displayID
                    resolvedUsingVirtual = true
                case .failure(let error):
                    isActive = false
                    usingVirtualDisplay = false
                    statusError = error.localizedDescription
                    fallbackGuidance = Self.headlessFallbackGuidance
                    statusMessage = "Headless virtual display unavailable"
                    onAuditEvent?("remote_desktop_headless_fallback", error.localizedDescription, resolvedDeviceId)
                    broadcastStatus(
                        sessionId: sessionId,
                        active: false,
                        toDeviceId: resolvedDeviceId,
                        message: error.localizedDescription,
                        fallbackGuidance: Self.headlessFallbackGuidance
                    )
                    return false
                }
            } else {
                resolvedDisplayID = topologyProbe.mainDisplayID()
                resolvedUsingVirtual = false
            }

        case .primary:
            resolvedDisplayID = topologyProbe.mainDisplayID()
            resolvedUsingVirtual = false

        case .virtualHeadless:
            let spec = VirtualDisplaySpec(
                width: norm.width,
                height: norm.height,
                refreshRateHz: effectiveFps,
                scaleFactor: effectiveHiDpi ? 2.0 : 1.0,
                name: "DroidLink Headless Workstation"
            )
            switch displayLoader.createVirtualDisplay(spec: spec) {
            case .success(let handle):
                virtualDisplayHandle = handle
                resolvedDisplayID = handle.displayID
                resolvedUsingVirtual = true
            case .failure(let error):
                if !physicalIDs.isEmpty {
                    resolvedDisplayID = topologyProbe.mainDisplayID()
                    resolvedUsingVirtual = false
                    infoMessage = "Virtual display unavailable (\(error.localizedDescription)); streaming primary physical display."
                } else {
                    isActive = false
                    usingVirtualDisplay = false
                    statusError = error.localizedDescription
                    fallbackGuidance = Self.headlessFallbackGuidance
                    statusMessage = "Headless virtual display unavailable"
                    onAuditEvent?("remote_desktop_headless_fallback", error.localizedDescription, resolvedDeviceId)
                    broadcastStatus(
                        sessionId: sessionId,
                        active: false,
                        toDeviceId: resolvedDeviceId,
                        message: error.localizedDescription,
                        fallbackGuidance: Self.headlessFallbackGuidance
                    )
                    return false
                }
            }
        }

        // Show Privacy Curtain before capture so its window IDs are excluded from SCContentFilter.
        if wantCurtain {
            privacyCurtain.showCurtain(
                excludedVirtualDisplayID: resolvedUsingVirtual ? resolvedDisplayID : nil,
                onLocalEscapeRequested: { [weak self] in
                    self?.handleLocalPrivacyCurtainEscape()
                }
            )
        }
        let excludedWindowIDs = privacyCurtain.curtainWindowIDs
        privacyCurtainActive = privacyCurtain.isCurtainVisible

        guard let streamPipeline else {
            privacyCurtain.hideCurtain()
            privacyCurtainActive = false
            virtualDisplayHandle = nil
            let msg = "ScreenCaptureKit streaming pipeline unavailable on this macOS build."
            statusError = msg
            broadcastStatus(sessionId: sessionId, active: false, toDeviceId: resolvedDeviceId, message: msg)
            return false
        }

        let kc = self.keychain
        let lanStrictProvider = self.lanOnlyStrictModeProvider
        let authorizer: @Sendable (NWConnection) -> Bool = { conn in
            Self.authorizeStreamClient(
                conn,
                keychain: kc,
                lanOnlyStrict: lanStrictProvider?() ?? false
            )
        }

        let listenerReady = streamPipeline.startStreamServer(
            keychain: keychain,
            port: streamPort,
            requireTls13: true,
            clientAuthorizer: authorizer
        )
        guard listenerReady else {
            privacyCurtain.hideCurtain()
            privacyCurtainActive = false
            virtualDisplayHandle = nil
            let msg = "Failed to bind mTLS 1.3 Remote Desktop stream server on port \(streamPort)."
            statusError = msg
            broadcastStatus(sessionId: sessionId, active: false, toDeviceId: resolvedDeviceId, message: msg)
            return false
        }

        let captureResult = await streamPipeline.startCapture(
            displayID: resolvedDisplayID,
            width: norm.width,
            height: norm.height,
            fps: effectiveFps,
            bitrateBps: effectiveBitrate,
            preferredCodec: requestedCodec,
            excludingWindowIDs: excludedWindowIDs
        )

        switch captureResult {
        case .success(let negotiatedCodec):
            _ = powerAssertion.acquire(reason: "DroidLink Remote Workstation Active (\(sessionId))")
            powerAssertionActive = powerAssertion.isAsserted
            activeSessionId = sessionId
            activePeerDeviceId = resolvedDeviceId
            activeDisplayID = resolvedDisplayID
            let probedBounds = topologyProbe.displayBounds(for: resolvedDisplayID)
            activeDisplayBounds = (probedBounds.width > 0 && probedBounds.height > 0)
                ? probedBounds
                : CGRect(x: 0, y: 0, width: norm.width, height: norm.height)
            usingVirtualDisplay = resolvedUsingVirtual
            actualWidth = norm.width
            actualHeight = norm.height
            activeCodec = negotiatedCodec
            isActive = true
            statusMessage = infoMessage ?? (
                resolvedUsingVirtual
                    ? "Headless Virtual Display Live · \(norm.width)×\(norm.height) @ \(effectiveFps)fps (\(negotiatedCodec.wireName.uppercased()))"
                    : "Remote Workstation Live · \(norm.width)×\(norm.height) @ \(effectiveFps)fps (\(negotiatedCodec.wireName.uppercased()))"
            )
            onActiveStateChanged?(true)
            if wantReverseAudio {
                onReverseAudioRequested?(true, resolvedDeviceId)
            }
            broadcastStatus(
                sessionId: sessionId,
                active: true,
                toDeviceId: resolvedDeviceId,
                message: statusMessage
            )
            return true

        case .failure(let error):
            streamPipeline.stopAll()
            privacyCurtain.hideCurtain()
            privacyCurtainActive = false
            powerAssertion.release()
            powerAssertionActive = false
            virtualDisplayHandle = nil
            isActive = false
            let msg = "Remote Desktop capture failed: \(error.localizedDescription)"
            statusError = msg
            statusMessage = "Standby · Capture failed"
            broadcastStatus(sessionId: sessionId, active: false, toDeviceId: resolvedDeviceId, message: msg)
            return false
        }
    }

    public func stopSession(notifyPeer: Bool = true, reason: String? = nil) {
        let prevSessionId = activeSessionId ?? ""
        let prevDeviceId = activePeerDeviceId ?? targetDeviceIdProvider?()
        let wasActive = isActive

        streamPipeline?.stopAll()
        privacyCurtain.hideCurtain()
        powerAssertion.release()

        virtualDisplayHandle = nil
        activeSessionId = nil
        activePeerDeviceId = nil
        activeDisplayID = nil
        usingVirtualDisplay = false
        actualWidth = 0
        actualHeight = 0
        actualFps = 0.0
        connectedClients = 0
        privacyCurtainActive = false
        powerAssertionActive = false
        locallyStartedOrArmed = false
        hasReceivedPointerMove = false
        isActive = false
        statusMessage = reason ?? "Standby · Ready on mTLS :\(DroidLinkPorts.macRemoteDesktopStreamPort)"

        if wasActive {
            onActiveStateChanged?(false)
            if reverseAudioRequested {
                onReverseAudioRequested?(false, prevDeviceId)
            }
        }
        if notifyPeer && !prevSessionId.isEmpty {
            broadcastStatus(
                sessionId: prevSessionId,
                active: false,
                toDeviceId: prevDeviceId,
                message: reason ?? "Remote Desktop session ended."
            )
        }
    }

    public func handlePeerDisconnected() {
        pendingRemoteDesktopRequest = nil
        stopSession(notifyPeer: false, reason: "Peer disconnected")
    }

    public func cleanupForQuit() {
        pendingRemoteDesktopRequest = nil
        stopSession(notifyPeer: false, reason: "DroidLink quitting")
    }

    /// Approves a pending Remote Desktop connection request from a pinned peer with 1 click.
    @discardableResult
    public func approvePendingRemoteDesktopRequest(allowUnattendedFuture: Bool = false) async -> Bool {
        guard let req = pendingRemoteDesktopRequest else { return false }
        pendingRemoteDesktopRequest = nil
        if allowUnattendedFuture && !allowUnattendedPinnedPeers {
            allowUnattendedPinnedPeers = true
        }
        onAuditEvent?(
            "remote_desktop_approved",
            allowUnattendedFuture
                ? "Approved Mac Remote Desktop request from \(req.peerName) and enabled Unattended mode"
                : "Approved one-time Mac Remote Desktop request from \(req.peerName)",
            req.peerDeviceId
        )
        return await startSession(
            sessionId: req.sessionId.isEmpty ? UUID().uuidString : req.sessionId,
            deviceId: req.peerDeviceId,
            displayMode: req.displayMode,
            width: req.width,
            height: req.height,
            hiDpi: req.hiDpi,
            fps: req.fps,
            bitrateBps: req.bitrateBps,
            codec: req.codec,
            streamPort: req.streamPort,
            privacyCurtainEnabled: req.privacyCurtainEnabled,
            reverseAudioRequested: req.reverseAudioRequested,
            locallyInitiated: true
        )
    }

    /// Declines a pending Remote Desktop connection request and informs the waiting peer.
    public func declinePendingRemoteDesktopRequest() {
        guard let req = pendingRemoteDesktopRequest else { return }
        pendingRemoteDesktopRequest = nil
        let msg = "Remote Desktop request declined on Mac."
        statusError = nil
        statusMessage = "Declined Remote Desktop request from \(req.peerName)"
        onAuditEvent?("remote_desktop_declined", "Declined Mac Remote Desktop request from \(req.peerName)", req.peerDeviceId)
        broadcastStatus(
            sessionId: req.sessionId,
            active: false,
            toDeviceId: req.peerDeviceId,
            message: msg
        )
    }

    // MARK: - DroidLinkFeatureModule Dispatch

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .macRemoteDesktopConfig:
            guard let cfg = try? envelope.decodePayload(MacRemoteDesktopConfigPayload.self) else { return }
            await handleIncomingConfig(cfg, fromDeviceId: envelope.deviceId)

        case .macRemoteDesktopInput:
            guard let input = try? envelope.decodePayload(MacRemoteDesktopInputPayload.self) else { return }
            handleIncomingInput(input)

        default:
            break
        }
    }

    private func handleIncomingConfig(_ cfg: MacRemoteDesktopConfigPayload, fromDeviceId peerDeviceId: String) async {
        guard cfg.enabled else {
            stopSession(notifyPeer: true, reason: "Stopped by peer")
            return
        }

        // 1. Mandatory pinned X.509 certificate verification.
        guard isPinnedPeerVerified(deviceId: peerDeviceId) else {
            onAuditEvent?(
                "remote_desktop_denied",
                "Rejected Mac Remote Desktop start from unpinned peer \(peerDeviceId)",
                peerDeviceId
            )
            statusError = Self.unpinnedRejectedMessage
            broadcastStatus(
                sessionId: cfg.sessionId,
                active: false,
                toDeviceId: peerDeviceId,
                message: Self.unpinnedRejectedMessage
            )
            return
        }

        // 2. Unattended security gate (default OFF unless explicitly enabled or locally armed/active).
        if !allowUnattendedPinnedPeers && !isActive && !locallyStartedOrArmed {
            let mode = MacRemoteDesktopDisplayMode.from(wireName: cfg.displayMode)
            let codec = SidecarVideoCodec.from(wireName: cfg.codec)
            let port = UInt16(clamping: cfg.streamPort > 0 ? cfg.streamPort : Int(DroidLinkPorts.macRemoteDesktopStreamPort))
            let peerName = trustStore?.device(for: peerDeviceId)?.deviceName
                ?? keychain.trustedDevice(byId: peerDeviceId)?.name
                ?? peerDeviceId
            let pending = PendingRemoteDesktopRequest(
                sessionId: cfg.sessionId.isEmpty ? UUID().uuidString : cfg.sessionId,
                peerDeviceId: peerDeviceId,
                peerName: peerName,
                displayMode: mode,
                width: cfg.width,
                height: cfg.height,
                hiDpi: cfg.hiDpi,
                fps: cfg.fps,
                bitrateBps: cfg.bitrateBps,
                codec: codec,
                streamPort: port,
                privacyCurtainEnabled: cfg.privacyCurtainEnabled,
                reverseAudioRequested: cfg.reverseAudioRequested
            )
            pendingRemoteDesktopRequest = pending
            postPendingRequestLocalNotification(for: pending)
            onAuditEvent?(
                "remote_desktop_blocked_unattended_off",
                "Blocked unattended Mac Remote Desktop start from pinned peer \(peerDeviceId) while unattended mode is OFF (awaiting 1-click Mac approval)",
                peerDeviceId
            )
            statusError = Self.unattendedDisabledMessage
            statusMessage = "Approval needed for Remote Desktop request from \(peerName)"
            broadcastStatus(
                sessionId: cfg.sessionId,
                active: false,
                toDeviceId: peerDeviceId,
                message: Self.unattendedDisabledMessage
            )
            return
        }

        if allowUnattendedPinnedPeers && !isActive && !locallyStartedOrArmed {
            onAuditEvent?(
                "remote_desktop_unattended_start",
                "Started unattended Mac Remote Desktop session \(cfg.sessionId) for pinned peer \(peerDeviceId)",
                peerDeviceId
            )
        }

        let mode = MacRemoteDesktopDisplayMode.from(wireName: cfg.displayMode)
        let codec = SidecarVideoCodec.from(wireName: cfg.codec)
        let port = UInt16(clamping: cfg.streamPort > 0 ? cfg.streamPort : Int(DroidLinkPorts.macRemoteDesktopStreamPort))
        _ = await startSession(
            sessionId: cfg.sessionId.isEmpty ? UUID().uuidString : cfg.sessionId,
            deviceId: peerDeviceId,
            displayMode: mode,
            width: cfg.width,
            height: cfg.height,
            hiDpi: cfg.hiDpi,
            fps: cfg.fps,
            bitrateBps: cfg.bitrateBps,
            codec: codec,
            streamPort: port,
            privacyCurtainEnabled: cfg.privacyCurtainEnabled,
            reverseAudioRequested: cfg.reverseAudioRequested,
            locallyInitiated: false
        )
    }

    public func handleIncomingInput(_ payload: MacRemoteDesktopInputPayload) {
        guard isActive else { return }
        if let activeId = activeSessionId, !activeId.isEmpty,
           !payload.sessionId.isEmpty, payload.sessionId != activeId {
            return
        }

        let bounds: CGRect = {
            if let displayID = activeDisplayID {
                let b = topologyProbe.displayBounds(for: displayID)
                if b.width > 0 && b.height > 0 { return b }
            }
            return activeDisplayBounds
        }()

        func resolveButtonPoint() -> CGPoint? {
            let hasExplicitNormalized = payload.normX >= 0.0 && payload.normY >= 0.0 &&
                (payload.normX != 0.5 || payload.normY != 0.5 || !hasReceivedPointerMove)
            return hasExplicitNormalized
                ? MacRemoteDesktopInputMapper.projectNormalized(normX: payload.normX, normY: payload.normY, within: bounds)
                : nil
        }

        switch payload.kind.lowercased() {
        case "move_rel":
            hasReceivedPointerMove = true
            inputInjector.moveRelative(dx: payload.dx, dy: payload.dy, displayBounds: bounds)
        case "touch_abs":
            hasReceivedPointerMove = true
            inputInjector.moveAbsoluteNormalized(normX: payload.normX, normY: payload.normY, displayBounds: bounds)
        case "mouse_down":
            inputInjector.mouseDown(button: payload.button, point: resolveButtonPoint(), clickCount: payload.clickCount)
        case "mouse_up":
            inputInjector.mouseUp(button: payload.button, point: resolveButtonPoint(), clickCount: payload.clickCount)
        case "click":
            inputInjector.click(button: payload.button, point: resolveButtonPoint(), clickCount: payload.clickCount)
        case "scroll":
            inputInjector.scroll(dx: payload.dx, dy: payload.dy)
        case "key":
            guard let code = payload.macKeyCode, code >= 0, code <= Int(UInt16.max) else { return }
            let mods = UInt32(max(0, payload.modifiersMask))
            inputInjector.keyEvent(macKeyCode: UInt16(code), modifiersMask: mods, isDown: payload.isDown)
        case "text":
            if let text = payload.text, !text.isEmpty {
                inputInjector.injectUnicodeText(text)
            }
        default:
            break
        }
    }

    // MARK: - Internal Helpers

    private func handleLocalPrivacyCurtainEscape() {
        privacyCurtainActive = false
        privacyCurtainEnabled = false
        onAuditEvent?("remote_desktop_policy", "Local user dismissed Privacy Curtain via Ctrl+Option+Esc", activePeerDeviceId)
        if isActive {
            broadcastStatus(
                sessionId: activeSessionId ?? "",
                active: true,
                toDeviceId: activePeerDeviceId ?? targetDeviceIdProvider?(),
                message: "Privacy Curtain dismissed locally on Mac."
            )
        }
    }

    private func bindPipelineCallbacks() {
        streamPipeline?.onFpsSample = { [weak self] fps in
            Task { @MainActor [weak self] in
                self?.actualFps = fps
            }
        }
        streamPipeline?.onPipelineError = { [weak self] err in
            Task { @MainActor [weak self] in
                self?.statusError = err
            }
        }
        streamPipeline?.onClientCountChanged = { [weak self] count in
            Task { @MainActor [weak self] in
                self?.connectedClients = count
            }
        }
    }

    private nonisolated static func authorizeStreamClient(
        _ conn: NWConnection,
        keychain: DroidLinkKeychain,
        lanOnlyStrict: Bool
    ) -> Bool {
        guard let fp = DroidLinkSessionManager.extractPeerFingerprintFromMetadata(conn),
              keychain.isTrusted(fingerprint: fp) != nil else {
            return false
        }
        if let remoteHost = DroidLinkSessionManager.extractHostString(conn.endpoint) {
            return Validation.isDirectContinuityPeerIPv4(remoteHost, lanOnlyStrict: lanOnlyStrict)
        }
        if lanOnlyStrict {
            return false
        }
        return LocalPeer.isLocal(conn.endpoint, ownIPv6Prefixes: LocalPeer.ownIPv6Prefixes())
    }

    private func broadcastStatus(
        sessionId: String,
        active: Bool,
        toDeviceId: String?,
        message: String? = nil,
        fallbackGuidance: String? = nil
    ) {
        let payload = MacRemoteDesktopStatusPayload(
            sessionId: sessionId,
            active: active,
            usingVirtualDisplay: usingVirtualDisplay,
            headlessDetected: headlessDetected,
            physicalDisplayCount: physicalDisplayCount,
            actualWidth: actualWidth,
            actualHeight: actualHeight,
            hiDpi: hiDpiEnabled,
            actualFps: actualFps,
            bitrateBps: active ? bitrateBps : 0,
            codec: activeCodec.wireName,
            streamPort: Int(DroidLinkPorts.macRemoteDesktopStreamPort),
            privacyCurtainActive: privacyCurtainActive,
            powerAssertionActive: powerAssertionActive,
            unattendedAllowed: allowUnattendedPinnedPeers,
            screenRecordingGranted: screenRecordingGranted,
            accessibilityGranted: accessibilityGranted,
            message: message,
            fallbackGuidance: fallbackGuidance
        )
        let activeRouter = self.router
        Task {
            try? await activeRouter?.send(
                type: .macRemoteDesktopStatus,
                payload: payload,
                toDeviceId: toDeviceId
            )
        }
    }

    private func postPendingRequestLocalNotification(for request: PendingRemoteDesktopRequest) {
        #if canImport(UserNotifications)
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Mac Remote Desktop Request"
        content.subtitle = request.peerName
        content.body = "\(request.peerName) requested Remote Desktop access (\(request.width)×\(request.height)). Open DroidLink to approve once or allow unattended access."
        content.sound = .default
        let notifReq = UNNotificationRequest(
            identifier: "droidlink.remotedesktop.pending.\(request.id)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(notifReq)
        #endif
    }
}

// MARK: - SwiftUI Bento Control Card (Obsidian-Slate / Alabaster)

public struct MacRemoteDesktopControlCard: View {
    @ObservedObject var manager: MacRemoteDesktopManager
    let deviceId: String?
    @State private var showHeadlessGuide: Bool = false

    public init(manager: MacRemoteDesktopManager, deviceId: String? = nil) {
        self.manager = manager
        self.deviceId = deviceId
    }

    public var body: some View {
        ContinuityBentoCard(
            highlightBorder: manager.isActive
                ? ContinuityTheme.emerald.opacity(0.6)
                : (manager.privacyCurtainActive ? ContinuityTheme.amber.opacity(0.55) : nil)
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Label("Mac Remote Desktop & Headless Mac mini", systemImage: "macmini.fill")
                        .font(.headline)
                        .foregroundStyle(manager.isActive ? ContinuityTheme.emerald : ContinuityTheme.skyBlue)
                    Spacer()
                    ContinuityStatusPill(
                        title: manager.isActive
                            ? (manager.usingVirtualDisplay ? "Headless Virtual Live" : "Workstation Live")
                            : (manager.headlessDetected ? "Headless Detected" : "Standby :47930"),
                        symbol: manager.isActive ? "display" : (manager.headlessDetected ? "macmini" : "lock.shield"),
                        tint: manager.isActive ? ContinuityTheme.emerald : ContinuityTheme.skyBlue,
                        pulsed: manager.isActive
                    )
                }

                Text(manager.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Remote Desktop status: \(manager.statusMessage)")

                if let pending = manager.pendingRemoteDesktopRequest {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "hand.raised.fill")
                                .foregroundStyle(ContinuityTheme.amber)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Remote Desktop Request from \(pending.peerName)")
                                    .font(.caption.weight(.semibold))
                                Text("\(pending.displayMode.displayName) · \(pending.width)×\(pending.height) @ \(pending.fps)fps")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        HStack(spacing: 8) {
                            Button("Allow Once") {
                                Task { _ = await manager.approvePendingRemoteDesktopRequest(allowUnattendedFuture: false) }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(ContinuityTheme.emerald)
                            .controlSize(.small)

                            Button("Allow Unattended") {
                                Task { _ = await manager.approvePendingRemoteDesktopRequest(allowUnattendedFuture: true) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("Decline", role: .destructive) {
                                manager.declinePendingRemoteDesktopRequest()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ContinuityTheme.amber.opacity(0.12)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ContinuityTheme.amber.opacity(0.35), lineWidth: 1))
                }

                // Primary Action + Live Metrics
                HStack(spacing: 10) {
                    Button {
                        if manager.isActive {
                            manager.stopSession(notifyPeer: true)
                        } else {
                            Task {
                                _ = await manager.startSession(deviceId: deviceId, locallyInitiated: true)
                            }
                        }
                    } label: {
                        Label(
                            manager.isActive ? "Stop Remote Workstation" : "Start Remote Workstation",
                            systemImage: manager.isActive ? "stop.fill" : "play.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(manager.isActive ? ContinuityTheme.crimson : ContinuityTheme.emerald)
                    .controlSize(.small)
                    .accessibilityLabel(manager.isActive ? "Stop Remote Workstation server" : "Start Remote Workstation server")

                    if manager.isActive {
                        ContinuityStatusPill(
                            title: "\(manager.activeCodec.wireName.uppercased()) · \(Int(manager.actualFps.rounded())) fps",
                            tint: ContinuityTheme.emerald
                        )
                        if manager.powerAssertionActive {
                            ContinuityStatusPill(title: "Awake Lock", symbol: "bolt.shield.fill", tint: ContinuityTheme.skyBlue)
                        }
                        if manager.privacyCurtainActive {
                            ContinuityStatusPill(title: "Curtain On", symbol: "eye.slash.fill", tint: ContinuityTheme.amber)
                        }
                    }

                    Spacer()

                    Button {
                        manager.refreshPermissionsAndTopology()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Re-scan connected displays and macOS permissions")
                    .accessibilityLabel("Refresh displays and permissions")
                }

                // Display Mode, Resolution, FPS & HiDPI Controls
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Picker("Display Mode", selection: $manager.selectedDisplayMode) {
                            ForEach(MacRemoteDesktopDisplayMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .accessibilityLabel("Display Mode")

                        Picker("Resolution", selection: $manager.selectedResolution) {
                            ForEach(MacRemoteDesktopResolutionPreset.allCases) { preset in
                                Text(preset.label).tag(preset)
                            }
                        }
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .accessibilityLabel("Target Resolution")
                    }

                    HStack(spacing: 12) {
                        Picker("Frame Rate", selection: $manager.selectedFps) {
                            Text("30 FPS").tag(30)
                            Text("60 FPS").tag(60)
                        }
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                        .frame(maxWidth: 160)
                        .accessibilityLabel("Frame Rate")

                        Toggle("HiDPI (Retina 2×)", isOn: $manager.hiDpiEnabled)
                            .toggleStyle(.switch)
                            .controlSize(.small)

                        Toggle("Stream Mac Audio", isOn: $manager.reverseAudioRequested)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ContinuityTheme.elevatedSurface))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))

                // Security, Privacy Curtain & Headless Boot Controls
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { manager.privacyCurtainEnabled },
                        set: { manager.setPrivacyCurtainEnabled($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Privacy Curtain (Blackout Physical Mac Monitor)")
                                .font(.caption.weight(.semibold))
                            Text("Hides your physical Mac screen during remote sessions · Press ⌃⌥Esc on Mac to dismiss anytime")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Toggle(isOn: Binding(
                        get: { manager.launchAtLoginEnabled },
                        set: { manager.setLaunchAtLogin($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Launch DroidLink at Login")
                                .font(.caption.weight(.semibold))
                            Text("Registers DroidLink via SMAppService so your headless Mac mini starts ready after login")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Toggle(isOn: $manager.allowUnattendedPinnedPeers) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Allow Unattended Connection from Pinned Paired Peers")
                                .font(.caption.weight(.semibold))
                            Text("Permits mTLS 1.3 pinned Android peers to start Remote Desktop hands-free (logged in Security Audit)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                if let guidance = manager.fallbackGuidance {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(ContinuityTheme.amber)
                        Text(guidance)
                            .font(.caption2)
                            .foregroundStyle(ContinuityTheme.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 8).fill(ContinuityTheme.amber.opacity(0.10)))
                } else if let error = manager.statusError {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(ContinuityTheme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }

                DisclosureGroup("Headless Mac mini Setup & Platform Readiness Guide", isExpanded: $showHeadlessGuide) {
                    VStack(alignment: .leading, spacing: 7) {
                        guideBullet(
                            number: "1",
                            title: "One-Time Monitor Pairing & Permissions",
                            body: "Connect a monitor once to pair your Android device over mTLS 1.3 and grant macOS Screen & System Audio Recording plus Accessibility permissions to DroidLink."
                        )
                        guideBullet(
                            number: "2",
                            title: "Active Unlocked User Session Required",
                            body: "macOS WindowServer restricts user-space ScreenCaptureKit video capture and CGEvent input injection on the FileVault pre-boot screen and the macOS Lock Screen. Remote Desktop operates once your user session is unlocked."
                        )
                        guideBullet(
                            number: "3",
                            title: "Cold-Boot Automatic Login & Dummy Plug Fallback",
                            body: "For fully unattended reboots, macOS Automatic Login requires FileVault OFF (weigh physical security carefully). If a future macOS update restricts software CGVirtualDisplay allocation, an inexpensive HDMI/USB-C EDID dummy plug guarantees hardware GPU output."
                        )
                    }
                    .padding(.top, 6)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(ContinuityTheme.skyBlue)
            }
        }
    }

    private func guideBullet(number: String, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(number)
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(ContinuityTheme.skyBlue)
                .frame(width: 18, height: 18)
                .background(Circle().fill(ContinuityTheme.skyBlue.opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(body)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
