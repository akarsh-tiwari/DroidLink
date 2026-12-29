// Built with DroidLink by Vaibhav Tripathi.

import Combine
import DroidLinkCore
import Foundation
#if os(macOS)
import AppKit
import IOKit.ps
#endif

/// macOS Smart Eco Power Engine (`[FEAT-12]`).
/// Synchronizes with `DroidLinkCore.EcoPowerStateMachine` (`ACTIVE_SESSION`, `CONNECTED_IDLE`,
/// `SCREEN_OFF_STANDBY`, `AWAY_DEEP_SLEEP`), reacts strictly to event-driven macOS display/system
/// sleep notifications and session activity (zero polling loops), exposes the user profile selector,
/// and broadcasts `eco_power_config` / `eco_power_status` envelopes over Protocol V2.
@MainActor
public final class EcoPowerCoordinator: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var currentState: EcoPowerState = .activeSession
    @Published public private(set) var selectedProfile: EcoPowerProfile
    @Published public private(set) var currentPolicy: EcoPowerPolicy
    @Published public private(set) var autoSleepEnabled: Bool = true
    @Published public private(set) var lowBatteryThresholdPercent: Int = 15
    @Published public private(set) var lastTransitionReason: String = "initialized"
    @Published public private(set) var peerReportedStatus: EcoPowerStatusPayload?
    @Published public private(set) var isDisplayAwake: Bool = true

    public let handledTypes: Set<MessageType> = [.ecoPowerConfig, .ecoPowerStatus]

    /// Invoked whenever the effective `EcoPowerPolicy` or `EcoPowerState` changes so session heartbeats,
    /// BLE duty-cycling, and mirror frame caps adapt automatically.
    public var onPolicyChanged: ((EcoPowerState, EcoPowerPolicy) -> Void)?

    private let stateMachine: EcoPowerStateMachine
    private let defaults: UserDefaults
    private let profileStorageKey = "droidlink.eco.profile.v31"
    private let autoSleepStorageKey = "droidlink.eco.autosleep.v31"
    private weak var router: DroidLinkTransportRouter?

    private var isPeerReachable: Bool = false
    private var hasActiveStreamOrTransfer: Bool = false
    private var lastUserActivityEpochSeconds: Int64
    private var latestBleRssiDbm: Int?
    private nonisolated(unsafe) var idleTransitionTimer: Timer?
    private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    private let clock: @Sendable () -> Int64

    public init(
        router: DroidLinkTransportRouter? = nil,
        defaults: UserDefaults = .standard,
        initialProfile: EcoPowerProfile? = nil,
        clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) },
        observeSystemEvents: Bool = true
    ) {
        self.router = router
        self.defaults = defaults
        self.clock = clock

        let persistedProfile = defaults.string(forKey: profileStorageKey)
            .flatMap { EcoPowerProfile(rawValue: $0) }
        let resolvedProfile = initialProfile ?? persistedProfile ?? .balancedAuto
        let now = clock()

        self.selectedProfile = resolvedProfile
        self.autoSleepEnabled = defaults.object(forKey: autoSleepStorageKey) as? Bool ?? true
        self.stateMachine = EcoPowerStateMachine(
            initialState: .activeSession,
            profile: resolvedProfile,
            nowEpochSeconds: now
        )
        self.currentPolicy = self.stateMachine.currentPolicy
        self.lastUserActivityEpochSeconds = now

        if observeSystemEvents {
            installWorkspaceObservers()
        }
    }

    deinit {
        idleTransitionTimer?.invalidate()
        #if os(macOS)
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
        #endif
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    // MARK: - User Profile & Configuration

    public func selectProfile(_ profile: EcoPowerProfile, syncToDeviceId deviceId: String? = nil) {
        selectedProfile = profile
        defaults.set(profile.rawValue, forKey: profileStorageKey)
        stateMachine.setProfile(profile)
        _ = evaluateNow(broadcastIfChanged: true, targetDeviceId: deviceId)
        sendCurrentConfig(toDeviceId: deviceId)
    }

    public func setAutoSleepEnabled(_ enabled: Bool, syncToDeviceId deviceId: String? = nil) {
        autoSleepEnabled = enabled
        defaults.set(enabled, forKey: autoSleepStorageKey)
        _ = evaluateNow(broadcastIfChanged: true, targetDeviceId: deviceId)
        sendCurrentConfig(toDeviceId: deviceId)
    }

    public func setLowBatteryThreshold(_ percent: Int, syncToDeviceId deviceId: String? = nil) {
        lowBatteryThresholdPercent = max(5, min(50, percent))
        _ = evaluateNow(broadcastIfChanged: true, targetDeviceId: deviceId)
        sendCurrentConfig(toDeviceId: deviceId)
    }

    // MARK: - Event-Driven Signal Updates (Zero Polling)

    public func updatePeerReachable(_ reachable: Bool) {
        guard isPeerReachable != reachable else { return }
        isPeerReachable = reachable
        if reachable {
            lastUserActivityEpochSeconds = clock()
        }
        _ = evaluateNow(broadcastIfChanged: reachable)
    }

    public func updateActiveStreamOrTransfer(_ active: Bool) {
        guard hasActiveStreamOrTransfer != active else { return }
        hasActiveStreamOrTransfer = active
        if active {
            lastUserActivityEpochSeconds = clock()
        }
        _ = evaluateNow(broadcastIfChanged: true)
    }

    public func recordUserActivity() {
        lastUserActivityEpochSeconds = clock()
        if currentState != .activeSession && isDisplayAwake && isPeerReachable {
            _ = evaluateNow(broadcastIfChanged: true)
        } else {
            rescheduleOneShotIdleTimerIfNeeded()
        }
    }

    public func updateBleRssi(_ rssiDbm: Int?) {
        latestBleRssiDbm = rssiDbm
        _ = evaluateNow(broadcastIfChanged: true)
    }

    public func updateDisplayAwake(_ awake: Bool) {
        guard isDisplayAwake != awake else { return }
        isDisplayAwake = awake
        if awake {
            lastUserActivityEpochSeconds = clock()
        }
        _ = evaluateNow(broadcastIfChanged: true)
    }

    /// Deterministic evaluation entry point (also directly usable by unit tests).
    @discardableResult
    public func evaluate(
        input: EcoPowerInput,
        broadcastIfChanged: Bool = false,
        targetDeviceId: String? = nil
    ) -> EcoPowerTransition {
        let effectiveInput: EcoPowerInput
        if !autoSleepEnabled && input.isPeerReachable && !input.isScreenOn {
            effectiveInput = EcoPowerInput(
                nowEpochSeconds: input.nowEpochSeconds,
                hasActiveStreamOrTransfer: input.hasActiveStreamOrTransfer,
                isScreenOn: true,
                isPeerReachable: input.isPeerReachable,
                lastUserActivityEpochSeconds: input.lastUserActivityEpochSeconds,
                batteryPercent: input.batteryPercent,
                isCharging: input.isCharging,
                bleRssiDbm: input.bleRssiDbm,
                lowBatteryThresholdPercent: input.lowBatteryThresholdPercent
            )
        } else {
            effectiveInput = input
        }

        let previousPolicy = currentPolicy
        let transition = stateMachine.evaluate(input: effectiveInput)
        currentState = transition.to
        currentPolicy = transition.policy
        lastTransitionReason = transition.reason

        if transition.didChangeState || transition.policy != previousPolicy {
            onPolicyChanged?(transition.to, transition.policy)
            if broadcastIfChanged && isPeerReachable {
                let statusPayload = transition.toWireStatusPayload()
                Task {
                    try? await router?.send(
                        type: .ecoPowerStatus,
                        payload: statusPayload,
                        toDeviceId: targetDeviceId
                    )
                }
            }
        }

        rescheduleOneShotIdleTimerIfNeeded()
        return transition
    }

    @discardableResult
    public func evaluateNow(
        broadcastIfChanged: Bool = false,
        targetDeviceId: String? = nil
    ) -> EcoPowerTransition {
        let battery = Self.readMacPowerSnapshot()
        let input = EcoPowerInput(
            nowEpochSeconds: clock(),
            hasActiveStreamOrTransfer: hasActiveStreamOrTransfer,
            isScreenOn: isDisplayAwake,
            isPeerReachable: isPeerReachable,
            lastUserActivityEpochSeconds: lastUserActivityEpochSeconds,
            batteryPercent: battery.percent,
            isCharging: battery.isCharging,
            bleRssiDbm: latestBleRssiDbm,
            lowBatteryThresholdPercent: lowBatteryThresholdPercent
        )
        return evaluate(input: input, broadcastIfChanged: broadcastIfChanged, targetDeviceId: targetDeviceId)
    }

    public func currentWireStatus() -> EcoPowerStatusPayload {
        EcoPowerStatusPayload(
            state: currentState.rawValue,
            profile: selectedProfile.rawValue,
            heartbeatIntervalMs: currentPolicy.heartbeatIntervalMs,
            bleScanIntervalMs: currentPolicy.bleScanIntervalMs,
            reason: lastTransitionReason,
            updatedAtMs: clock() * 1000
        )
    }

    // MARK: - Protocol V2 Wire Sync

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .ecoPowerConfig:
            guard let cfg = try? envelope.decodePayload(EcoPowerConfigPayload.self) else { return }
            if let prof = EcoPowerProfile(rawValue: cfg.profile) {
                selectedProfile = prof
                defaults.set(prof.rawValue, forKey: profileStorageKey)
                stateMachine.setProfile(prof)
            }
            autoSleepEnabled = cfg.autoSleepEnabled
            defaults.set(cfg.autoSleepEnabled, forKey: autoSleepStorageKey)
            lowBatteryThresholdPercent = max(5, min(50, cfg.lowBatteryThresholdPercent))
            _ = evaluateNow(broadcastIfChanged: true, targetDeviceId: envelope.deviceId)

        case .ecoPowerStatus:
            guard let status = try? envelope.decodePayload(EcoPowerStatusPayload.self) else { return }
            peerReportedStatus = status
            if let remoteProfile = EcoPowerProfile(rawValue: status.profile), remoteProfile != selectedProfile {
                selectedProfile = remoteProfile
                defaults.set(remoteProfile.rawValue, forKey: profileStorageKey)
                stateMachine.setProfile(remoteProfile)
                _ = evaluateNow(broadcastIfChanged: false)
            }

        default:
            break
        }
    }

    private func sendCurrentConfig(toDeviceId deviceId: String?) {
        let cfg = EcoPowerConfigPayload(
            profile: selectedProfile.rawValue,
            autoSleepEnabled: autoSleepEnabled,
            lowBatteryThresholdPercent: lowBatteryThresholdPercent
        )
        Task {
            try? await router?.send(type: .ecoPowerConfig, payload: cfg, toDeviceId: deviceId)
        }
    }

    // MARK: - One-Shot Event-Driven Transition Timer (No Repeating Poll)

    private func rescheduleOneShotIdleTimerIfNeeded() {
        idleTransitionTimer?.invalidate()
        idleTransitionTimer = nil

        guard isPeerReachable, autoSleepEnabled, !hasActiveStreamOrTransfer else { return }

        let delaySeconds: TimeInterval?
        switch currentState {
        case .activeSession:
            let elapsed = max(0, clock() - lastUserActivityEpochSeconds)
            let remaining = max(5, currentPolicy.idleTimeoutSeconds - elapsed)
            delaySeconds = TimeInterval(remaining)
        case .screenOffStandby:
            delaySeconds = TimeInterval(max(30, currentPolicy.deepSleepTimeoutSeconds))
        case .connectedIdle, .awayDeepSleep:
            // Fully quiesced — zero timer wakeups so macOS App Nap activates cleanly!
            delaySeconds = nil
        }

        guard let delay = delaySeconds else { return }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluateNow(broadcastIfChanged: true)
            }
        }
        timer.tolerance = min(15.0, delay * 0.2)
        RunLoop.main.add(timer, forMode: .common)
        idleTransitionTimer = timer
    }

    private func installWorkspaceObservers() {
        #if os(macOS)
        let nc = NSWorkspace.shared.notificationCenter
        let sleepNames: [NSNotification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification
        ]
        for name in sleepNames {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.updateDisplayAwake(false)
                }
            }
            workspaceObservers.append(obs)
        }
        let wakeNames: [NSNotification.Name] = [
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.didWakeNotification
        ]
        for name in wakeNames {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.updateDisplayAwake(true)
                }
            }
            workspaceObservers.append(obs)
        }
        #endif
    }

    private static func readMacPowerSnapshot() -> (percent: Int, isCharging: Bool) {
        #if os(macOS)
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return (100, true)
        }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any],
                  let current = desc[kIOPSCurrentCapacityKey as String] as? Int,
                  let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
                  maxCap > 0 else { continue }
            let pct = max(0, min(100, Int((Double(current) / Double(maxCap) * 100.0).rounded())))
            let charging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
            return (pct, charging)
        }
        #endif
        return (100, true)
    }
}
