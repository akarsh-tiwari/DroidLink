import Foundation
import SwiftUI
import IOKit.ps

/// Tracks live Android battery (%, charging, temp, power save) for the macOS menu bar
/// AND synchronizes Do Not Disturb (DND) bidirectionally between Mac and Android.
@MainActor
public final class SystemSyncModule: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var phoneBatteryByDevice: [String: BatteryStatusPayload] = [:]
    @Published public private(set) var phoneDndByDevice: [String: DndStatePayload] = [:]
    @Published public private(set) var macBattery: BatteryStatusPayload?
    @Published public var macDndEnabled: Bool = false

    public let handledTypes: Set<MessageType> = [
        .batteryStatus,
        .dndState,
        .dndSet
    ]

    private weak var router: DroidLinkTransportRouter?
    private var batteryPollTask: Task<Void, Never>?

    public init(router: DroidLinkTransportRouter? = nil) {
        self.router = router
        self.macBattery = Self.readMacBatteryStatus()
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
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    public func stopMonitoring() {
        batteryPollTask?.cancel()
        batteryPollTask = nil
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

    // MARK: - Bidirectional DND Control

    public func setPhoneDnd(deviceId: String? = nil, enabled: Bool, mode: String = "priority", durationMinutes: Int? = nil) {
        macDndEnabled = enabled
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

        case .dndSet:
            guard let req = try? envelope.decodePayload(DndSetPayload.self) else { return }
            macDndEnabled = req.enabled
            applyMacFocusShortcutIfConfigured(enabled: req.enabled)
            try? await router?.send(
                type: .dndState,
                payload: DndStatePayload(enabled: macDndEnabled, mode: req.mode, untilTimestamp: nil),
                toDeviceId: devId
            )

        default:
            break
        }
    }

    /// Triggers optional macOS Shortcuts ("DroidLink Focus On" / "DroidLink Focus Off") if present.
    private func applyMacFocusShortcutIfConfigured(enabled: Bool) {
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
            }

            Toggle(
                "Sync Do Not Disturb (Phone: \(phoneDnd?.enabled == true ? "On" : "Off"))",
                isOn: Binding(
                    get: { phoneDnd?.enabled ?? module.macDndEnabled },
                    set: { enabled in module.setPhoneDnd(deviceId: deviceId, enabled: enabled) }
                )
            )
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }
}
