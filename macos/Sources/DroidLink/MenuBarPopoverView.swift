import Foundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Central macOS coordinator wiring all Batch 1, 2, and 3 modules together for both Menu Bar & Dashboard Window.
@MainActor
public final class DroidLinkAppState: ObservableObject {
    @Published public var selectedDeviceId: String?

    public let localDeviceId: String
    public let trustStore: DeviceTrustStore
    public let pairingController: QRPairingController
    public let reconnectEngine: AutoReconnectEngine
    public let notifications: NotificationSyncModule
    public let smsAndCall: SmsAndCallModule
    public let mediaAndRemote: MediaAndRemoteModule
    public let findMyPhone: FindMyPhoneModule
    public let scrcpy: ScrcpyController
    public let clipboard: ClipboardHistoryModule
    public let fileSync: FileAndFolderSyncModule
    public let systemSync: SystemSyncModule
    public let avBridge: VirtualAvBridge
    public let bleProximity: BleProximityEngine
    public let parallelChunkedTransfer: ParallelChunkedTransferEngine
    public let findMyMac: FindMyMacModule
    public let screenshotAutoPush: ScreenshotAutoPushModule
    public let quickNotes: QuickNotesModule
    public let scheduledBackup: ScheduledBackupModule
    public let webCompanion: LocalWebCompanionServer

    public init(
        localDeviceId: String = UserDefaults.standard.string(forKey: "droidlink.localDeviceId") ?? UUID().uuidString,
        localCertFingerprint: String = "",
        localCertPem: String = ""
    ) {
        self.localDeviceId = localDeviceId
        UserDefaults.standard.set(localDeviceId, forKey: "droidlink.localDeviceId")

        let trustStore = DeviceTrustStore()
        self.trustStore = trustStore

        let pairing = QRPairingController(
            localDeviceId: localDeviceId,
            localCertFingerprint: localCertFingerprint,
            localCertPem: localCertPem,
            trustStore: trustStore
        )
        self.pairingController = pairing

        let engine = AutoReconnectEngine(
            localDeviceId: localDeviceId,
            localCertFingerprint: localCertFingerprint,
            trustStore: trustStore,
            pairingController: pairing
        )
        self.reconnectEngine = engine

        self.notifications = NotificationSyncModule(router: engine)
        self.smsAndCall = SmsAndCallModule(router: engine)
        self.mediaAndRemote = MediaAndRemoteModule(router: engine)
        self.findMyPhone = FindMyPhoneModule(router: engine)
        self.scrcpy = ScrcpyController()
        self.clipboard = ClipboardHistoryModule(router: engine)
        self.fileSync = FileAndFolderSyncModule(router: engine)
        self.systemSync = SystemSyncModule(router: engine)
        self.avBridge = VirtualAvBridge(router: engine)
        self.bleProximity = BleProximityEngine(router: engine)
        self.parallelChunkedTransfer = ParallelChunkedTransferEngine(router: engine)
        self.findMyMac = FindMyMacModule(router: engine)
        self.screenshotAutoPush = ScreenshotAutoPushModule(router: engine)
        self.quickNotes = QuickNotesModule(router: engine)
        self.scheduledBackup = ScheduledBackupModule(router: engine)

        self.webCompanion = LocalWebCompanionServer(
            clipboardModule: clipboard,
            fileSyncModule: fileSync,
            quickNotesModule: quickNotes,
            androidDevicesProvider: {
                trustStore.pairedDevices.map(\.deviceId)
            }
        )

        self.clipboard.onServeLocalFileHandle = { [weak self] fileURL, targetDeviceId, transferId in
            guard let self else { return }
            let peer = self.trustStore.device(for: targetDeviceId)
            let host = peer?.lastKnownIp ?? ""
            if !host.isEmpty {
                _ = self.parallelChunkedTransfer.sendFile(
                    url: fileURL,
                    peerDeviceId: targetDeviceId,
                    peerName: peer?.deviceName ?? "Android",
                    peerHost: host,
                    existingTransferId: transferId
                )
            } else {
                self.fileSync.sendFiles([fileURL], toDeviceId: targetDeviceId)
            }
        }

        [
            notifications as DroidLinkFeatureModule,
            smsAndCall,
            mediaAndRemote,
            findMyPhone,
            clipboard,
            fileSync,
            systemSync,
            avBridge,
            bleProximity,
            parallelChunkedTransfer,
            findMyMac,
            screenshotAutoPush,
            quickNotes,
            scheduledBackup
        ].forEach { engine.register(module: $0) }

        self.selectedDeviceId = trustStore.pairedDevices.first?.deviceId
    }

    public func startServices() {
        reconnectEngine.start()
        fileSync.startFileServer()
        parallelChunkedTransfer.startServer()
        bleProximity.start()
        clipboard.startMonitoring()
        systemSync.startMonitoring()
        webCompanion.start()
    }

    public var effectiveDeviceId: String? {
        selectedDeviceId ?? reconnectEngine.activeDeviceId ?? trustStore.pairedDevices.first?.deviceId
    }

    public var effectiveDevice: PairedDeviceRecord? {
        guard let id = effectiveDeviceId else { return nil }
        return trustStore.device(for: id)
    }

    public var activeContinuityPeerName: String? {
        effectiveDevice?.deviceName
    }

    public var continuityConnected: Bool {
        transportPillText(for: effectiveDeviceId).isConnected
    }

    public func transportPillText(for deviceId: String?) -> (label: String, isConnected: Bool, isUsb: Bool) {
        guard let id = deviceId, let state = reconnectEngine.connectionStates[id] else {
            return ("Offline", false, false)
        }
        switch state {
        case .connected(_, let transport):
            return (transport == "usb" ? "USB" : "Wi-Fi", true, transport == "usb")
        case .probing, .handshaking:
            return ("Reconnecting…", false, false)
        case .repairRequired:
            return ("Re-Pair Needed", false, false)
        case .disconnected:
            return ("Searching…", false, false)
        }
    }
}

/// Classic Apple Continuity Menu Bar Popover:
/// Multi-device switcher, live battery ring, USB/Wi-Fi pill, AirDrop quick-drop zone, and 1-click tiles.
public struct MenuBarPopoverView: View {
    @ObservedObject private var appState: DroidLinkAppState
    @ObservedObject private var trustStore: DeviceTrustStore
    @ObservedObject private var reconnectEngine: AutoReconnectEngine
    @ObservedObject private var systemSync: SystemSyncModule
    @ObservedObject private var findMyPhone: FindMyPhoneModule
    @ObservedObject private var scrcpy: ScrcpyController

    private let onOpenDashboard: (DashboardSection?) -> Void

    @State private var isDropTargeted: Bool = false

    private let emerald = Color(red: 0.06, green: 0.73, blue: 0.51)
    private let cobalt = Color(red: 0.15, green: 0.39, blue: 0.92)

    public init(
        appState: DroidLinkAppState,
        onOpenDashboard: @escaping (DashboardSection?) -> Void = { _ in }
    ) {
        self.appState = appState
        self.trustStore = appState.trustStore
        self.reconnectEngine = appState.reconnectEngine
        self.systemSync = appState.systemSync
        self.findMyPhone = appState.findMyPhone
        self.scrcpy = appState.scrcpy
        self.onOpenDashboard = onOpenDashboard
    }

    public var body: some View {
        let deviceId = appState.effectiveDeviceId
        let device = appState.effectiveDevice
        let pill = appState.transportPillText(for: deviceId)
        let battery = deviceId.flatMap { systemSync.phoneBatteryByDevice[$0] }
        let isRinging = deviceId.flatMap { findMyPhone.statusByDevice[$0]?.ringing } ?? false

        VStack(spacing: 14) {
            // Header: Multi-Device Switcher & Live Battery Ring
            HStack(spacing: 12) {
                batteryRingView(battery: battery)

                VStack(alignment: .leading, spacing: 4) {
                    if trustStore.pairedDevices.count > 1 {
                        Menu {
                            ForEach(trustStore.pairedDevices) { dev in
                                Button {
                                    appState.selectedDeviceId = dev.deviceId
                                } label: {
                                    Text(dev.deviceName)
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(device?.deviceName ?? "No Device Paired")
                                    .font(.system(size: 14, weight: .semibold))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(device?.deviceName ?? "No Device Paired")
                            .font(.system(size: 14, weight: .semibold))
                    }

                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(pill.isConnected ? emerald : Color.orange)
                                .frame(width: 6, height: 6)
                            Text(pill.label)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill((pill.isConnected ? emerald : Color.orange).opacity(0.14))
                        )
                        .foregroundStyle(pill.isConnected ? emerald : Color.orange)

                        if let temp = battery?.temperatureC {
                            Text("\(Int(temp.rounded()))°C")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                Button {
                    onOpenDashboard(.overview)
                } label: {
                    Image(systemName: "macwindow")
                        .font(.system(size: 13, weight: .medium))
                        .padding(7)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help("Open DroidLink Dashboard")
            }

            Divider().opacity(0.5)

            // AirDrop Quick-Drop Zone
            VStack(spacing: 4) {
                Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "airplayaudio")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isDropTargeted ? cobalt : .secondary)
                Text(isDropTargeted ? "Release to Send to \(device?.deviceName ?? "Phone")" : "Drop Files or Folders to AirDrop")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isDropTargeted ? cobalt : .primary)
                Text("Instant local LAN / USB transfer with SHA-256 check")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isDropTargeted ? cobalt.opacity(0.12) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? cobalt : Color.primary.opacity(0.12),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 1.2 : 0.6, dash: [4, 3])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleFileDrop(providers: providers, deviceId: deviceId)
            }

            // 1-Click Continuity Action Tiles (2-Column Grid)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                quickActionTile(
                    title: scrcpy.isRunning ? "Stop Mirror" : "Mirror Screen",
                    subtitle: scrcpy.isRunning ? "Active 60fps" : "60fps + Audio",
                    icon: "iphone.and.arrow.forward",
                    tint: scrcpy.isRunning ? emerald : cobalt
                ) {
                    if scrcpy.isRunning {
                        scrcpy.stopMirroring()
                    } else {
                        if let ip = device?.lastKnownIp { scrcpy.options.wifiIpAddress = ip }
                        scrcpy.startMirroring(deviceDisplayName: device?.deviceName ?? "DroidLink")
                    }
                }

                quickActionTile(
                    title: "Send Files",
                    subtitle: "AirDrop Picker",
                    icon: "paperplane.fill",
                    tint: cobalt
                ) {
                    openSendFilesPanel(deviceId: deviceId)
                }

                quickActionTile(
                    title: "Sync Clipboard",
                    subtitle: "\(appState.clipboard.history.count) saved",
                    icon: "doc.on.clipboard",
                    tint: .primary
                ) {
                    if let latest = appState.clipboard.history.first {
                        appState.clipboard.copyItemToMacClipboard(latest, alsoPushToPhone: true)
                    } else {
                        onOpenDashboard(.clipboard)
                    }
                }

                quickActionTile(
                    title: isRinging ? "Stop Alarm" : "Find Phone",
                    subtitle: isRinging ? "Ringing now" : "Max Vol + Flash",
                    icon: "bell.and.waves.left.and.right.fill",
                    tint: isRinging ? .red : .orange
                ) {
                    if isRinging {
                        findMyPhone.stopRinging(deviceId: deviceId)
                    } else {
                        findMyPhone.ringPhone(deviceId: deviceId)
                    }
                }
            }

            // Presentation Remote & Dashboard Bar
            HStack(spacing: 8) {
                Button {
                    onOpenDashboard(.mediaAndRemote)
                } label: {
                    Label("Presentation Remote", systemImage: "play.rectangle.on.rectangle")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))

                Button {
                    onOpenDashboard(.iphoneWebShare)
                } label: {
                    Image(systemName: "qrcode")
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                .help("iPhone Web Share QR")
            }

            Divider().opacity(0.5)

            HStack {
                Button("Open Dashboard…") {
                    onOpenDashboard(.overview)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(cobalt)

                Spacer()

                Button("Reconnect") {
                    reconnectEngine.triggerImmediateReconnectAll()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 332)
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private func batteryRingView(battery: BatteryStatusPayload?) -> some View {
        let pct = Double(battery?.levelPercent ?? 0) / 100.0
        let ringColor: Color = {
            guard let b = battery else { return .secondary }
            if b.isCharging { return emerald }
            return b.levelPercent <= 20 ? .red : cobalt
        }()

        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.10), lineWidth: 3.5)
            Circle()
                .trim(from: 0, to: CGFloat(max(0.02, pct)))
                .stroke(ringColor, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))

            VStack(spacing: 0) {
                if battery?.isCharging == true {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(emerald)
                }
                Text(battery != nil ? "\(battery!.levelPercent)" : "--")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
            }
        }
        .frame(width: 40, height: 40)
    }

    @ViewBuilder
    private func quickActionTile(
        title: String,
        subtitle: String,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(tint.opacity(0.12)))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    private func openSendFilesPanel(deviceId: String?) {
        guard let deviceId else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        if panel.runModal() == .OK {
            appState.fileSync.sendFiles(panel.urls, toDeviceId: deviceId)
        }
    }

    private func handleFileDrop(providers: [NSItemProvider], deviceId: String?) -> Bool {
        guard let deviceId else { return false }
        var handled = false
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                handled = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        appState.fileSync.sendFiles([url], toDeviceId: deviceId)
                    }
                }
            }
        }
        return handled
    }
}
