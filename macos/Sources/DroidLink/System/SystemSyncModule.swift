import Foundation
import SwiftUI
import IOKit.ps
import UserNotifications

public enum DndSyncDirection: String, CaseIterable, Identifiable, Codable, Sendable {
    case bidirectional = "bidirectional"
    case phoneToMac = "phone_to_mac"
    case macToPhone = "mac_to_phone"
    case off = "off"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .bidirectional: return "Bidirectional (Phone ↔ Mac)"
        case .phoneToMac: return "Phone → Mac Only"
        case .macToPhone: return "Mac → Phone Only"
        case .off: return "Off"
        }
    }

    public var allowsPhoneToMac: Bool {
        self == .bidirectional || self == .phoneToMac
    }

    public var allowsMacToPhone: Bool {
        self == .bidirectional || self == .macToPhone
    }
}

/// Tracks live Android battery, storage breakdown (StatFs + Photos/Media estimate), low-battery
/// critical alerts (throttled once per discharge cycle), and bidirectional DND / Focus Mode sync.
@MainActor
public final class SystemSyncModule: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var phoneBatteryByDevice: [String: BatteryStatusPayload] = [:]
    @Published public private(set) var phoneDndByDevice: [String: DndStatePayload] = [:]
    @Published public private(set) var storageStatusByDevice: [String: StorageStatusPayload] = [:]
    @Published public private(set) var lowBatteryAlerts: [LowBatteryAlertPayload] = []
    @Published public private(set) var macBattery: BatteryStatusPayload?
    @Published public var macDndEnabled: Bool = false
    @Published public var dndSyncDirection: DndSyncDirection = .bidirectional
    @Published public var lowBatteryThresholdPercent: Int = 15

    public let handledTypes: Set<MessageType> = [
        .batteryStatus,
        .dndState,
        .dndSet,
        .dndSyncConfig,
        .storageStatusResponse,
        .lowBatteryAlert
    ]

    private weak var router: DroidLinkTransportRouter?
    private var batteryPollTask: Task<Void, Never>?
    private var seenAlertCycleIds: Set<String> = []
    private let hasValidBundle: Bool
    private var lastRemoteDndAppliedAt: Date = .distantPast
    public var shortcutRunner: @Sendable (Bool) -> Void

    public init(
        router: DroidLinkTransportRouter? = nil,
        shortcutRunner: (@Sendable (Bool) -> Void)? = nil
    ) {
        self.router = router
        self.hasValidBundle = Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
        self.macBattery = Self.readMacBatteryStatus()
        self.shortcutRunner = shortcutRunner ?? { enabled in
            let shortcutName = enabled ? "DroidLink Focus On" : "DroidLink Focus Off"
            Task.detached(priority: .utility) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                proc.arguments = ["run", shortcutName]
                proc.standardOutput = Pipe()
                proc.standardError = Pipe()
                try? proc.run()
            }
        }
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func startMonitoring() {
        guard batteryPollTask == nil else { return }
        batteryPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let status = Self.readMacBatteryStatus()
                self.macBattery = status
                if let status {
                    try? await self.router?.send(type: .batteryStatus, payload: status, toDeviceId: nil)
                }
                self.pollMacFocusStatusIfAvailable()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    public func stopMonitoring() {
        batteryPollTask?.cancel()
        batteryPollTask = nil
    }

    public func requestStorageStatus(deviceId: String? = nil, includeMediaEstimate: Bool = true) {
        Task {
            try? await router?.send(
                type: .storageStatusRequest,
                payload: StorageStatusRequestPayload(includeMediaEstimate: includeMediaEstimate),
                toDeviceId: deviceId
            )
        }
    }

    public func setDndSyncDirection(_ direction: DndSyncDirection, syncToDeviceId deviceId: String? = nil) {
        dndSyncDirection = direction
        Task {
            try? await router?.send(
                type: .dndSyncConfig,
                payload: DndSyncConfigPayload(direction: direction.rawValue),
                toDeviceId: deviceId
            )
        }
    }

    public func clearLowBatteryAlerts() {
        lowBatteryAlerts.removeAll()
    }

    /// Formats menu bar label for the active Android device (e.g. "84% ⚡ 31°C").
    public func menuBarBatterySummary(for deviceId: String?) -> String {
        guard let id = deviceId ?? phoneBatteryByDevice.keys.first,
              let bat = phoneBatteryByDevice[id] else {
            return "--%"
        }
        let bolt = bat.isCharging ? " ⚡" : ""
        if let temp = bat.temperatureC {
            return "\(bat.levelPercent)%\(bolt) \(Int(temp.rounded()))°C"
        }
        return "\(bat.levelPercent)%\(bolt)"
    }

    public func menuBarBatterySymbol(for deviceId: String?) -> String {
        guard let id = deviceId ?? phoneBatteryByDevice.keys.first,
              let bat = phoneBatteryByDevice[id] else {
            return "battery.0"
        }
        if bat.isCharging { return "battery.100.bolt" }
        switch bat.levelPercent {
        case 85...100: return "battery.100"
        case 60..<85: return "battery.75"
        case 35..<60: return "battery.50"
        case 15..<35: return "battery.25"
        default: return "battery.0"
        }
    }

    // MARK: - Bidirectional DND / Focus Mode Control

    public func setPhoneDnd(deviceId: String? = nil, enabled: Bool, mode: String = "priority", durationMinutes: Int? = nil) {
        macDndEnabled = enabled
        guard dndSyncDirection.allowsMacToPhone else { return }
        Task {
            try? await router?.send(
                type: .dndSet,
                payload: DndSetPayload(
                    enabled: enabled,
                    mode: enabled ? mode : "off",
                    durationMinutes: durationMinutes
                ),
                toDeviceId: deviceId
            )
            try? await router?.send(
                type: .dndState,
                payload: DndStatePayload(
                    enabled: enabled,
                    mode: enabled ? mode : "off",
                    untilTimestamp: durationMinutes.map { Int64(Date().timeIntervalSince1970 * 1000) + Int64($0 * 60_000) }
                ),
                toDeviceId: deviceId
            )
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        let devId = envelope.deviceId
        switch envelope.type {
        case .batteryStatus:
            guard let bat = try? envelope.decodePayload(BatteryStatusPayload.self) else { return }
            phoneBatteryByDevice[devId] = bat

        case .dndState:
            guard let dnd = try? envelope.decodePayload(DndStatePayload.self) else { return }
            phoneDndByDevice[devId] = dnd
            if dndSyncDirection.allowsPhoneToMac && macDndEnabled != dnd.enabled {
                lastRemoteDndAppliedAt = Date()
                macDndEnabled = dnd.enabled
                shortcutRunner(dnd.enabled)
            }

        case .dndSet:
            guard let req = try? envelope.decodePayload(DndSetPayload.self) else { return }
            guard dndSyncDirection.allowsPhoneToMac else { return }
            lastRemoteDndAppliedAt = Date()
            macDndEnabled = req.enabled
            shortcutRunner(req.enabled)
            try? await router?.send(
                type: .dndState,
                payload: DndStatePayload(enabled: macDndEnabled, mode: req.mode, untilTimestamp: nil),
                toDeviceId: devId
            )

        case .dndSyncConfig:
            guard let cfg = try? envelope.decodePayload(DndSyncConfigPayload.self),
                  let dir = DndSyncDirection(rawValue: cfg.direction) else { return }
            dndSyncDirection = dir

        case .storageStatusResponse:
            guard let status = try? envelope.decodePayload(StorageStatusPayload.self) else { return }
            storageStatusByDevice[devId] = status
            lowBatteryThresholdPercent = status.lowBatteryThresholdPercent

        case .lowBatteryAlert:
            guard let alert = try? envelope.decodePayload(LowBatteryAlertPayload.self) else { return }
            guard !seenAlertCycleIds.contains(alert.cycleId) else { return }
            seenAlertCycleIds.insert(alert.cycleId)
            lowBatteryAlerts.insert(alert, at: 0)
            if lowBatteryAlerts.count > 10 {
                lowBatteryAlerts = Array(lowBatteryAlerts.prefix(10))
            }
            postCriticalLowBatteryNotification(alert)

        default:
            break
        }
    }

    /// Reads macOS Focus assertions plist if readable and pushes changes to Android when direction permits.
    private func pollMacFocusStatusIfAvailable() {
        guard dndSyncDirection.allowsMacToPhone else { return }
        guard Date().timeIntervalSince(lastRemoteDndAppliedAt) > 3.0 else { return }
        let assertionsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")
        guard let data = try? Data(contentsOf: assertionsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = json["data"] as? [[String: Any]] else {
            return
        }
        let isFocusActive = entries.contains { entry in
            if let records = entry["storeAssertionRecords"] as? [[String: Any]] {
                return !records.isEmpty
            }
            return false
        }
        if isFocusActive != macDndEnabled {
            setPhoneDnd(deviceId: nil, enabled: isFocusActive)
        }
    }

    private func postCriticalLowBatteryNotification(_ alert: LowBatteryAlertPayload) {
        guard hasValidBundle else { return }
        let content = UNMutableNotificationContent()
        content.title = "Android Battery Critical (\(alert.levelPercent)%)"
        let chargeNote = alert.isCharging ? "Charging" : "Not charging — plug in soon"
        if let temp = alert.temperatureC {
            content.body = "\(chargeNote) • \(String(format: "%.1f°C", temp)) (threshold \(alert.thresholdPercent)%)"
        } else {
            content.body = "\(chargeNote) (threshold \(alert.thresholdPercent)%)"
        }
        content.sound = .defaultCritical
        content.interruptionLevel = .timeSensitive
        let req = UNNotificationRequest(identifier: "low_battery_\(alert.cycleId)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    private static func readMacBatteryStatus() -> BatteryStatusPayload? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any],
                  let current = desc[kIOPSCurrentCapacityKey as String] as? Int,
                  let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
                  maxCap > 0 else { continue }

            let percent = Int((Double(current) / Double(maxCap) * 100.0).rounded())
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
            let timeToEmpty = desc[kIOPSTimeToEmptyKey as String] as? Int
            let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

            return BatteryStatusPayload(
                levelPercent: max(0, min(100, percent)),
                isCharging: isCharging,
                isPowerSave: lowPower,
                temperatureC: nil,
                estimatedMinutesRemaining: (timeToEmpty != nil && timeToEmpty! > 0) ? timeToEmpty : nil
            )
        }
        return nil
    }
}

public struct SystemStatusMenuView: View {
    @ObservedObject private var module: SystemSyncModule
    private let deviceId: String

    public init(module: SystemSyncModule, deviceId: String) {
        self.module = module
        self.deviceId = deviceId
    }

    public var body: some View {
        let phoneBat = module.phoneBatteryByDevice[deviceId]
        let phoneDnd = module.phoneDndByDevice[deviceId]

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: module.menuBarBatterySymbol(for: deviceId))
                    .font(.title2)
                    .foregroundStyle(phoneBat?.isCharging == true ? .green : .primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Phone Battery: \(module.menuBarBatterySummary(for: deviceId))")
                        .font(.subheadline.bold())
                    if phoneBat?.isPowerSave == true {
                        Text("Battery Saver Active").font(.caption2).foregroundStyle(.orange)
                    }
                }
                Spacer()
                Button("Storage") {
                    module.requestStorageStatus(deviceId: deviceId)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Toggle(
                "Sync Do Not Disturb (Phone: \(phoneDnd?.enabled == true ? "On" : "Off"))",
                isOn: Binding(
                    get: { phoneDnd?.enabled ?? module.macDndEnabled },
                    set: { enabled in module.setPhoneDnd(deviceId: deviceId, enabled: enabled) }
                )
            )

            Picker("Focus Sync Direction", selection: Binding(
                get: { module.dndSyncDirection },
                set: { dir in module.setDndSyncDirection(dir, syncToDeviceId: deviceId) }
            )) {
                ForEach(DndSyncDirection.allCases) { dir in
                    Text(dir.displayName).tag(dir)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }
}
