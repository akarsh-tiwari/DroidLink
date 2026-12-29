// Built with DroidLink by Vaibhav Tripathi.

import Combine
import Foundation

/// Activity signal that triggers automatic Smart Bandwidth QoS throttling (`[FEAT-20]`).
public enum QosActivityReason: String, CaseIterable, Hashable, Codable, Sendable {
    case phoneCall = "phone_call"
    case conferenceCall = "conference_call"
    case screenMirror = "screen_mirror"
    case virtualWebcam = "virtual_webcam"
    case manualCap = "manual_cap"

    public var defaultCapMbps: Double {
        switch self {
        case .phoneCall: return 16.0
        case .conferenceCall: return 16.0
        case .screenMirror: return 24.0
        case .virtualWebcam: return 24.0
        case .manualCap: return 250.0
        }
    }

    public var displayLabel: String {
        switch self {
        case .phoneCall: return "Phone Call Active"
        case .conferenceCall: return "Conference Call Active"
        case .screenMirror: return "Screen Mirror Live"
        case .virtualWebcam: return "Webcam Stream Live"
        case .manualCap: return "Manual Cap"
        }
    }

    /// Lower rank = higher priority when reporting the primary reason in UI.
    public var displayPriority: Int {
        switch self {
        case .phoneCall: return 0
        case .conferenceCall: return 1
        case .virtualWebcam: return 2
        case .screenMirror: return 3
        case .manualCap: return 4
        }
    }
}

/// Live QoS throughput cap status exposed to Files & Sync UI and diagnostics.
public struct QosThrottleStatus: Equatable, Sendable {
    public let isThrottled: Bool
    public let effectiveCapMbps: Double?
    public let effectiveCapBytesPerSecond: Double?
    public let activeReasons: Set<QosActivityReason>
    public let primaryReasonLabel: String
    public let badgeText: String

    public init(
        isThrottled: Bool,
        effectiveCapMbps: Double?,
        effectiveCapBytesPerSecond: Double?,
        activeReasons: Set<QosActivityReason>,
        primaryReasonLabel: String,
        badgeText: String
    ) {
        self.isThrottled = isThrottled
        self.effectiveCapMbps = effectiveCapMbps
        self.effectiveCapBytesPerSecond = effectiveCapBytesPerSecond
        self.activeReasons = activeReasons
        self.primaryReasonLabel = primaryReasonLabel
        self.badgeText = badgeText
    }

    public static let unlimited = QosThrottleStatus(
        isThrottled: false,
        effectiveCapMbps: nil,
        effectiveCapBytesPerSecond: nil,
        activeReasons: [],
        primaryReasonLabel: "Full Speed",
        badgeText: "QoS Unlimited"
    )
}

/// Deterministic, lock-protected token-bucket rate limiter for `ParallelChunkedTransferEngine`.
///
/// Uses an injectable monotonic clock closure (`clockSeconds`) for 100% deterministic unit tests
/// with zero timers or background polling threads.
public final class TokenBucketRateLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private let clockSeconds: @Sendable () -> Double
    private let burstWindowSeconds: Double

    private var rateBytesPerSecond: Double?
    private var capacityBytes: Double = 0
    private var availableTokens: Double = 0
    private var lastRefillSeconds: Double

    public init(
        burstWindowSeconds: Double = 0.25,
        clockSeconds: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.burstWindowSeconds = max(0.05, burstWindowSeconds)
        self.clockSeconds = clockSeconds
        self.lastRefillSeconds = clockSeconds()
    }

    public var currentRateBytesPerSecond: Double? {
        lock.lock()
        defer { lock.unlock() }
        return rateBytesPerSecond
    }

    /// Sets the target throughput cap in bytes/sec (`nil` or `<= 0` restores unlimited full speed).
    public func setRateLimitBytesPerSecond(_ bytesPerSecond: Double?) {
        lock.lock()
        defer { lock.unlock() }

        let now = clockSeconds()
        if let bps = bytesPerSecond, bps.isFinite, bps > 0 {
            refillLocked(now: now)
            let newCapacity = max(65_536.0, bps * burstWindowSeconds)
            rateBytesPerSecond = bps
            capacityBytes = newCapacity
            availableTokens = min(availableTokens, newCapacity)
            if availableTokens == 0 && lastRefillSeconds == now {
                availableTokens = newCapacity
            }
            lastRefillSeconds = now
        } else {
            rateBytesPerSecond = nil
            capacityBytes = 0
            availableTokens = 0
            lastRefillSeconds = now
        }
    }

    /// Reserves tokens for `byteCount` bytes and returns the exact wait duration in seconds (`0` if immediate).
    public func reserveDelaySeconds(forBytes byteCount: Int, nowSeconds: Double? = nil) -> Double {
        guard byteCount > 0 else { return 0 }
        lock.lock()
        defer { lock.unlock() }

        guard let rate = rateBytesPerSecond, rate > 0 else {
            return 0
        }

        let now = nowSeconds ?? clockSeconds()
        refillLocked(now: now)

        let requested = Double(byteCount)
        availableTokens -= requested
        if availableTokens >= 0 {
            return 0
        }
        let deficit = -availableTokens
        return deficit / rate
    }

    /// Suspends cooperatively only when the token bucket requires pacing; zero busy-wait.
    public func acquire(bytes byteCount: Int) async {
        let delaySeconds = reserveDelaySeconds(forBytes: byteCount)
        guard delaySeconds > 0 else { return }
        let nanos = UInt64(min(delaySeconds, 10.0) * 1_000_000_000.0)
        if nanos > 0 {
            try? await Task.sleep(nanoseconds: nanos)
        }
    }

    private func refillLocked(now: Double) {
        guard let rate = rateBytesPerSecond, rate > 0 else {
            lastRefillSeconds = now
            return
        }
        let elapsed = max(0, now - lastRefillSeconds)
        if elapsed > 0 {
            availableTokens = min(capacityBytes, availableTokens + elapsed * rate)
            lastRefillSeconds = now
        }
    }
}

/// `[FEAT-20]` Smart Bandwidth QoS Controller for macOS.
///
/// Automatically caps `ParallelChunkedTransferEngine` aggregate throughput whenever an active
/// phone call (`FEAT-3`), Mac conference call (`FEAT-15`), live screen mirror, or virtual webcam
/// stream is active, and restores full speed cleanly once those streams/calls end.
@MainActor
public final class BandwidthQosController: ObservableObject {
    @Published public private(set) var status: QosThrottleStatus = .unlimited

    public let rateLimiter: TokenBucketRateLimiter

    private var activeAutomaticReasons: Set<QosActivityReason> = []
    private var conferenceAppName: String?
    private var manualCapMbps: Double?

    public init(
        clockSeconds: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.rateLimiter = TokenBucketRateLimiter(clockSeconds: clockSeconds)
    }

    public func setPhoneCallActive(_ active: Bool) {
        updateAutomaticReason(.phoneCall, active: active)
    }

    public func setConferenceCallActive(_ active: Bool, appName: String? = nil) {
        conferenceAppName = active ? appName : nil
        updateAutomaticReason(.conferenceCall, active: active)
    }

    public func setScreenMirrorActive(_ active: Bool) {
        updateAutomaticReason(.screenMirror, active: active)
    }

    public func setWebcamStreamActive(_ active: Bool) {
        updateAutomaticReason(.virtualWebcam, active: active)
    }

    /// Sets an optional manual user cap in Mbps (`nil` or `>= 1000` means Unlimited).
    public func setManualCapMbps(_ mbps: Double?) {
        if let mbps, mbps.isFinite, mbps > 0, mbps < 1000.0 {
            manualCapMbps = mbps
        } else {
            manualCapMbps = nil
        }
        recomputeStatus()
    }

    /// Clears all automatic stream/call throttle signals (e.g., on disconnect), restoring full speed or manual cap.
    public func clearAllAutomaticSignals() {
        activeAutomaticReasons.removeAll()
        conferenceAppName = nil
        recomputeStatus()
    }

    nonisolated public func acquireBytes(_ byteCount: Int) async {
        await rateLimiter.acquire(bytes: byteCount)
    }

    nonisolated public func currentEffectiveCapBytesPerSecond() -> Double? {
        rateLimiter.currentRateBytesPerSecond
    }

    private func updateAutomaticReason(_ reason: QosActivityReason, active: Bool) {
        if active {
            activeAutomaticReasons.insert(reason)
        } else {
            activeAutomaticReasons.remove(reason)
        }
        recomputeStatus()
    }

    private func recomputeStatus() {
        var reasons = activeAutomaticReasons
        var candidateCapsMbps: [(reason: QosActivityReason, mbps: Double)] = activeAutomaticReasons.map {
            ($0, $0.defaultCapMbps)
        }
        if let manual = manualCapMbps {
            reasons.insert(.manualCap)
            candidateCapsMbps.append((.manualCap, manual))
        }

        guard !candidateCapsMbps.isEmpty else {
            rateLimiter.setRateLimitBytesPerSecond(nil)
            status = .unlimited
            return
        }

        // Strictest (lowest) cap wins; break ties by display priority.
        let winning = candidateCapsMbps.min { lhs, rhs in
            if lhs.mbps != rhs.mbps { return lhs.mbps < rhs.mbps }
            return lhs.reason.displayPriority < rhs.reason.displayPriority
        }!

        let bytesPerSecond = (winning.mbps * 1_000_000.0) / 8.0
        rateLimiter.setRateLimitBytesPerSecond(bytesPerSecond)

        let label: String
        if winning.reason == .conferenceCall, let app = conferenceAppName, !app.isEmpty {
            label = "\(app) Call Active"
        } else {
            label = winning.reason.displayLabel
        }

        let roundedMbps = Int(winning.mbps.rounded())
        let badge = winning.reason == .manualCap
            ? "QoS \(roundedMbps) Mbps"
            : "QoS \(roundedMbps) Mbps · \(label)"

        status = QosThrottleStatus(
            isThrottled: true,
            effectiveCapMbps: winning.mbps,
            effectiveCapBytesPerSecond: bytesPerSecond,
            activeReasons: reasons,
            primaryReasonLabel: label,
            badgeText: badge
        )
    }
}
