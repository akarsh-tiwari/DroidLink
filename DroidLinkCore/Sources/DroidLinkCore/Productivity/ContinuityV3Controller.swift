// Built with DroidLink by Vaibhav Tripathi.

import Foundation
#if canImport(Combine)
import Combine
#endif

/// Shared Swift Continuity v3 controller for iOS (and cross-platform unit tests):
/// - Cross-Device Handoff (send URL/text to Mac, receive incoming Handoff with 5m TTL)
/// - Trigger allowlisted Mac Quick Actions & observe results
/// - Synchronized Focus / Pomodoro Timer
@MainActor
public final class SharedContinuityV3Controller: ObservableObject, DroidLinkFeatureModule {
    public let handledTypes: Set<MessageType> = [
        .handoffActivity,
        .handoffResume,
        .macActionResult,
        .focusTimerSync
    ]

    @Published public private(set) var incomingHandoff: HandoffActivityPayload?
    @Published public private(set) var lastMacActionResult: MacActionResultPayload?
    @Published public private(set) var macCaffeineActive: Bool = false
    @Published public private(set) var macMuted: Bool = false
    @Published public private(set) var macDarkModeEnabled: Bool?
    @Published public private(set) var focusTimer: FocusTimerSyncPayload = FocusTimerSyncPayload(
        sessionId: "idle",
        label: "Deep Focus",
        phase: "idle",
        durationSeconds: 1500,
        remainingSeconds: 1500,
        isRunning: false,
        autoDndEnabled: true
    )

    private weak var router: DroidLinkTransportRouter?
    private let localDeviceNameProvider: () -> String
    private let localPlatform: String
    private var tickTimer: Timer?

    public init(
        localPlatform: String = "ios",
        localDeviceNameProvider: @escaping () -> String = { "iPhone" }
    ) {
        self.localPlatform = localPlatform
        self.localDeviceNameProvider = localDeviceNameProvider
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func broadcastHandoffUrl(_ urlString: String, title: String? = nil, toDeviceId: String? = nil) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return
        }
        let resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? url.host?.replacingOccurrences(of: "www.", with: "")
            ?? "Web Page"

        let payload = HandoffActivityPayload(
            activityId: UUID().uuidString,
            kind: "browser_url",
            title: resolvedTitle,
            url: trimmed,
            textSnippet: nil,
            sourceDeviceName: localDeviceNameProvider(),
            sourcePlatform: localPlatform,
            expiresAtMs: Int64((Date().timeIntervalSince1970 + 300) * 1000)
        )
        Task { [weak router] in
            try? await router?.send(type: .handoffActivity, payload: payload, toDeviceId: toDeviceId)
        }
    }

    public func acknowledgeIncomingHandoff() {
        guard let activity = incomingHandoff else { return }
        incomingHandoff = nil
        let ack = HandoffResumePayload(activityId: activity.activityId, accepted: true, targetPlatform: localPlatform)
        Task { [weak router] in
            try? await router?.send(type: .handoffResume, payload: ack, toDeviceId: nil)
        }
    }

    public func triggerMacAction(_ actionKind: String, argument: String? = nil, toDeviceId: String? = nil) {
        let allowed: Set<String> = [
            "lock_screen", "sleep_display", "toggle_caffeine",
            "capture_screenshot", "toggle_mute", "toggle_dark_mode", "open_clipboard_url"
        ]
        guard allowed.contains(actionKind.lowercased()) else { return }
        let payload = MacActionExecPayload(actionKind: actionKind.lowercased(), argument: argument)
        Task { [weak router] in
            try? await router?.send(type: .macActionExec, payload: payload, toDeviceId: toDeviceId)
        }
    }

    public func startFocusSession(durationMinutes: Int = 25, label: String = "Deep Focus", phase: String = "focus", autoDnd: Bool = true) {
        let total = max(60, min(10_800, durationMinutes * 60))
        let state = FocusTimerSyncPayload(
            sessionId: UUID().uuidString,
            label: label,
            phase: phase,
            durationSeconds: total,
            remainingSeconds: total,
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

    public func stop() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .handoffActivity:
            guard let activity = try? envelope.decodePayload(HandoffActivityPayload.self) else { return }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            if activity.expiresAtMs > nowMs {
                incomingHandoff = activity
            }

        case .macActionResult:
            guard let result = try? envelope.decodePayload(MacActionResultPayload.self) else { return }
            lastMacActionResult = result
            if let c = result.caffeineActive { macCaffeineActive = c }
            if let m = result.muted { macMuted = m }
            if let d = result.darkModeEnabled { macDarkModeEnabled = d }

        case .focusTimerSync:
            guard let remote = try? envelope.decodePayload(FocusTimerSyncPayload.self) else { return }
            applyFocusState(remote, broadcast: false)

        default:
            break
        }
    }

    private func applyFocusState(_ state: FocusTimerSyncPayload, broadcast: Bool) {
        focusTimer = state
        tickTimer?.invalidate()
        tickTimer = nil
        if state.isRunning && state.remainingSeconds > 0 {
            tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.focusTimer.isRunning else { return }
                    let rem = max(0, self.focusTimer.remainingSeconds - 1)
                    self.focusTimer = FocusTimerSyncPayload(
                        sessionId: self.focusTimer.sessionId,
                        label: self.focusTimer.label,
                        phase: self.focusTimer.phase,
                        durationSeconds: self.focusTimer.durationSeconds,
                        remainingSeconds: rem,
                        isRunning: rem > 0,
                        updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                        autoDndEnabled: self.focusTimer.autoDndEnabled
                    )
                    if rem == 0 {
                        self.tickTimer?.invalidate()
                        self.tickTimer = nil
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
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
