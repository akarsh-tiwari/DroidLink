// Built with DroidLink by Vaibhav Tripathi.

#if canImport(AppKit)
import AppKit
#endif
#if canImport(CoreAudio)
import CoreAudio
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import DroidLinkCore
import Foundation
import UserNotifications

/// Output decision from `CallMediaPauseResumeStateMachine` on an Android telephony transition.
public struct CallMediaAutomationDecision: Equatable, Sendable {
    public let pauseMacMedia: Bool
    public let resumeMacMedia: Bool
    public let pauseReverseAudio: Bool
    public let resumeReverseAudio: Bool

    public init(
        pauseMacMedia: Bool = false,
        resumeMacMedia: Bool = false,
        pauseReverseAudio: Bool = false,
        resumeReverseAudio: Bool = false
    ) {
        self.pauseMacMedia = pauseMacMedia
        self.resumeMacMedia = resumeMacMedia
        self.pauseReverseAudio = pauseReverseAudio
        self.resumeReverseAudio = resumeReverseAudio
    }

    public static let none = CallMediaAutomationDecision()
}

/// `[FEAT-15]` Pure, deterministic Call → Mac Media & Reverse Audio Auto-Pause/Resume state machine.
///
/// Strict manual-pause guard:
/// - On Android `RINGING` or `OFFHOOK`: pauses active Mac media and mutes/pauses Reverse Audio.
/// - On Android `IDLE` / `DISCONNECTED` (when all active calls have ended): resumes Mac media
///   and Reverse Audio **only if DroidLink paused them**. If the user already had media paused
///   (or manually paused it during the call), DroidLink never auto-resumes it.
public struct CallMediaPauseResumeStateMachine: Sendable {
    public private(set) var activeCallIds: Set<String> = []
    public private(set) var pausedMacMediaByDroidLink: Bool = false
    public private(set) var pausedReverseAudioByDroidLink: Bool = false

    public init() {}

    public mutating func handleCallTransition(
        callId: String,
        callState: String,
        isMacMediaCurrentlyPlaying: Bool,
        isReverseAudioCurrentlyStreaming: Bool
    ) -> CallMediaAutomationDecision {
        let normalized = callState.lowercased()
        let key = callId.isEmpty ? "primary_call" : callId

        switch normalized {
        case "ringing", "offhook", "ongoing":
            activeCallIds.insert(key)
            var shouldPauseMedia = false
            var shouldPauseReverse = false

            if !pausedMacMediaByDroidLink && isMacMediaCurrentlyPlaying {
                pausedMacMediaByDroidLink = true
                shouldPauseMedia = true
            }
            if !pausedReverseAudioByDroidLink && isReverseAudioCurrentlyStreaming {
                pausedReverseAudioByDroidLink = true
                shouldPauseReverse = true
            }
            return CallMediaAutomationDecision(
                pauseMacMedia: shouldPauseMedia,
                resumeMacMedia: false,
                pauseReverseAudio: shouldPauseReverse,
                resumeReverseAudio: false
            )

        case "idle", "disconnected", "ended":
            activeCallIds.remove(key)
            if callId.isEmpty {
                activeCallIds.removeAll()
            }
            guard activeCallIds.isEmpty else {
                return .none
            }
            let shouldResumeMedia = pausedMacMediaByDroidLink
            let shouldResumeReverse = pausedReverseAudioByDroidLink
            pausedMacMediaByDroidLink = false
            pausedReverseAudioByDroidLink = false
            return CallMediaAutomationDecision(
                pauseMacMedia: false,
                resumeMacMedia: shouldResumeMedia,
                pauseReverseAudio: false,
                resumeReverseAudio: shouldResumeReverse
            )

        default:
            return .none
        }
    }

    /// Invoked if the user manually pauses or stops media on Mac so DroidLink will NOT override their choice when the call ends.
    public mutating func markUserManuallyPausedMedia() {
        pausedMacMediaByDroidLink = false
    }

    public mutating func markUserManuallyStoppedReverseAudio() {
        pausedReverseAudioByDroidLink = false
    }
}

public enum MacBatteryNotificationKind: Equatable, Sendable {
    case lowBattery(percent: Int)
    case fullyCharged
}

/// `[FEAT-15]` & `[OPT-6]` Deduplicates `< 20%` low-battery and `100%` fully-charged Mac alerts.
public struct BatteryNotificationDeduplicator: Sendable {
    private var lastSignature: String?
    private var lowAlertFiredInCycle: Bool = false
    private var fullAlertFiredInCycle: Bool = false

    public init() {}

    public mutating func evaluate(
        levelPercent: Int,
        isCharging: Bool,
        isPowerSave: Bool = false
    ) -> MacBatteryNotificationKind? {
        let clamped = max(0, min(100, levelPercent))
        let sig = "\(clamped)|\(isCharging)|\(isPowerSave)"
        if sig == lastSignature {
            return nil
        }
        lastSignature = sig

        if isCharging || clamped >= 25 {
            lowAlertFiredInCycle = false
        }
        if !isCharging || clamped <= 95 {
            fullAlertFiredInCycle = false
        }

        if !isCharging && clamped > 0 && clamped < 20 && !lowAlertFiredInCycle {
            lowAlertFiredInCycle = true
            return .lowBattery(percent: clamped)
        }
        if isCharging && clamped >= 100 && !fullAlertFiredInCycle {
            fullAlertFiredInCycle = true
            return .fullyCharged
        }
        return nil
    }

    public mutating func reset() {
        lastSignature = nil
        lowAlertFiredInCycle = false
        fullAlertFiredInCycle = false
    }
}

public struct ConferenceCallState: Equatable, Sendable {
    public let isInConference: Bool
    public let appName: String?

    public init(isInConference: Bool, appName: String?) {
        self.isInConference = isInConference
        self.appName = appName
    }
}

/// `[FEAT-15]` Event-driven detector for active Mac video/voice conferences (Zoom, Google Meet, Microsoft Teams, FaceTime).
/// Strictly zero polling timers: evaluates on `NSWorkspace` lifecycle notifications or explicit probe calls.
public enum ConferenceCallDetector {
    public static let knownConferenceBundlePrefixes: [(prefix: String, displayName: String)] = [
        ("us.zoom.xos", "Zoom"),
        ("com.microsoft.teams2", "Microsoft Teams"),
        ("com.microsoft.teams", "Microsoft Teams"),
        ("com.apple.FaceTime", "FaceTime"),
        ("com.cisco.webexmeetingsapp", "Webex"),
        ("com.tinyspeck.slackmacgap", "Slack")
    ]

    public static func evaluate(
        runningBundleIds: [String],
        frontmostWindowTitle: String? = nil,
        isMicOrCameraActive: Bool
    ) -> ConferenceCallState {
        guard isMicOrCameraActive else {
            return ConferenceCallState(isInConference: false, appName: nil)
        }
        for bundle in runningBundleIds {
            if let match = knownConferenceBundlePrefixes.first(where: { bundle.lowercased().hasPrefix($0.prefix.lowercased()) }) {
                return ConferenceCallState(isInConference: true, appName: match.displayName)
            }
        }
        if let title = frontmostWindowTitle?.lowercased(),
           (title.contains("meet.google.com") || title.contains("google meet") || title.contains("zoom meeting") || title.contains("microsoft teams")) {
            return ConferenceCallState(isInConference: true, appName: "Google Meet / Web Call")
        }
        return ConferenceCallState(isInConference: false, appName: nil)
    }

    /// Queries CoreAudio default input device `kAudioDevicePropertyDeviceIsRunningSomewhere` (zero polling, read-only).
    public static func isSystemMicrophoneActive() -> Bool {
        #if canImport(CoreAudio)
        var defaultInputID = AudioDeviceID(0)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &defaultInputID) == noErr,
              defaultInputID != 0 else {
            return false
        }
        var isRunning: UInt32 = 0
        var runAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var runSize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(defaultInputID, &runAddr, 0, nil, &runSize, &isRunning) == noErr else {
            return false
        }
        return isRunning != 0
        #else
        return false
        #endif
    }
}

/// `[FEAT-15]` macOS Context-Aware Automation Manager.
/// - Android `RINGING`/`OFFHOOK` -> auto-pauses active Mac media & mutes/pauses Reverse Audio; resumes on `IDLE` only if DroidLink paused it.
/// - Mac active camera/mic conference call (Zoom/Meet/Teams/FaceTime) -> auto-toggles Android Silent/DND via Protocol V2.
/// - Phone battery `< 20%` or `100%` charged -> smart deduplicated macOS notification alert (respecting `[OPT-6]`).
@MainActor
public final class ContextAutomationManager: ObservableObject, DroidLinkFeatureModule {
    @Published public var autoPauseMediaOnCallEnabled: Bool = true
    @Published public var autoSilencePhoneInConferenceEnabled: Bool = true
    @Published public var smartBatteryAlertsEnabled: Bool = true

    @Published public private(set) var conferenceState: ConferenceCallState = ConferenceCallState(isInConference: false, appName: nil) {
        didSet {
            if oldValue != conferenceState {
                onConferenceStateChanged?(conferenceState)
            }
        }
    }
    @Published public private(set) var lastAutomationBanner: String?

    public let handledTypes: Set<MessageType> = [
        .automationTrigger,
        .automationResult
    ]

    public var isMacMediaPlayingProvider: () -> Bool = { false }
    public var onToggleMacMediaPlayPause: ((_ shouldPause: Bool) -> Void)?
    public var isReverseAudioStreamingProvider: () -> Bool = { false }
    public var onSetReverseAudioPausedForCall: ((_ paused: Bool) -> Void)?
    public var onSmartBatteryAlertPosted: ((_ kind: MacBatteryNotificationKind, _ title: String, _ body: String) -> Void)?
    public var onConferenceStateChanged: ((ConferenceCallState) -> Void)?
    public var targetDeviceIdProvider: () -> String? = { nil }

    public private(set) var callMediaStateMachine = CallMediaPauseResumeStateMachine()
    public private(set) var batteryDeduplicator = BatteryNotificationDeduplicator()

    private weak var router: DroidLinkTransportRouter?
    private let hasValidBundle: Bool
    private var workspaceObservers: [NSObjectProtocol] = []

    public init(router: DroidLinkTransportRouter? = nil) {
        self.router = router
        self.hasValidBundle = Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    /// Starts strictly event-driven `NSWorkspace` observers for conference-call detection (0% idle CPU, zero timers).
    public func startObservingConferenceApps() {
        #if canImport(AppKit)
        guard workspaceObservers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification
        ]
        for name in names {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.evaluateLiveConferenceState()
                }
            }
            workspaceObservers.append(token)
        }
        #endif
    }

    public func stopObservingConferenceApps() {
        #if canImport(AppKit)
        let nc = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            nc.removeObserver(token)
        }
        workspaceObservers.removeAll()
        #endif
    }

    public func evaluateLiveConferenceState() {
        #if canImport(AppKit)
        let bundleIds = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        let frontName = NSWorkspace.shared.frontmostApplication?.localizedName
        let micActive = ConferenceCallDetector.isSystemMicrophoneActive()
        evaluateConferenceTransition(
            runningBundleIds: bundleIds,
            frontmostWindowTitle: frontName,
            isMicOrCameraActive: micActive,
            deviceId: targetDeviceIdProvider()
        )
        #endif
    }

    @discardableResult
    public func evaluateConferenceTransition(
        runningBundleIds: [String],
        frontmostWindowTitle: String? = nil,
        isMicOrCameraActive: Bool,
        deviceId: String?
    ) -> ConferenceCallState {
        let next = ConferenceCallDetector.evaluate(
            runningBundleIds: runningBundleIds,
            frontmostWindowTitle: frontmostWindowTitle,
            isMicOrCameraActive: isMicOrCameraActive
        )
        let previous = conferenceState
        conferenceState = next

        guard autoSilencePhoneInConferenceEnabled, next.isInConference != previous.isInConference else {
            return next
        }

        let trigger = AutomationTriggerPayload(
            ruleId: "mac_conference_dnd",
            eventKind: next.isInConference ? "conference_started" : "conference_ended",
            parameters: [
                "appName": next.appName ?? "Conference Call",
                "mode": "priority"
            ]
        )
        lastAutomationBanner = next.isInConference
            ? "Conference detected (\(next.appName ?? "Call")) — silencing Android"
            : "Conference ended — restoring Android ringer"

        Task {
            try? await router?.send(type: .automationTrigger, payload: trigger, toDeviceId: deviceId)
        }
        return next
    }

    @discardableResult
    public func handlePhoneCallState(callId: String, state: String) -> CallMediaAutomationDecision {
        guard autoPauseMediaOnCallEnabled else { return .none }
        let decision = callMediaStateMachine.handleCallTransition(
            callId: callId,
            callState: state,
            isMacMediaCurrentlyPlaying: isMacMediaPlayingProvider(),
            isReverseAudioCurrentlyStreaming: isReverseAudioStreamingProvider()
        )
        apply(decision)
        return decision
    }

    @discardableResult
    public func ingestPhoneBattery(
        levelPercent: Int,
        isCharging: Bool,
        isPowerSave: Bool = false,
        deviceName: String = "Android Phone"
    ) -> MacBatteryNotificationKind? {
        guard smartBatteryAlertsEnabled else { return nil }
        guard let alert = batteryDeduplicator.evaluate(
            levelPercent: levelPercent,
            isCharging: isCharging,
            isPowerSave: isPowerSave
        ) else {
            return nil
        }

        let title: String
        let body: String
        let notifId: String
        switch alert {
        case .lowBattery(let pct):
            title = "\(deviceName) Battery Low (\(pct)%)"
            body = "Plug in your phone soon to keep Continuity active."
            notifId = "droidlink_auto_battery_low"
        case .fullyCharged:
            title = "\(deviceName) Fully Charged (100%)"
            body = "Your phone is charged and ready to unplug."
            notifId = "droidlink_auto_battery_full"
        }

        lastAutomationBanner = title
        onSmartBatteryAlertPosted?(alert, title, body)
        postNotification(id: notifId, title: title, body: body)
        return alert
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .automationTrigger:
            guard let trigger = try? envelope.decodePayload(AutomationTriggerPayload.self) else { return }
            switch trigger.ruleId {
            case "call_media_ducking":
                let callId = trigger.parameters["callId"] ?? envelope.deviceId
                let callState = trigger.parameters["callState"] ?? (trigger.eventKind == "phone_call_active" ? "ringing" : "idle")
                let decision = handlePhoneCallState(callId: callId, state: callState)
                let executed = decision != .none
                let msg = decision.pauseMacMedia || decision.pauseReverseAudio
                    ? "Paused Mac media for active phone call"
                    : (decision.resumeMacMedia || decision.resumeReverseAudio ? "Resumed Mac media after phone call" : "No media change needed")
                let result = AutomationResultPayload(
                    triggerId: trigger.triggerId,
                    ruleId: trigger.ruleId,
                    executed: executed,
                    message: msg
                )
                try? await router?.send(type: .automationResult, payload: result, toDeviceId: envelope.deviceId)

            case "battery_smart_alert":
                let pct = Int(trigger.parameters["levelPercent"] ?? "") ?? (trigger.eventKind == "battery_full" ? 100 : 19)
                let charging = trigger.parameters["isCharging"] == "true" || trigger.eventKind == "battery_full"
                let posted = ingestPhoneBattery(levelPercent: pct, isCharging: charging) != nil
                let result = AutomationResultPayload(
                    triggerId: trigger.triggerId,
                    ruleId: trigger.ruleId,
                    executed: posted,
                    message: posted ? "Displayed battery notification on Mac" : "Deduplicated battery alert"
                )
                try? await router?.send(type: .automationResult, payload: result, toDeviceId: envelope.deviceId)

            default:
                break
            }

        case .automationResult:
            if let res = try? envelope.decodePayload(AutomationResultPayload.self), let msg = res.message {
                lastAutomationBanner = msg
            }

        default:
            break
        }
    }

    private func apply(_ decision: CallMediaAutomationDecision) {
        if decision.pauseMacMedia {
            lastAutomationBanner = "Paused Mac media for phone call"
            if let custom = onToggleMacMediaPlayPause {
                custom(true)
            } else {
                sendSystemMediaPlayPauseKey()
            }
        } else if decision.resumeMacMedia {
            lastAutomationBanner = "Resumed Mac media after phone call"
            if let custom = onToggleMacMediaPlayPause {
                custom(false)
            } else {
                sendSystemMediaPlayPauseKey()
            }
        }

        if decision.pauseReverseAudio {
            onSetReverseAudioPausedForCall?(true)
        } else if decision.resumeReverseAudio {
            onSetReverseAudioPausedForCall?(false)
        }
    }

    private func sendSystemMediaPlayPauseKey() {
        #if canImport(AppKit)
        let keyCode: Int32 = 16 // NX_KEYTYPE_PLAY
        for isKeyDown in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: isKeyDown ? 0x0a00 : 0x0b00)
            let data1 = Int((keyCode << 16) | (isKeyDown ? 0x0a00 : 0x0b00))
            if let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )?.cgEvent {
                event.post(tap: .cghidEventTap)
            }
        }
        #endif
    }

    private func postNotification(id: String, title: String, body: String) {
        guard hasValidBundle else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
