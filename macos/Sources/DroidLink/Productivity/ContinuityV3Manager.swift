// Built with DroidLink by Vaibhav Tripathi.

import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import DroidLinkCore
import Foundation
import IOKit.pwr_mgt
import UserNotifications

/// macOS DroidLink v3.1.0 Continuity & Productivity Coordinator (`[FEAT-19]`):
/// - Cross-Device Handoff (Browser URL & Text Draft continuation)
/// - Dedicated Browser Tab Handoff (`browser_tab_handoff` / `browser_tab_ack`) with offline queueing
/// - Smart OTP Auto-Fill State (60s auto-expiring banner, concealed/transient pasteboard copy, 1-click Cmd+V paste)
/// - Strictly Allowlisted Mac Quick Actions (Lock, Sleep, Native IOKit Caffeine, Screenshot, Mute, Dark Mode)
/// - Bidirectional Shared Focus / Pomodoro Timer
@MainActor
public final class ContinuityV3Manager: ObservableObject, DroidLinkFeatureModule {
    public static let defaultOtpExpirySeconds: Int = 60

    public let handledTypes: Set<MessageType> = [
        .handoffActivity,
        .handoffResume,
        .macActionExec,
        .otpCodeBridge,
        .otpAutofillRequest,
        .otpAutofillResult,
        .browserTabHandoff,
        .browserTabAck,
        .focusTimerSync
    ]

    @Published public private(set) var incomingHandoff: HandoffActivityPayload?
    @Published public private(set) var incomingBrowserTab: BrowserTabHandoffPayload?
    @Published public private(set) var lastBrowserTabAck: BrowserTabAckPayload?
    @Published public private(set) var activeOtp: OtpCodeBridgePayload?
    @Published public private(set) var otpSecondsRemaining: Int = 0
    @Published public private(set) var caffeineActive: Bool = false
    @Published public private(set) var lastActionStatus: String?
    @Published public var autoOpenBrowserTabs: Bool = true
    @Published public private(set) var focusTimer: FocusTimerSyncPayload = FocusTimerSyncPayload(
        sessionId: "idle",
        label: "Deep Focus",
        phase: "idle",
        durationSeconds: 1500,
        remainingSeconds: 1500,
        isRunning: false,
        autoDndEnabled: true
    )

    public var onCapturedScreenshot: ((URL, String?) -> Void)?
    public var onAutoDndToggle: ((Bool) -> Void)?
    /// Injectable URL opener so unit tests can verify browser tab handoff without launching Safari/Chrome.
    public var urlOpener: (URL) -> Bool = { url in
        NSWorkspace.shared.open(url)
    }
    /// Injectable pasteboard writer & Cmd+V synthesizer for deterministic testing.
    public var pasteKeystrokeSynthesizer: (() -> Bool)?

    public weak var offlineQueue: OfflineQueueCoordinator?
    public var isConnectedProvider: () -> Bool = { true }

    private weak var router: DroidLinkTransportRouter?
    private let hasValidBundle: Bool
    private nonisolated(unsafe) var caffeineAssertionId: IOPMAssertionID = 0
    private nonisolated(unsafe) var focusTickTimer: Timer?
    private nonisolated(unsafe) var otpExpiryTimer: Timer?
    private var activeOtpDeadline: Date?

    public init(router: DroidLinkTransportRouter) {
        self.router = router
        self.hasValidBundle = Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    deinit {
        focusTickTimer?.invalidate()
        otpExpiryTimer?.invalidate()
        if caffeineAssertionId != 0 {
            IOPMAssertionRelease(caffeineAssertionId)
        }
    }

    // MARK: - Cross-Device Handoff & Browser Tab Handoff (`[FEAT-19]`)

    public func broadcastHandoffUrl(_ urlString: String, title: String? = nil, toDeviceId: String? = nil) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return
        }
        let hostTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (hostTitle?.isEmpty == false ? hostTitle! : nil)
            ?? url.host?.replacingOccurrences(of: "www.", with: "")
            ?? "Web Page"

        let payload = HandoffActivityPayload(
            activityId: UUID().uuidString,
            kind: "browser_url",
            title: resolvedTitle,
            url: trimmed,
            textSnippet: nil,
            sourceDeviceName: Host.current().localizedName ?? "Mac",
            sourcePlatform: "macos",
            expiresAtMs: Int64((Date().timeIntervalSince1970 + 300) * 1000)
        )
        Task { [weak router] in
            try? await router?.send(type: .handoffActivity, payload: payload, toDeviceId: toDeviceId)
        }
    }

    /// `[FEAT-19]` Sends a browser tab URL to Android immediately when connected, or queues it in
    /// `OfflineQueueCoordinator` for automatic delivery upon reconnect.
    @discardableResult
    public func sendBrowserTabHandoff(
        url urlString: String,
        title: String? = nil,
        browserName: String = "Safari",
        openImmediately: Bool = true,
        toDeviceId: String? = nil
    ) -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }

        let resolvedTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
            : (url.host?.replacingOccurrences(of: "www.", with: "") ?? "Browser Tab")

        if !isConnectedProvider(), let offlineQueue {
            _ = try? offlineQueue.enqueueBrowserLink(
                url: trimmed,
                title: resolvedTitle,
                browserName: browserName,
                peerDeviceId: toDeviceId ?? "default_peer"
            )
            lastActionStatus = "Queued browser tab for reconnect: \(resolvedTitle)"
            return true
        }

        let payload = BrowserTabHandoffPayload(
            url: trimmed,
            title: resolvedTitle,
            browserName: browserName,
            sourcePlatform: "macos",
            openImmediately: openImmediately
        )
        Task { [weak router] in
            try? await router?.send(type: .browserTabHandoff, payload: payload, toDeviceId: toDeviceId)
        }
        lastActionStatus = "Sent tab “\(resolvedTitle)” to Android"
        return true
    }

    @discardableResult
    public func openIncomingBrowserTab() -> Bool {
        guard let tab = incomingBrowserTab else { return false }
        incomingBrowserTab = nil
        guard let url = URL(string: tab.url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }
        let opened = urlOpener(url)
        let ack = BrowserTabAckPayload(
            handoffId: tab.handoffId,
            opened: opened,
            targetBrowser: "Default macOS Browser",
            errorMessage: opened ? nil : "Failed to open URL"
        )
        Task { [weak router] in
            try? await router?.send(type: .browserTabAck, payload: ack, toDeviceId: nil)
        }
        return opened
    }

    public func dismissIncomingBrowserTab() {
        incomingBrowserTab = nil
    }

    public func resumeIncomingHandoff() {
        guard let activity = incomingHandoff else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        incomingHandoff = nil
        guard activity.expiresAtMs > nowMs else { return }

        if let urlStr = activity.url?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: urlStr),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            _ = urlOpener(url)
        } else if let snippet = activity.textSnippet, !snippet.isEmpty {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(snippet, forType: .string)
        }

        let ack = HandoffResumePayload(activityId: activity.activityId, accepted: true, targetPlatform: "macos")
        Task { [weak router] in
            try? await router?.send(type: .handoffResume, payload: ack, toDeviceId: nil)
        }
    }

    public func dismissIncomingHandoff() {
        incomingHandoff = nil
    }

    // MARK: - Smart OTP Auto-Fill State (60s Auto-Expire + Concealed Copy + 1-Click Paste)

    public func requestOtpAutofill(domain: String? = nil, appName: String? = nil, toDeviceId: String? = nil) {
        let req = OtpAutofillRequestPayload(
            domain: domain,
            appName: appName,
            maxAgeSeconds: Self.defaultOtpExpirySeconds
        )
        Task { [weak router] in
            try? await router?.send(type: .otpAutofillRequest, payload: req, toDeviceId: toDeviceId)
        }
    }

    public func copyActiveOtpToPasteboard() {
        guard let otp = activeOtp else { return }
        writeConcealedOtpToPasteboard(otp.code)
        lastActionStatus = "Copied 2FA code from \(otp.sender)"
        clearActiveOtp()
    }

    /// `[FEAT-19]` 1-click Copy + Paste into the currently focused macOS text field (uses Accessibility `CGEvent` Cmd+V when granted).
    @discardableResult
    public func pasteActiveOtp() -> Bool {
        guard let otp = activeOtp else { return false }
        writeConcealedOtpToPasteboard(otp.code)
        let pasted: Bool
        if let pasteKeystrokeSynthesizer {
            pasted = pasteKeystrokeSynthesizer()
        } else {
            pasted = Self.synthesizeCommandVPaste()
        }
        lastActionStatus = pasted
            ? "Auto-filled 2FA code from \(otp.sender)"
            : "Copied 2FA code from \(otp.sender) (press ⌘V to paste)"
        clearActiveOtp()
        return pasted
    }

    private func writeConcealedOtpToPasteboard(_ code: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(code, forType: .string)
        // Mark transient & concealed so clipboard history managers & DroidLink clipboard sync do not leak 2FA codes
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pb.writeObjects([item])
    }

    private static func synthesizeCommandVPaste() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        guard let src = CGEventSource(stateID: .hidSystemState),
              let vDown = CGEvent(keyboardEventSource: src, virtualKey: 0x09, keyDown: true),
              let vUp = CGEvent(keyboardEventSource: src, virtualKey: 0x09, keyDown: false) else {
            return false
        }
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        vDown.post(tap: .cghidEventTap)
        vUp.post(tap: .cghidEventTap)
        return true
    }

    public func clearActiveOtp() {
        otpExpiryTimer?.invalidate()
        otpExpiryTimer = nil
        activeOtpDeadline = nil
        activeOtp = nil
        otpSecondsRemaining = 0
    }

    /// Evaluates OTP expiration against an explicit timestamp (used by the 1s timer and deterministic tests).
    public func evaluateOtpExpiration(now: Date = Date()) {
        guard activeOtp != nil, let deadline = activeOtpDeadline else {
            clearActiveOtp()
            return
        }
        let remSec = Int(ceil(deadline.timeIntervalSince(now)))
        if remSec <= 0 {
            clearActiveOtp()
        } else {
            otpSecondsRemaining = remSec
        }
    }

    // MARK: - Shared Focus / Pomodoro Timer

    public func startFocusSession(durationMinutes: Int = 25, label: String = "Deep Focus", phase: String = "focus", autoDnd: Bool = true) {
        let totalSec = max(60, min(10_800, durationMinutes * 60))
        let state = FocusTimerSyncPayload(
            sessionId: UUID().uuidString,
            label: label,
            phase: phase,
            durationSeconds: totalSec,
            remainingSeconds: totalSec,
            isRunning: true,
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            autoDndEnabled: autoDnd
        )
        applyFocusState(state, broadcast: true)
    }

    public func toggleFocusPause() {
        if focusTimer.phase == "idle" || focusTimer.remainingSeconds <= 0 {
            startFocusSession()
            return
        }
        let next = FocusTimerSyncPayload(
            sessionId: focusTimer.sessionId,
            label: focusTimer.label,
            phase: focusTimer.phase,
            durationSeconds: focusTimer.durationSeconds,
            remainingSeconds: focusTimer.remainingSeconds,
            isRunning: !focusTimer.isRunning,
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            autoDndEnabled: focusTimer.autoDndEnabled
        )
        applyFocusState(next, broadcast: true)
    }

    public func resetFocusTimer() {
        let next = FocusTimerSyncPayload(
            sessionId: focusTimer.sessionId,
            label: "Deep Focus",
            phase: "idle",
            durationSeconds: 1500,
            remainingSeconds: 1500,
            isRunning: false,
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            autoDndEnabled: focusTimer.autoDndEnabled
        )
        applyFocusState(next, broadcast: true)
    }

    // MARK: - DroidLinkFeatureModule

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .handoffActivity:
            guard let activity = try? envelope.decodePayload(HandoffActivityPayload.self) else { return }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            guard activity.expiresAtMs > nowMs else { return }
            incomingHandoff = activity

        case .handoffResume:
            break

        case .otpCodeBridge:
            guard let otp = try? envelope.decodePayload(OtpCodeBridgePayload.self) else { return }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            guard otp.expiresAtMs > nowMs else { return }
            presentEphemeralOtp(otp)

        case .otpAutofillResult:
            guard let result = try? envelope.decodePayload(OtpAutofillResultPayload.self) else { return }
            guard !result.code.isEmpty else { return }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            guard result.expiresAtMs > nowMs else { return }
            let bridged = OtpCodeBridgePayload(
                otpId: result.otpId,
                code: result.code,
                sender: result.sender,
                appName: result.domainHint ?? "Smart OTP Auto-Fill",
                expiresAtMs: result.expiresAtMs
            )
            presentEphemeralOtp(bridged)

        case .browserTabHandoff:
            guard let tab = try? envelope.decodePayload(BrowserTabHandoffPayload.self) else { return }
            guard let url = URL(string: tab.url.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                let rej = BrowserTabAckPayload(
                    handoffId: tab.handoffId,
                    opened: false,
                    targetBrowser: nil,
                    errorMessage: "Only http/https URLs are permitted"
                )
                try? await router?.send(type: .browserTabAck, payload: rej, toDeviceId: envelope.deviceId)
                return
            }
            if tab.openImmediately && autoOpenBrowserTabs {
                let opened = urlOpener(url)
                let ack = BrowserTabAckPayload(
                    handoffId: tab.handoffId,
                    opened: opened,
                    targetBrowser: "Default macOS Browser",
                    errorMessage: opened ? nil : "Unable to open URL"
                )
                lastActionStatus = opened ? "Opened tab: \(tab.title)" : "Failed to open tab"
                try? await router?.send(type: .browserTabAck, payload: ack, toDeviceId: envelope.deviceId)
            } else {
                incomingBrowserTab = tab
            }

        case .browserTabAck:
            if let ack = try? envelope.decodePayload(BrowserTabAckPayload.self) {
                lastBrowserTabAck = ack
            }

        case .macActionExec:
            guard let req = try? envelope.decodePayload(MacActionExecPayload.self) else { return }
            let result = executeAllowlistedMacAction(req, requesterDeviceId: envelope.deviceId)
            lastActionStatus = result.message
            try? await router?.send(type: .macActionResult, payload: result, toDeviceId: envelope.deviceId)

        case .focusTimerSync:
            guard let remote = try? envelope.decodePayload(FocusTimerSyncPayload.self) else { return }
            applyFocusState(remote, broadcast: false)

        default:
            break
        }
    }

    // MARK: - Strictly Allowlisted Mac Action Executor

    private func executeAllowlistedMacAction(_ req: MacActionExecPayload, requesterDeviceId: String) -> MacActionResultPayload {
        switch req.actionKind.lowercased() {
        case "lock_screen":
            let ok = runStaticProcess(
                executable: "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession",
                arguments: ["-suspend"]
            ) || runStaticProcess(executable: "/usr/bin/pmset", arguments: ["displaysleepnow"])
            return MacActionResultPayload(
                actionId: req.actionId,
                actionKind: req.actionKind,
                success: ok,
                message: ok ? "Mac screen locked" : "Unable to lock Mac screen"
            )

        case "sleep_display":
            let ok = runStaticProcess(executable: "/usr/bin/pmset", arguments: ["displaysleepnow"])
            return MacActionResultPayload(
                actionId: req.actionId,
                actionKind: req.actionKind,
                success: ok,
                message: ok ? "Mac display sleeping" : "Failed to sleep display"
            )

        case "toggle_caffeine":
            let active = toggleNativeCaffeine()
            return MacActionResultPayload(
                actionId: req.actionId,
                actionKind: req.actionKind,
                success: true,
                message: active ? "Mac Keep Awake enabled" : "Mac Keep Awake disabled",
                caffeineActive: active
            )

        case "capture_screenshot":
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("DroidLink_MacShot_\(Int(Date().timeIntervalSince1970)).png")
            let ok = runStaticProcess(executable: "/usr/sbin/screencapture", arguments: ["-x", tempURL.path])
            if ok && FileManager.default.fileExists(atPath: tempURL.path) {
                onCapturedScreenshot?(tempURL, requesterDeviceId)
                return MacActionResultPayload(
                    actionId: req.actionId,
                    actionKind: req.actionKind,
                    success: true,
                    message: "Captured Mac screenshot & sending to phone"
                )
            }
            return MacActionResultPayload(
                actionId: req.actionId,
                actionKind: req.actionKind,
                success: false,
                message: "Screen Recording permission required for Mac screenshot"
            )

        case "toggle_mute":
            let output = runStaticProcessWithOutput(
                executable: "/usr/bin/osascript",
                arguments: ["-e", "set m to output muted of (get volume settings)\nset volume output muted (not m)\nreturn not m"]
            )
            let isMuted = output?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
            return MacActionResultPayload(
                actionId: req.actionId,
                actionKind: req.actionKind,
                success: output != nil,
                message: isMuted ? "Mac audio muted" : "Mac audio unmuted",
                muted: isMuted
            )

        case "toggle_dark_mode":
            let output = runStaticProcessWithOutput(
                executable: "/usr/bin/osascript",
                arguments: ["-e", "tell application \"System Events\" to tell appearance preferences\nset dark mode to not dark mode\nreturn dark mode\nend tell"]
            )
            let isDark = output?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
            return MacActionResultPayload(
                actionId: req.actionId,
                actionKind: req.actionKind,
                success: output != nil,
                message: isDark ? "Mac Dark Mode enabled" : "Mac Light Mode enabled",
                darkModeEnabled: isDark
            )

        case "open_clipboard_url":
            if let arg = req.argument?.trimmingCharacters(in: .whitespacesAndNewlines),
               let url = URL(string: arg),
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                _ = urlOpener(url)
                return MacActionResultPayload(
                    actionId: req.actionId,
                    actionKind: req.actionKind,
                    success: true,
                    message: "Opened link on Mac"
                )
            }
            return MacActionResultPayload(
                actionId: req.actionId,
                actionKind: req.actionKind,
                success: false,
                message: "Valid http/https URL required"
            )

        default:
            return MacActionResultPayload(
                actionId: req.actionId,
                actionKind: req.actionKind,
                success: false,
                message: "Action not in allowlist"
            )
        }
    }

    private func toggleNativeCaffeine() -> Bool {
        if caffeineActive, caffeineAssertionId != 0 {
            IOPMAssertionRelease(caffeineAssertionId)
            caffeineAssertionId = 0
            caffeineActive = false
            return false
        }
        var assertionId: IOPMAssertionID = 0
        let reason = "DroidLink Keep Awake Active" as CFString
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypeNoDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &assertionId
        )
        if status == kIOReturnSuccess {
            caffeineAssertionId = assertionId
            caffeineActive = true
        }
        return caffeineActive
    }

    private func presentEphemeralOtp(_ otp: OtpCodeBridgePayload) {
        let now = Date()
        let wireDeadline = Date(timeIntervalSince1970: TimeInterval(otp.expiresAtMs) / 1000.0)
        // [FEAT-19] Cap active OTP banner lifetime to 60 seconds max for privacy hygiene.
        let cappedDeadline = min(wireDeadline, now.addingTimeInterval(TimeInterval(Self.defaultOtpExpirySeconds)))
        activeOtp = otp
        activeOtpDeadline = cappedDeadline
        evaluateOtpExpiration(now: now)

        otpExpiryTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluateOtpExpiration()
            }
        }
        timer.tolerance = 0.25
        otpExpiryTimer = timer

        if hasValidBundle {
            let content = UNMutableNotificationContent()
            content.title = "2FA Code from \(otp.sender)"
            content.body = "Verification code \(otp.code) ready in DroidLink (auto-expires in \(otpSecondsRemaining)s)."
            content.sound = .default
            let request = UNNotificationRequest(identifier: "droidlink.otp.\(otp.otpId)", content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }

    private func applyFocusState(_ state: FocusTimerSyncPayload, broadcast: Bool) {
        focusTimer = state
        if state.autoDndEnabled {
            onAutoDndToggle?(state.isRunning && state.phase == "focus")
        }

        focusTickTimer?.invalidate()
        focusTickTimer = nil
        if state.isRunning && state.remainingSeconds > 0 {
            let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.focusTimer.isRunning else { return }
                    let nextRem = max(0, self.focusTimer.remainingSeconds - 1)
                    let stillRunning = nextRem > 0
                    self.focusTimer = FocusTimerSyncPayload(
                        sessionId: self.focusTimer.sessionId,
                        label: self.focusTimer.label,
                        phase: self.focusTimer.phase,
                        durationSeconds: self.focusTimer.durationSeconds,
                        remainingSeconds: nextRem,
                        isRunning: stillRunning,
                        updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                        autoDndEnabled: self.focusTimer.autoDndEnabled
                    )
                    if !stillRunning {
                        self.focusTickTimer?.invalidate()
                        self.focusTickTimer = nil
                        if self.focusTimer.autoDndEnabled {
                            self.onAutoDndToggle?(false)
                        }
                        let done = self.focusTimer
                        Task { [weak router = self.router] in
                            try? await router?.send(type: .focusTimerSync, payload: done, toDeviceId: nil)
                        }
                    }
                }
            }
            timer.tolerance = 0.25
            focusTickTimer = timer
        }

        if broadcast {
            Task { [weak router] in
                try? await router?.send(type: .focusTimerSync, payload: state, toDeviceId: nil)
            }
        }
    }

    private func runStaticProcess(executable: String, arguments: [String]) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return false }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func runStaticProcessWithOutput(executable: String, arguments: [String]) -> String? {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
