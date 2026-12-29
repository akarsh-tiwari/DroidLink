// Built with DroidLink by Vaibhav Tripathi.

import Foundation

/// Deterministic cross-platform Smart Eco Power FSM states (`FEAT-12`).
public enum EcoPowerState: String, Codable, CaseIterable, Sendable {
    case activeSession = "ACTIVE_SESSION"
    case connectedIdle = "CONNECTED_IDLE"
    case screenOffStandby = "SCREEN_OFF_STANDBY"
    case awayDeepSleep = "AWAY_DEEP_SLEEP"
}

/// User-selectable Eco Power profiles balancing latency vs battery longevity.
public enum EcoPowerProfile: String, Codable, CaseIterable, Sendable {
    case performance = "Performance"
    case balancedAuto = "Balanced Auto"
    case ultraEco = "Ultra Eco"
}

/// Effective scheduling and radio duty-cycle policy for a `(state, profile)` pair.
public struct EcoPowerPolicy: Equatable, Codable, Sendable {
    public let heartbeatIntervalMs: Int
    public let bleScanIntervalMs: Int
    public let telemetryPollIntervalMs: Int
    public let idleTimeoutSeconds: Int64
    public let deepSleepTimeoutSeconds: Int64
    public let allowBackgroundSync: Bool
    public let maxMirrorFps: Int
    public let aggressiveDoze: Bool

    public init(
        heartbeatIntervalMs: Int,
        bleScanIntervalMs: Int,
        telemetryPollIntervalMs: Int,
        idleTimeoutSeconds: Int64,
        deepSleepTimeoutSeconds: Int64,
        allowBackgroundSync: Bool,
        maxMirrorFps: Int,
        aggressiveDoze: Bool
    ) {
        self.heartbeatIntervalMs = heartbeatIntervalMs
        self.bleScanIntervalMs = bleScanIntervalMs
        self.telemetryPollIntervalMs = telemetryPollIntervalMs
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.deepSleepTimeoutSeconds = deepSleepTimeoutSeconds
        self.allowBackgroundSync = allowBackgroundSync
        self.maxMirrorFps = maxMirrorFps
        self.aggressiveDoze = aggressiveDoze
    }
}

/// Pure immutable snapshot of device & link signals fed into `EcoPowerStateMachine`.
public struct EcoPowerInput: Equatable, Sendable {
    public let nowEpochSeconds: Int64
    public let hasActiveStreamOrTransfer: Bool
    public let isScreenOn: Bool
    public let isPeerReachable: Bool
    public let lastUserActivityEpochSeconds: Int64
    public let batteryPercent: Int
    public let isCharging: Bool
    public let bleRssiDbm: Int?
    public let lowBatteryThresholdPercent: Int

    public init(
        nowEpochSeconds: Int64,
        hasActiveStreamOrTransfer: Bool,
        isScreenOn: Bool,
        isPeerReachable: Bool,
        lastUserActivityEpochSeconds: Int64,
        batteryPercent: Int = 80,
        isCharging: Bool = false,
        bleRssiDbm: Int? = nil,
        lowBatteryThresholdPercent: Int = 15
    ) {
        self.nowEpochSeconds = nowEpochSeconds
        self.hasActiveStreamOrTransfer = hasActiveStreamOrTransfer
        self.isScreenOn = isScreenOn
        self.isPeerReachable = isPeerReachable
        self.lastUserActivityEpochSeconds = lastUserActivityEpochSeconds
        self.batteryPercent = max(0, min(100, batteryPercent))
        self.isCharging = isCharging
        self.bleRssiDbm = bleRssiDbm
        self.lowBatteryThresholdPercent = max(5, min(50, lowBatteryThresholdPercent))
    }
}

/// Deterministic evaluation outcome emitted by `EcoPowerStateMachine`.
public struct EcoPowerTransition: Equatable, Sendable {
    public let from: EcoPowerState
    public let to: EcoPowerState
    public let profile: EcoPowerProfile
    public let policy: EcoPowerPolicy
    public let reason: String
    public let timestampEpochSeconds: Int64

    public var didChangeState: Bool { from != to }

    public init(
        from: EcoPowerState,
        to: EcoPowerState,
        profile: EcoPowerProfile,
        policy: EcoPowerPolicy,
        reason: String,
        timestampEpochSeconds: Int64
    ) {
        self.from = from
        self.to = to
        self.profile = profile
        self.policy = policy
        self.reason = reason
        self.timestampEpochSeconds = timestampEpochSeconds
    }

    public func toWireStatusPayload() -> EcoPowerStatusPayload {
        EcoPowerStatusPayload(
            state: to.rawValue,
            profile: profile.rawValue,
            heartbeatIntervalMs: policy.heartbeatIntervalMs,
            bleScanIntervalMs: policy.bleScanIntervalMs,
            reason: reason,
            updatedAtMs: timestampEpochSeconds * 1000
        )
    }
}

/// Deterministic, thread-safe Smart Eco Power state machine shared across Apple & cross-platform peers (`FEAT-12`).
public final class EcoPowerStateMachine: @unchecked Sendable {
    private let lock = NSLock()
    private var _state: EcoPowerState
    private var _profile: EcoPowerProfile
    private var _lastTransitionEpochSeconds: Int64
    private var _screenOffSinceEpochSeconds: Int64?

    public static let awayRssiThresholdDbm: Int = -88

    public init(
        initialState: EcoPowerState = .activeSession,
        profile: EcoPowerProfile = .balancedAuto,
        nowEpochSeconds: Int64 = 0
    ) {
        self._state = initialState
        self._profile = profile
        self._lastTransitionEpochSeconds = nowEpochSeconds
    }

    public var currentState: EcoPowerState {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    public var profile: EcoPowerProfile {
        lock.lock()
        defer { lock.unlock() }
        return _profile
    }

    public var currentPolicy: EcoPowerPolicy {
        lock.lock()
        let state = _state
        let prof = _profile
        lock.unlock()
        return Self.policy(for: state, profile: prof)
    }

    public func setProfile(_ newProfile: EcoPowerProfile) {
        lock.lock()
        _profile = newProfile
        lock.unlock()
    }

    public func reset(to state: EcoPowerState = .activeSession, nowEpochSeconds: Int64 = 0) {
        lock.lock()
        _state = state
        _lastTransitionEpochSeconds = nowEpochSeconds
        _screenOffSinceEpochSeconds = nil
        lock.unlock()
    }

    /// Evaluates the next deterministic power state from `input` without side effects or wall-clock calls.
    public func evaluate(input: EcoPowerInput) -> EcoPowerTransition {
        lock.lock()
        defer { lock.unlock() }

        let previous = _state
        let activeProfile = _profile

        if input.isScreenOn {
            _screenOffSinceEpochSeconds = nil
        } else if _screenOffSinceEpochSeconds == nil {
            _screenOffSinceEpochSeconds = input.nowEpochSeconds
        }

        let basePolicy = Self.policy(for: .activeSession, profile: activeProfile)
        let idleSeconds = max(0, input.nowEpochSeconds - input.lastUserActivityEpochSeconds)
        let screenOffSeconds = _screenOffSinceEpochSeconds.map { max(0, input.nowEpochSeconds - $0) } ?? 0
        let isLowBattery = !input.isCharging && input.batteryPercent <= input.lowBatteryThresholdPercent
        let isBleFarAway = input.bleRssiDbm.map { $0 <= Self.awayRssiThresholdDbm } ?? false

        let nextState: EcoPowerState
        let reason: String

        if !input.isPeerReachable {
            nextState = .awayDeepSleep
            reason = "peer_unreachable"
        } else if input.hasActiveStreamOrTransfer {
            nextState = .activeSession
            reason = "active_stream_or_transfer"
        } else if isBleFarAway && !input.isScreenOn {
            nextState = .awayDeepSleep
            reason = "peer_away_ble_rssi"
        } else if !input.isScreenOn {
            if activeProfile == .performance && input.isCharging {
                nextState = .connectedIdle
                reason = "performance_charging_screen_off_idle"
            } else if isLowBattery && screenOffSeconds >= basePolicy.idleTimeoutSeconds {
                nextState = .awayDeepSleep
                reason = "low_battery_deep_sleep"
            } else if screenOffSeconds >= basePolicy.deepSleepTimeoutSeconds {
                nextState = .awayDeepSleep
                reason = "screen_off_deep_sleep_timeout"
            } else {
                nextState = .screenOffStandby
                reason = "screen_off_standby"
            }
        } else if isLowBattery && activeProfile == .ultraEco && idleSeconds >= basePolicy.idleTimeoutSeconds {
            nextState = .screenOffStandby
            reason = "ultra_eco_low_battery_throttle"
        } else if idleSeconds >= basePolicy.idleTimeoutSeconds {
            nextState = .connectedIdle
            reason = "inactivity_idle_timeout"
        } else {
            nextState = .activeSession
            reason = "user_active"
        }

        if nextState != previous {
            _state = nextState
            _lastTransitionEpochSeconds = input.nowEpochSeconds
        }

        let resolvedPolicy = Self.policy(for: nextState, profile: activeProfile)
        return EcoPowerTransition(
            from: previous,
            to: nextState,
            profile: activeProfile,
            policy: resolvedPolicy,
            reason: reason,
            timestampEpochSeconds: input.nowEpochSeconds
        )
    }

    /// Pure deterministic policy table mapping `(EcoPowerState, EcoPowerProfile)` to concrete intervals & limits.
    public static func policy(for state: EcoPowerState, profile: EcoPowerProfile) -> EcoPowerPolicy {
        switch (profile, state) {
        // MARK: Performance
        case (.performance, .activeSession):
            return EcoPowerPolicy(
                heartbeatIntervalMs: 5_000,
                bleScanIntervalMs: 1_000,
                telemetryPollIntervalMs: 5_000,
                idleTimeoutSeconds: 300,
                deepSleepTimeoutSeconds: 1_800,
                allowBackgroundSync: true,
                maxMirrorFps: 60,
                aggressiveDoze: false
            )
        case (.performance, .connectedIdle):
            return EcoPowerPolicy(
                heartbeatIntervalMs: 15_000,
                bleScanIntervalMs: 3_000,
                telemetryPollIntervalMs: 20_000,
                idleTimeoutSeconds: 300,
                deepSleepTimeoutSeconds: 1_800,
                allowBackgroundSync: true,
                maxMirrorFps: 60,
                aggressiveDoze: false
            )
        case (.performance, .screenOffStandby):
            return EcoPowerPolicy(
                heartbeatIntervalMs: 30_000,
                bleScanIntervalMs: 8_000,
                telemetryPollIntervalMs: 60_000,
                idleTimeoutSeconds: 300,
                deepSleepTimeoutSeconds: 1_800,
                allowBackgroundSync: true,
                maxMirrorFps: 30,
                aggressiveDoze: false
            )
        case (.performance, .awayDeepSleep):
            return EcoPowerPolicy(
                heartbeatIntervalMs: 90_000,
                bleScanIntervalMs: 20_000,
                telemetryPollIntervalMs: 180_000,
                idleTimeoutSeconds: 300,
                deepSleepTimeoutSeconds: 1_800,
                allowBackgroundSync: false,
                maxMirrorFps: 15,
                aggressiveDoze: true
            )

        // MARK: Balanced Auto
        case (.balancedAuto, .activeSession):
            return EcoPowerPolicy(
                heartbeatIntervalMs: 10_000,
                bleScanIntervalMs: 2_000,
                telemetryPollIntervalMs: 15_000,
                idleTimeoutSeconds: 120,
                deepSleepTimeoutSeconds: 900,
                allowBackgroundSync: true,
                maxMirrorFps: 60,
                aggressiveDoze: false
            )
        case (.balancedAuto, .connectedIdle):
            return EcoPowerPolicy(
                heartbeatIntervalMs: 30_000,
                bleScanIntervalMs: 6_000,
                telemetryPollIntervalMs: 45_000,
                idleTimeoutSeconds: 120,
                deepSleepTimeoutSeconds: 900,
                allowBackgroundSync: true,
                maxMirrorFps: 30,
                aggressiveDoze: false
            )
        case (.balancedAuto, .screenOffStandby):
            return EcoPowerPolicy(
                heartbeatIntervalMs: 60_000,
                bleScanIntervalMs: 15_000,
                telemetryPollIntervalMs: 120_000,
                idleTimeoutSeconds: 120,
                deepSleepTimeoutSeconds: 900,
                allowBackgroundSync: true,
                maxMirrorFps: 15,
                aggressiveDoze: true
            )
        case (.balancedAuto, .awayDeepSleep):
            return EcoPowerPolicy(
                heartbeatIntervalMs: 180_000,
                bleScanIntervalMs: 45_000,
                telemetryPollIntervalMs: 300_000,
                idleTimeoutSeconds: 120,
                deepSleepTimeoutSeconds: 900,
                allowBackgroundSync: false,
                maxMirrorFps: 15,
                aggressiveDoze: true
            )

        // MARK: Ultra Eco
        case (.ultraEco, .activeSession):
            return EcoPowerPolicy(
                heartbeatIntervalMs: 20_000,
                bleScanIntervalMs: 5_000,
                telemetryPollIntervalMs: 30_000,
                idleTimeoutSeconds: 45,
                deepSleepTimeoutSeconds: 300,
                allowBackgroundSync: true,
                maxMirrorFps: 30,
                aggressiveDoze: false
            )
        case (.ultraEco, .connectedIdle):
            return EcoPowerPolicy(
                heartbeatIntervalMs: 60_000,
                bleScanIntervalMs: 15_000,
                telemetryPollIntervalMs: 90_000,
                idleTimeoutSeconds: 45,
                deepSleepTimeoutSeconds: 300,
                allowBackgroundSync: false,
                maxMirrorFps: 15,
                aggressiveDoze: true
            )
        case (.ultraEco, .screenOffStandby):
            return EcoPowerPolicy(
                heartbeatIntervalMs: 120_000,
                bleScanIntervalMs: 30_000,
                telemetryPollIntervalMs: 240_000,
                idleTimeoutSeconds: 45,
                deepSleepTimeoutSeconds: 300,
                allowBackgroundSync: false,
                maxMirrorFps: 15,
                aggressiveDoze: true
            )
        case (.ultraEco, .awayDeepSleep):
            return EcoPowerPolicy(
                heartbeatIntervalMs: 300_000,
                bleScanIntervalMs: 60_000,
                telemetryPollIntervalMs: 600_000,
                idleTimeoutSeconds: 45,
                deepSleepTimeoutSeconds: 300,
                allowBackgroundSync: false,
                maxMirrorFps: 10,
                aggressiveDoze: true
            )
        }
    }
}
