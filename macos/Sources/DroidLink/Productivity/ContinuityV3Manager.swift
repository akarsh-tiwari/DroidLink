// Built with DroidLink by Vaibhav Tripathi.

import AppKit
import Combine
import Foundation
import IOKit.pwr_mgt
import UserNotifications

/// macOS DroidLink v3.0.0 Continuity & Productivity Coordinator:
/// - Cross-Device Handoff (Browser URL & Text Draft continuation)
/// - Strictly Allowlisted Mac Quick Actions (Lock, Sleep, Native IOKit Caffeine, Screenshot, Mute, Dark Mode)
/// - Ephemeral 2FA / OTP Code Receiver (90s auto-expiring, concealed pasteboard copy)
/// - Bidirectional Shared Focus / Pomodoro Timer
@MainActor
public final class ContinuityV3Manager: ObservableObject, DroidLinkFeatureModule {
    public let handledTypes: Set<MessageType> = [
        .handoffActivity,
        .handoffResume,
        .macActionExec,
        .otpCodeBridge,
        .focusTimerSync
    ]

    @Published public private(set) var incomingHandoff: HandoffActivityPayload?
    @Published public private(set) var activeOtp: OtpCodeBridgePayload?
    @Published public private(set) var otpSecondsRemaining: Int = 0
    @Published public private(set) var caffeineActive: Bool = false
    @Published public private(set) var lastActionStatus: String?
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

    private weak var router: DroidLinkTransportRouter?
    private nonisolated(unsafe) var caffeineAssertionId: IOPMAssertionID = 0
    private var focusTickTimer: Timer?
    private var otpExpiryTimer: Timer?

    public init(router: DroidLinkTransportRouter) {
        self.router = router
    }

    deinit {
        if caffeineAssertionId != 0 {
            IOPMAssertionRelease(caffeineAssertionId)
        }
    }

    // MARK: - Cross-Device Handoff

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

    public func resumeIncomingHandoff() {
        guard let activity = incomingHandoff else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        incomingHandoff = nil
        guard activity.expiresAtMs > nowMs else { return }

        if let urlStr = activity.url?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: urlStr),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            NSWorkspace.shared.open(url)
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

    // MARK: - Ephemeral 2FA OTP Copy (Concealed & Transient)

    public func copyActiveOtpToPasteboard() {
        guard let otp = activeOtp else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(otp.code, forType: .string)
        // Mark transient & concealed so clipboard history managers do not persist 2FA codes
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pb.writeObjects([item])
        lastActionStatus = "Copied 2FA code from \(otp.sender)"
        clearActiveOtp()
    }

    public func clearActiveOtp() {
        otpExpiryTimer?.invalidate()
        otpExpiryTimer = nil
        activeOtp = nil
        otpSecondsRemaining = 0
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
                NSWorkspace.shared.open(url)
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
        activeOtp = otp
        updateOtpCountdown()

        otpExpiryTimer?.invalidate()
        otpExpiryTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateOtpCountdown()
            }
        }

        let content = UNMutableNotificationContent()
        content.title = "2FA Code from \(otp.sender)"
        content.body = "Verification code \(otp.code) ready in DroidLink (expires in 90s)."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "droidlink.otp.\(otp.otpId)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func updateOtpCountdown() {
        guard let otp = activeOtp else {
            clearActiveOtp()
            return
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let remSec = Int((otp.expiresAtMs - nowMs) / 1000)
        if remSec <= 0 {
            clearActiveOtp()
        } else {
            otpSecondsRemaining = remSec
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
            focusTickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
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
