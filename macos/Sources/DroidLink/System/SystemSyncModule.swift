import AppKit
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

/// `[FIX-4]` Explicit verification status for the two macOS Focus Shortcuts required for Phone → Mac DND sync.
public enum FocusShortcutSetupStatus: Equatable, Sendable {
    case unknown
    case ready
    case missing(missingNames: [String])
    case unavailable

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var summaryText: String {
        switch self {
        case .unknown:
            return "Focus Shortcuts not verified yet"
        case .ready:
            return "Focus Shortcuts installed & ready"
        case .missing(let names):
            return "Missing Shortcuts: \(names.joined(separator: ", "))"
        case .unavailable:
            return "macOS Shortcuts CLI unavailable"
        }
    }
}

/// Tracks live Android battery, storage breakdown (StatFs + Photos/Media estimate), low-battery
/// critical alerts (throttled once per discharge cycle), and bidirectional DND / Focus Mode sync
/// with verified macOS Focus Shortcut detection & 1-click guided installer (`[FIX-4]`).
@MainActor
public final class SystemSyncModule: ObservableObject, DroidLinkFeatureModule {
    public static let focusOnShortcutName = "DroidLink Focus On"
    public static let focusOffShortcutName = "DroidLink Focus Off"
    public static let requiredShortcutNames: [String] = [focusOnShortcutName, focusOffShortcutName]

    @Published public private(set) var phoneBatteryByDevice: [String: BatteryStatusPayload] = [:]
    @Published public private(set) var phoneDndByDevice: [String: DndStatePayload] = [:]
    @Published public private(set) var storageStatusByDevice: [String: StorageStatusPayload] = [:]
    @Published public private(set) var lowBatteryAlerts: [LowBatteryAlertPayload] = []
    @Published public private(set) var macBattery: BatteryStatusPayload?
    @Published public var macDndEnabled: Bool = false
    @Published public var dndSyncDirection: DndSyncDirection = .bidirectional
    @Published public var lowBatteryThresholdPercent: Int = 15
    @Published public private(set) var focusShortcutStatus: FocusShortcutSetupStatus = .unknown
    @Published public private(set) var lastShortcutSetupMessage: String?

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
    private let shortcutLister: @Sendable () -> [String]?
    private let shortcutInstaller: @Sendable (URL) -> Bool
    private let usesCustomRunnerWithoutLister: Bool

    public init(
        router: DroidLinkTransportRouter? = nil,
        shortcutRunner: (@Sendable (Bool) -> Void)? = nil,
        shortcutLister: (@Sendable () -> [String]?)? = nil,
        shortcutInstaller: (@Sendable (URL) -> Bool)? = nil
    ) {
        self.router = router
        self.hasValidBundle = Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
        self.macBattery = Self.readMacBatteryStatus()
        self.usesCustomRunnerWithoutLister = (shortcutRunner != nil && shortcutLister == nil)
        self.shortcutLister = shortcutLister ?? {
            Self.listInstalledMacShortcuts()
        }
        self.shortcutInstaller = shortcutInstaller ?? { url in
            NSWorkspace.shared.open(url)
        }
        self.shortcutRunner = shortcutRunner ?? { enabled in
            let shortcutName = enabled ? SystemSyncModule.focusOnShortcutName : SystemSyncModule.focusOffShortcutName
            Task.detached(priority: .utility) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                proc.arguments = ["run", shortcutName]
                proc.standardOutput = Pipe()
                proc.standardError = Pipe()
                try? proc.run()
            }
        }
        if usesCustomRunnerWithoutLister {
            self.focusShortcutStatus = .ready
        }
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    /// `[FIX-4]` Queries `/usr/bin/shortcuts list` to verify whether `"DroidLink Focus On"` and
    /// `"DroidLink Focus Off"` are installed before attempting to run them.
    @discardableResult
    public func refreshFocusShortcutStatus() -> FocusShortcutSetupStatus {
        guard let installed = shortcutLister() else {
            focusShortcutStatus = .unavailable
            lastShortcutSetupMessage = "macOS /usr/bin/shortcuts CLI was not found."
            return focusShortcutStatus
        }
        let installedSet = Set(installed.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        let missing = Self.requiredShortcutNames.filter { !installedSet.contains($0) }
        if missing.isEmpty {
            focusShortcutStatus = .ready
            lastShortcutSetupMessage = "Both DroidLink Focus Shortcuts are installed."
        } else {
            focusShortcutStatus = .missing(missingNames: missing)
            lastShortcutSetupMessage = "Install \(missing.joined(separator: " & ")) via 1-Click Setup to enable Phone → Mac Focus sync."
        }
        return focusShortcutStatus
    }

    /// `[FIX-4]` 1-click guided Shortcut generator & installer. Creates valid `.shortcut` XML property
    /// lists for `"DroidLink Focus On"` and `"DroidLink Focus Off"` and opens them in the Shortcuts app.
    @discardableResult
    public func generateAndInstallFocusShortcuts(in directory: URL? = nil) throws -> [URL] {
        let baseDir = directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidLinkFocusShortcuts", isDirectory: true)
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)

        let specs: [(name: String, enabled: Bool)] = [
            (Self.focusOnShortcutName, true),
            (Self.focusOffShortcutName, false)
        ]

        var generatedURLs: [URL] = []
        var openedCount = 0

        for spec in specs {
            let fileURL = baseDir.appendingPathComponent("\(spec.name).shortcut")
            let plistData = try Self.makeFocusShortcutPlistData(enableDoNotDisturb: spec.enabled)
            try plistData.write(to: fileURL, options: .atomic)
            generatedURLs.append(fileURL)
            if shortcutInstaller(fileURL) {
                openedCount += 1
            }
        }

        lastShortcutSetupMessage = openedCount == specs.count
            ? "Opened \(specs.count) Focus Shortcuts in Shortcuts app — click “Add Shortcut” for each, then click Verify."
            : "Generated Focus Shortcuts in \(baseDir.path) — double-click to import into Shortcuts app."
        return generatedURLs
    }

    /// Generates an Apple Shortcuts-compatible binary/XML workflow definition toggling Do Not Disturb.
    public nonisolated static func makeFocusShortcutPlistData(enableDoNotDisturb: Bool) throws -> Data {
        let workflow: [String: Any] = [
            "WFWorkflowMinimumClientVersionString": "900",
            "WFWorkflowMinimumClientVersion": 900,
            "WFWorkflowIcon": [
                "WFWorkflowIconStartColor": enableDoNotDisturb ? 2071128575 : 4282601983,
                "WFWorkflowIconGlyphNumber": 59771
            ],
            "WFWorkflowClientVersion": "2605.0.5",
            "WFWorkflowOutputContentItemClasses": [],
            "WFWorkflowHasOutputFallback": false,
            "WFWorkflowActions": [
                [
                    "WFWorkflowActionIdentifier": "is.workflow.actions.dnd.set",
                    "WFWorkflowActionParameters": [
                        "Enabled": enableDoNotDisturb,
                        "FocusModes": [
                            "DisplayString": "Do Not Disturb",
                            "Identifier": "com.apple.donotdisturb.mode.default"
                        ],
                        "AssertionType": "Turned Off"
                    ]
                ]
            ],
            "WFWorkflowInputContentItemClasses": [],
            "WFWorkflowImportQuestions": [],
            "WFWorkflowTypes": ["NCWidget", "Watch"],
            "WFWorkflowHasShortcutInputVariables": false
        ]
        return try PropertyListSerialization.data(fromPropertyList: workflow, format: .xml, options: 0)
    }

    public nonisolated static func listInstalledMacShortcuts() -> [String]? {
        let executable = "/usr/bin/shortcuts"
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = ["list"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8) ?? ""
            return text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        } catch {
            return nil
        }
    }

    public func startMonitoring() {
        guard batteryPollTask == nil else { return }
        if !usesCustomRunnerWithoutLister {
            _ = refreshFocusShortcutStatus()
        }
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

    /// `[FIX-4]` Safely applies a remote Android Focus change to macOS only when both required Shortcuts exist.
    @discardableResult
    private func invokeVerifiedFocusShortcut(enabled: Bool) -> Bool {
        if focusShortcutStatus == .unknown {
            _ = refreshFocusShortcutStatus()
        }
        guard focusShortcutStatus.isReady else {
            lastShortcutSetupMessage = "Skipped Focus sync: \(focusShortcutStatus.summaryText). Click “Setup Focus Shortcuts” to install."
            return false
        }
        shortcutRunner(enabled)
        return true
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
                _ = invokeVerifiedFocusShortcut(enabled: dnd.enabled)
            }

        case .dndSet:
            guard let req = try? envelope.decodePayload(DndSetPayload.self) else { return }
            guard dndSyncDirection.allowsPhoneToMac else { return }
            lastRemoteDndAppliedAt = Date()
            macDndEnabled = req.enabled
            _ = invokeVerifiedFocusShortcut(enabled: req.enabled)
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

            // [FIX-4] Focus Shortcuts verification status & 1-click guided installer
            HStack(spacing: 8) {
                Image(systemName: module.focusShortcutStatus.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(module.focusShortcutStatus.isReady ? .green : .orange)
                Text(module.focusShortcutStatus.summaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                if !module.focusShortcutStatus.isReady {
                    Button("Install Shortcuts") {
                        _ = try? module.generateAndInstallFocusShortcuts()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                }
                Button("Verify") {
                    _ = module.refreshFocusShortcutStatus()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            if let msg = module.lastShortcutSetupMessage {
                Text(msg)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .onAppear {
            if module.focusShortcutStatus == .unknown {
                _ = module.refreshFocusShortcutStatus()
            }
        }
    }
}
