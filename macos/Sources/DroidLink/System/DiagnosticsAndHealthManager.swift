// Built with DroidLink by Vaibhav Tripathi.

import Combine
import DroidLinkCore
import Foundation
#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
#endif

// MARK: - Local Extension Circuit-Breaker ([FEAT-22])

/// macOS extension subsystems protected by the Local Extension Circuit-Breaker.
public enum ProtectedExtensionKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case cameraExtension = "camera_extension"
    case audioDriver = "audio_driver"
    case fileProvider = "file_provider"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cameraExtension: return "Virtual Camera Extension"
        case .audioDriver: return "Virtual Audio HAL Driver"
        case .fileProvider: return "Finder FileProvider Extension"
        }
    }

    public var safeFallbackDescription: String {
        switch self {
        case .cameraExtension: return "Switched to in-app H.264 preview window fallback"
        case .audioDriver: return "Switched to local AVAudioEngine playback fallback"
        case .fileProvider: return "Switched to built-in DroidLink Wireless File Browser fallback"
        }
    }
}

public enum ExtensionCircuitState: Equatable, Sendable {
    case closed
    case open(reason: String, openedAtEpochSeconds: Int64, cooldownUntilEpochSeconds: Int64)
    case halfOpen

    public var isOpen: Bool {
        if case .open = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .closed: return "Healthy"
        case .open: return "Tripped (Safe Fallback)"
        case .halfOpen: return "Probing Recovery"
        }
    }
}

public struct ExtensionRecoveryBanner: Equatable, Identifiable, Sendable {
    public var id: String { extensionKind.rawValue }
    public let extensionKind: ProtectedExtensionKind
    public let reason: String
    public let crashCount: Int
    public let fallbackAction: String
    public let cooldownUntilEpochSeconds: Int64

    public init(
        extensionKind: ProtectedExtensionKind,
        reason: String,
        crashCount: Int,
        fallbackAction: String,
        cooldownUntilEpochSeconds: Int64
    ) {
        self.extensionKind = extensionKind
        self.reason = reason
        self.crashCount = crashCount
        self.fallbackAction = fallbackAction
        self.cooldownUntilEpochSeconds = cooldownUntilEpochSeconds
    }
}

/// Deterministic Local Extension Circuit-Breaker (`[FEAT-22]`).
/// Tracks crashes/IPC failures in Camera, Audio HAL, and FileProvider extensions within a sliding time window,
/// trips to `.open` once `crashThreshold` is reached, activates safe fallback behavior, and exposes a recovery banner.
@MainActor
public final class ExtensionCircuitBreaker: ObservableObject {
    @Published public private(set) var states: [ProtectedExtensionKind: ExtensionCircuitState]
    @Published public private(set) var activeRecoveryBanners: [ExtensionRecoveryBanner] = []

    public let crashThreshold: Int
    public let slidingWindowSeconds: Int64
    public let cooldownSeconds: Int64

    private var crashTimestamps: [ProtectedExtensionKind: [Int64]] = [:]
    private let clock: @Sendable () -> Int64

    public init(
        crashThreshold: Int = 3,
        slidingWindowSeconds: Int64 = 120,
        cooldownSeconds: Int64 = 300,
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) }
    ) {
        self.crashThreshold = max(1, crashThreshold)
        self.slidingWindowSeconds = max(10, slidingWindowSeconds)
        self.cooldownSeconds = max(10, cooldownSeconds)
        self.clock = clock

        var initial: [ProtectedExtensionKind: ExtensionCircuitState] = [:]
        for kind in ProtectedExtensionKind.allCases {
            initial[kind] = .closed
        }
        self.states = initial
    }

    public func state(for kind: ProtectedExtensionKind) -> ExtensionCircuitState {
        states[kind] ?? .closed
    }

    /// Returns `true` if the extension may be invoked; automatically advances expired `.open` circuits to `.halfOpen`.
    @discardableResult
    public func allowExecution(for kind: ProtectedExtensionKind) -> Bool {
        let now = clock()
        switch states[kind] ?? .closed {
        case .closed, .halfOpen:
            return true
        case .open(_, _, let cooldownUntil):
            if now >= cooldownUntil {
                states[kind] = .halfOpen
                return true
            }
            return false
        }
    }

    /// Records a crash or fatal IPC timeout for `kind`. Trips the circuit to `.open` when crashes in the
    /// sliding window reach `crashThreshold` (or immediately if a `.halfOpen` probe fails).
    @discardableResult
    public func recordCrash(for kind: ProtectedExtensionKind, reason: String) -> ExtensionCircuitState {
        let now = clock()
        let cutoff = now - slidingWindowSeconds
        var stamps = (crashTimestamps[kind] ?? []).filter { $0 >= cutoff }
        stamps.append(now)
        crashTimestamps[kind] = stamps

        let wasHalfOpen = (states[kind] == .halfOpen)
        if wasHalfOpen || stamps.count >= crashThreshold {
            let cooldownUntil = now + cooldownSeconds
            let openState = ExtensionCircuitState.open(
                reason: reason,
                openedAtEpochSeconds: now,
                cooldownUntilEpochSeconds: cooldownUntil
            )
            states[kind] = openState
            let banner = ExtensionRecoveryBanner(
                extensionKind: kind,
                reason: reason,
                crashCount: stamps.count,
                fallbackAction: kind.safeFallbackDescription,
                cooldownUntilEpochSeconds: cooldownUntil
            )
            activeRecoveryBanners.removeAll { $0.extensionKind == kind }
            activeRecoveryBanners.append(banner)
            return openState
        }

        return states[kind] ?? .closed
    }

    /// Marks an extension operation healthy, closing `.halfOpen` circuits and clearing any recovery banner.
    public func recordSuccess(for kind: ProtectedExtensionKind) {
        if states[kind] != .closed {
            states[kind] = .closed
            crashTimestamps[kind] = []
            activeRecoveryBanners.removeAll { $0.extensionKind == kind }
        }
    }

    /// Explicit user recovery action from the recovery banner to re-enable the extension immediately.
    public func resetAndRecover(_ kind: ProtectedExtensionKind) {
        states[kind] = .closed
        crashTimestamps[kind] = []
        activeRecoveryBanners.removeAll { $0.extensionKind == kind }
    }
}

// MARK: - Guided Permission Health & Privacy-Safe Diagnostics ([FEAT-17])

public enum PermissionHealthLevel: String, Codable, Equatable, Sendable {
    case granted = "Granted"
    case needsSetup = "Needs Setup"
    case degraded = "Degraded"
    case unavailable = "Unavailable"
}

public struct PermissionHealthItem: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let status: PermissionHealthLevel
    public let detail: String
    public let settingsDeepLink: String?

    public init(
        id: String,
        title: String,
        status: PermissionHealthLevel,
        detail: String,
        settingsDeepLink: String? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.detail = detail
        self.settingsDeepLink = settingsDeepLink
    }
}

/// Privacy-safe Diagnostic Bundle written locally on 1-click export (all IPs, tokens, and clipboards redacted).
public struct RedactedDiagnosticBundle: Codable, Equatable, Sendable {
    public let generatedAtIso8601: String
    public let appVersion: String
    public let protocolVersion: Int
    public let macOsVersion: String
    public let transportMode: String
    public let mtlsPinnedPeerCount: Int
    public let rttMs: Double?
    public let ecoPowerState: String
    public let ecoPowerProfile: String
    public let lanOnlyStrictMode: Bool
    public let pendingOfflineQueueCount: Int
    public let auditChainValid: Bool
    public let permissionHealth: [PermissionHealthItem]
    public let circuitBreakerStates: [String: String]
    public let recentRedactedEvents: [String]
}

/// Diagnostics, Guided Permission Health & Privacy-Safe Bundle Exporter (`[FEAT-17]` & `[FEAT-22]`).
@MainActor
public final class DiagnosticsAndHealthManager: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var permissionItems: [PermissionHealthItem] = []
    @Published public private(set) var liveTransportMode: String = "disconnected"
    @Published public private(set) var liveRttMs: Double?
    @Published public private(set) var mtlsStatusLabel: String = "mTLS 1.3 ECDSA P-256 Ready"
    @Published public private(set) var lastPeerDiagnosticsReport: DiagnosticsReportPayload?
    @Published public private(set) var lastExportedBundleURL: URL?

    public let handledTypes: Set<MessageType> = [.diagnosticsRequest, .diagnosticsReport]
    public let circuitBreaker: ExtensionCircuitBreaker

    private weak var router: DroidLinkTransportRouter?
    private let launchDate = Date()
    private var recentEvents: [String] = []
    private let maxRecentEvents = 80

    // Injectable permission probes for deterministic unit testing
    public var accessibilityProbe: () -> Bool
    public var screenRecordingProbe: () -> Bool
    public var cameraExtensionStatusProvider: () -> PermissionHealthLevel
    public var audioDriverStatusProvider: () -> PermissionHealthLevel
    public var fileProviderStatusProvider: () -> PermissionHealthLevel
    public var focusShortcutsStatusProvider: () -> PermissionHealthLevel
    public var telemetryContextProvider: () -> (
        mtlsPinnedPeerCount: Int,
        ecoPowerState: String,
        ecoPowerProfile: String,
        bleActive: Bool,
        pendingOfflineQueueCount: Int,
        lanOnlyStrictMode: Bool,
        auditChainValid: Bool
    )

    public init(
        router: DroidLinkTransportRouter? = nil,
        circuitBreaker: ExtensionCircuitBreaker? = nil,
        accessibilityProbe: (() -> Bool)? = nil,
        screenRecordingProbe: (() -> Bool)? = nil,
        cameraExtensionStatusProvider: (() -> PermissionHealthLevel)? = nil,
        audioDriverStatusProvider: (() -> PermissionHealthLevel)? = nil,
        fileProviderStatusProvider: (() -> PermissionHealthLevel)? = nil,
        focusShortcutsStatusProvider: (() -> PermissionHealthLevel)? = nil,
        telemetryContextProvider: (() -> (Int, String, String, Bool, Int, Bool, Bool))? = nil
    ) {
        self.router = router
        self.circuitBreaker = circuitBreaker ?? ExtensionCircuitBreaker()
        self.accessibilityProbe = accessibilityProbe ?? {
            #if os(macOS)
            return AXIsProcessTrusted()
            #else
            return false
            #endif
        }
        self.screenRecordingProbe = screenRecordingProbe ?? {
            #if os(macOS)
            return CGPreflightScreenCaptureAccess()
            #else
            return false
            #endif
        }
        self.cameraExtensionStatusProvider = cameraExtensionStatusProvider ?? { .needsSetup }
        self.audioDriverStatusProvider = audioDriverStatusProvider ?? { .needsSetup }
        self.fileProviderStatusProvider = fileProviderStatusProvider ?? { .needsSetup }
        self.focusShortcutsStatusProvider = focusShortcutsStatusProvider ?? { .needsSetup }
        self.telemetryContextProvider = telemetryContextProvider ?? {
            (0, EcoPowerState.activeSession.rawValue, EcoPowerProfile.balancedAuto.rawValue, false, 0, false, true)
        }
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func updateLiveTelemetry(transportMode: String, rttMs: Double?, mtlsLabel: String? = nil) {
        liveTransportMode = transportMode
        if let rttMs { liveRttMs = rttMs }
        if let mtlsLabel { mtlsStatusLabel = mtlsLabel }
    }

    public func recordEvent(_ message: String) {
        let sanitized = Self.redactSensitiveTokens(message)
        let ts = ISO8601DateFormatter().string(from: Date())
        recentEvents.append("[\(ts)] \(sanitized)")
        if recentEvents.count > maxRecentEvents {
            recentEvents.removeFirst(recentEvents.count - maxRecentEvents)
        }
    }

    /// Runs guided checks for macOS Accessibility, Screen Recording, Camera/Audio/FileProvider Extensions,
    /// and Focus Shortcuts, integrating circuit-breaker health automatically.
    @discardableResult
    public func refreshPermissionHealth() -> [PermissionHealthItem] {
        let axGranted = accessibilityProbe()
        let srGranted = screenRecordingProbe()

        let camStatus: PermissionHealthLevel = circuitBreaker.state(for: .cameraExtension).isOpen
            ? .degraded
            : cameraExtensionStatusProvider()
        let audioStatus: PermissionHealthLevel = circuitBreaker.state(for: .audioDriver).isOpen
            ? .degraded
            : audioDriverStatusProvider()
        let fpStatus: PermissionHealthLevel = circuitBreaker.state(for: .fileProvider).isOpen
            ? .degraded
            : fileProviderStatusProvider()
        let shortcutsStatus = focusShortcutsStatusProvider()

        let items: [PermissionHealthItem] = [
            PermissionHealthItem(
                id: "accessibility",
                title: "macOS Accessibility",
                status: axGranted ? .granted : .needsSetup,
                detail: axGranted
                    ? "Enabled for Wireless Trackpad, Universal Control, and OTP Auto-Paste."
                    : "Grant DroidLink in System Settings → Privacy & Security → Accessibility.",
                settingsDeepLink: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            ),
            PermissionHealthItem(
                id: "screen_recording",
                title: "Screen Recording",
                status: srGranted ? .granted : .needsSetup,
                detail: srGranted
                    ? "Enabled for Reverse Audio capture and Extended Display streaming."
                    : "Grant DroidLink in System Settings → Privacy & Security → Screen Recording.",
                settingsDeepLink: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
            ),
            PermissionHealthItem(
                id: "camera_extension",
                title: "Virtual Camera Extension",
                status: camStatus,
                detail: camStatus == .degraded
                    ? ProtectedExtensionKind.cameraExtension.safeFallbackDescription
                    : (camStatus == .granted ? "DroidLink Virtual Camera active in CoreMediaIO." : "Activate Camera Extension in System Settings → Login Items & Extensions."),
                settingsDeepLink: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
            ),
            PermissionHealthItem(
                id: "audio_driver",
                title: "Virtual Audio HAL Driver",
                status: audioStatus,
                detail: audioStatus == .degraded
                    ? ProtectedExtensionKind.audioDriver.safeFallbackDescription
                    : (audioStatus == .granted ? "DroidLinkAudio.driver loaded by CoreAudio." : "Install DroidLink Virtual Mic HAL driver."),
                settingsDeepLink: nil
            ),
            PermissionHealthItem(
                id: "file_provider",
                title: "Finder FileProvider Extension",
                status: fpStatus,
                detail: fpStatus == .degraded
                    ? ProtectedExtensionKind.fileProvider.safeFallbackDescription
                    : (fpStatus == .granted ? "Android storage domain mounted in Finder." : "Enable DroidLink FileProvider or use built-in Wireless File Browser."),
                settingsDeepLink: nil
            ),
            PermissionHealthItem(
                id: "focus_shortcuts",
                title: "Focus / DND Shortcuts",
                status: shortcutsStatus,
                detail: shortcutsStatus == .granted
                    ? "\"DroidLink Focus On\" and \"DroidLink Focus Off\" shortcuts are installed."
                    : "Install the Focus Shortcuts with 1-click guided setup for Phone → Mac DND sync.",
                settingsDeepLink: "shortcuts://"
            )
        ]

        permissionItems = items
        return items
    }

    public func openSystemSettings(for item: PermissionHealthItem) {
        #if os(macOS)
        guard let link = item.settingsDeepLink, let url = URL(string: link) else { return }
        NSWorkspace.shared.open(url)
        #endif
    }

    // MARK: - Protocol V2 Diagnostics Wire Handling

    public func requestPeerDiagnostics(deviceId: String? = nil) {
        Task {
            try? await router?.send(
                type: .diagnosticsRequest,
                payload: DiagnosticsRequestPayload(includeTransportMetrics: true, includeRecentLogs: false),
                toDeviceId: deviceId
            )
        }
    }

    public func buildDiagnosticsReport(requestId: String) -> DiagnosticsReportPayload {
        let ctx = telemetryContextProvider()
        var warnings: [String] = []
        for banner in circuitBreaker.activeRecoveryBanners {
            warnings.append("\(banner.extensionKind.displayName) circuit open: \(banner.reason)")
        }
        if !ctx.auditChainValid {
            warnings.append("Local security audit log chain integrity warning")
        }
        let uptime = max(0, Int64(Date().timeIntervalSince(launchDate)))
        return DiagnosticsReportPayload(
            requestId: requestId,
            appVersion: DroidLinkAppMetadata.appVersion,
            protocolVersion: DroidLinkPorts.protocolVersion,
            platform: "macos",
            transportMode: liveTransportMode,
            rttMs: liveRttMs,
            packetLossPercent: nil,
            throughputMbps: nil,
            ecoPowerState: ctx.ecoPowerState,
            ecoPowerProfile: ctx.ecoPowerProfile,
            bleActive: ctx.bleActive,
            pendingOfflineQueueCount: ctx.pendingOfflineQueueCount,
            uptimeSeconds: uptime,
            warnings: warnings
        )
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .diagnosticsRequest:
            guard let req = try? envelope.decodePayload(DiagnosticsRequestPayload.self) else { return }
            let report = buildDiagnosticsReport(requestId: req.requestId)
            try? await router?.send(type: .diagnosticsReport, payload: report, toDeviceId: envelope.deviceId)

        case .diagnosticsReport:
            guard let report = try? envelope.decodePayload(DiagnosticsReportPayload.self) else { return }
            lastPeerDiagnosticsReport = report

        default:
            break
        }
    }

    // MARK: - 1-Click Privacy-Safe Local Diagnostic Bundle Exporter

    public func buildRedactedBundle() -> RedactedDiagnosticBundle {
        let items = refreshPermissionHealth()
        let ctx = telemetryContextProvider()
        var cbSummary: [String: String] = [:]
        for kind in ProtectedExtensionKind.allCases {
            cbSummary[kind.rawValue] = circuitBreaker.state(for: kind).label
        }
        return RedactedDiagnosticBundle(
            generatedAtIso8601: ISO8601DateFormatter().string(from: Date()),
            appVersion: DroidLinkAppMetadata.appVersion,
            protocolVersion: DroidLinkPorts.protocolVersion,
            macOsVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            transportMode: liveTransportMode,
            mtlsPinnedPeerCount: ctx.mtlsPinnedPeerCount,
            rttMs: liveRttMs,
            ecoPowerState: ctx.ecoPowerState,
            ecoPowerProfile: ctx.ecoPowerProfile,
            lanOnlyStrictMode: ctx.lanOnlyStrictMode,
            pendingOfflineQueueCount: ctx.pendingOfflineQueueCount,
            auditChainValid: ctx.auditChainValid,
            permissionHealth: items,
            circuitBreakerStates: cbSummary,
            recentRedactedEvents: recentEvents
        )
    }

    /// Exports a privacy-safe JSON diagnostic bundle to `destinationDirectory` (defaults to `~/Downloads`).
    /// Never contains IP addresses, pairing tokens, certificate private keys, or clipboard contents.
    @discardableResult
    public func exportLocalDiagnosticBundle(to destinationDirectory: URL? = nil) throws -> URL {
        let dir = destinationDirectory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let stamp = Int64(Date().timeIntervalSince1970)
        let fileURL = dir.appendingPathComponent("DroidLink-Diagnostics-v\(DroidLinkAppMetadata.appVersion)-\(stamp).json")
        let bundle = buildRedactedBundle()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(bundle)
        try data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        lastExportedBundleURL = fileURL
        return fileURL
    }

    /// Scrubs IPv4 addresses, hex fingerprints/tokens (>= 16 hex chars), and `token=`/`pin=`/`otp=` query fragments.
    public static func redactSensitiveTokens(_ raw: String) -> String {
        var result = raw
        let patterns: [(String, String)] = [
            (#"\b(?:\d{1,3}\.){3}\d{1,3}\b"#, "<redacted-ip>"),
            (#"\b[0-9A-Fa-f]{16,}\b"#, "<redacted-hex>"),
            (#"(?i)(token|pin|otp|secret|passphrase|password|clipboard)=([^\s&;,]+)"#, "$1=<redacted>")
        ]
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..<result.endIndex, in: result)
                result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: replacement)
            }
        }
        return result
    }
}
