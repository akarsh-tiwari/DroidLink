// Built with DroidLink by Vaibhav Tripathi.

import Combine
import DroidLinkCore
import Foundation
import Photos
import UIKit

/// Pure deterministic low-battery cycle guard ensuring at most one alert per discharge cycle.
public final class LowBatteryAlertGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var currentCycleId: String = UUID().uuidString
    private var alertedInCurrentCycle: Bool = false

    public init() {}

    public func evaluate(levelPercent: Int, isCharging: Bool, thresholdPercent: Int) -> LowBatteryAlertPayload? {
        lock.lock()
        defer { lock.unlock() }
        if isCharging || levelPercent > thresholdPercent + 5 {
            if alertedInCurrentCycle {
                alertedInCurrentCycle = false
                currentCycleId = UUID().uuidString
            }
            return nil
        }
        guard levelPercent > 0, levelPercent <= thresholdPercent, !alertedInCurrentCycle else {
            return nil
        }
        alertedInCurrentCycle = true
        return LowBatteryAlertPayload(
            levelPercent: levelPercent,
            thresholdPercent: thresholdPercent,
            isCharging: false,
            temperatureC: nil,
            cycleId: currentCycleId
        )
    }
}

/// Native iOS Device Telemetry (Battery + Storage dashboard) & Find My Mac controller.
@MainActor
public final class IOSDeviceTelemetryService: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var batteryLevelPercent: Int = 100
    @Published public private(set) var isCharging: Bool = false
    @Published public private(set) var isLowPowerMode: Bool = false
    @Published public private(set) var storageTotalBytes: Int64 = 0
    @Published public private(set) var storageUsedBytes: Int64 = 0
    @Published public private(set) var storageFreeBytes: Int64 = 0
    @Published public private(set) var photosMediaBytes: Int64 = 0
    @Published public var lowBatteryThresholdPercent: Int = 15

    // Find My Mac state
    @Published public private(set) var isMacRinging: Bool = false
    @Published public private(set) var lastMacAckMessage: String?

    public let handledTypes: Set<MessageType> = [
        .storageStatusRequest,
        .findMacAck
    ]

    private weak var router: DroidLinkTransportRouter?
    private let lowBatteryGuard = LowBatteryAlertGuard()
    private var observers: [NSObjectProtocol] = []
    private var periodicTimer: Timer?

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func startMonitoring() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshNow()

        let nc = NotificationCenter.default
        observers.forEach { nc.removeObserver($0) }
        observers = [
            nc.addObserver(forName: UIDevice.batteryLevelDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.handleBatteryChanged() }
            },
            nc.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.handleBatteryChanged() }
            },
            nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.handleBatteryChanged() }
            }
        ]

        periodicTimer?.invalidate()
        periodicTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNow()
                self?.pushCurrentStatus(toDeviceId: nil)
            }
        }
    }

    public func refreshNow() {
        let rawLevel = UIDevice.current.batteryLevel
        batteryLevelPercent = rawLevel >= 0 ? Int((rawLevel * 100.0).rounded()) : 100
        let state = UIDevice.current.batteryState
        isCharging = (state == .charging || state == .full)
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        sampleVolumeStorage()
    }

    public func pushCurrentStatus(toDeviceId targetDeviceId: String?) {
        refreshNow()
        let battery = BatteryStatusPayload(
            levelPercent: batteryLevelPercent,
            isCharging: isCharging,
            isPowerSave: isLowPowerMode
        )
        let storage = StorageStatusPayload(
            internalTotalBytes: storageTotalBytes,
            internalUsedBytes: storageUsedBytes,
            internalFreeBytes: storageFreeBytes,
            photosMediaBytes: photosMediaBytes,
            batteryLevelPercent: batteryLevelPercent,
            isCharging: isCharging,
            batteryHealth: isLowPowerMode ? "power_save" : "good",
            lowBatteryThresholdPercent: lowBatteryThresholdPercent
        )
        Task {
            try? await router?.send(type: .batteryStatus, payload: battery, toDeviceId: targetDeviceId)
            try? await router?.send(type: .storageStatusResponse, payload: storage, toDeviceId: targetDeviceId)
        }
        checkAndDispatchLowBatteryAlert(toDeviceId: targetDeviceId)
    }

    // MARK: - Find My Mac

    public func ringMyMac(durationSeconds: Int = 45, overrideMute: Bool = true, message: String = "Find My Mac triggered from iPhone") {
        isMacRinging = true
        lastMacAckMessage = "Ringing Mac at full volume..."
        Task {
            try? await router?.send(
                type: .findMacRing,
                payload: FindMacRingPayload(
                    durationSeconds: durationSeconds,
                    overrideMute: overrideMute,
                    message: message
                ),
                toDeviceId: nil
            )
        }
    }

    public func stopRingingMyMac() {
        isMacRinging = false
        lastMacAckMessage = "Stopped"
        Task {
            try? await router?.send(
                type: .findMacStop,
                payload: FindMacStopPayload(reason: "stopped_from_ios"),
                toDeviceId: nil
            )
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .storageStatusRequest:
            pushCurrentStatus(toDeviceId: envelope.deviceId)
        case .findMacAck:
            guard let ack = try? envelope.decodePayload(FindMacAckPayload.self) else { return }
            isMacRinging = ack.ringing
            lastMacAckMessage = ack.ringing ? "Mac is ringing aloud" : "Mac alert dismissed"
        default:
            break
        }
    }

    private func handleBatteryChanged() {
        refreshNow()
        pushCurrentStatus(toDeviceId: nil)
    }

    private func checkAndDispatchLowBatteryAlert(toDeviceId targetDeviceId: String?) {
        guard let alert = lowBatteryGuard.evaluate(
            levelPercent: batteryLevelPercent,
            isCharging: isCharging,
            thresholdPercent: lowBatteryThresholdPercent
        ) else { return }
        Task {
            try? await router?.send(type: .lowBatteryAlert, payload: alert, toDeviceId: targetDeviceId)
        }
    }

    private func sampleVolumeStorage() {
        let homeURL = URL(fileURLWithPath: NSHomeDirectory())
        if let values = try? homeURL.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            let total = Int64(values.volumeTotalCapacity ?? 0)
            let free = values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)
            storageTotalBytes = max(0, total)
            storageFreeBytes = max(0, free)
            storageUsedBytes = max(0, storageTotalBytes - storageFreeBytes)
        }
        let photoAuth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if photoAuth == .authorized || photoAuth == .limited {
            let count = PHAsset.fetchAssets(with: nil).count
            photosMediaBytes = Int64(count) * 3_500_000
        }
    }
}
