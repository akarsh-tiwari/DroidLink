// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import SwiftUI

public struct DashboardView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    public let onOpenPairing: () -> Void

    public init(onOpenPairing: @escaping () -> Void) {
        self.onOpenPairing = onOpenPairing
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                connectionAndMacSwitcherCard
                if let handoff = manager.bleProximity.pendingHandoff {
                    chipkaoHandoffCard(handoff)
                }
                bleProximityCard
                findMyMacCard
                batteryAndStorageCard
                platformCapabilitiesCard
            }
            .padding()
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("DroidLink")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    onOpenPairing()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(DroidLinkTheme.cobalt)
                }
                .accessibilityLabel("Pair Mac")
            }
        }
    }

    private var connectionAndMacSwitcherCard: some View {
        DroidLinkCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(manager.activeProfile?.friendlyLabel ?? "No Mac Paired")
                            .font(.title3.weight(.bold))
                        if let host = manager.connectedHost {
                            Text(host)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    connectionStatusPill
                }

                if !manager.profiles.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(manager.profiles) { profile in
                                let isSelected = profile.deviceId == manager.activeProfile?.deviceId
                                Button {
                                    manager.switchActiveMac(profile)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: profile.locationPreset.systemImage)
                                            .font(.caption)
                                        Text(profile.friendlyLabel)
                                            .font(.caption.weight(.semibold))
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        isSelected ? DroidLinkTheme.cobalt : Color.secondary.opacity(0.14),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                HStack(spacing: 10) {
                    if let profile = manager.activeProfile {
                        Button {
                            if manager.isConnected {
                                manager.disconnect()
                            } else {
                                manager.connect(to: profile)
                            }
                        } label: {
                            Label(
                                manager.isConnected ? "Disconnect" : "Connect",
                                systemImage: manager.isConnected ? "bolt.slash.fill" : "bolt.fill"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(manager.isConnected ? DroidLinkTheme.crimson : DroidLinkTheme.cobalt)
                    } else {
                        Button {
                            onOpenPairing()
                        } label: {
                            Label("Pair with Mac (QR or PIN)", systemImage: "qrcode.viewfinder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DroidLinkTheme.cobalt)
                    }

                    if let rtt = manager.lastRttMs, manager.isConnected {
                        StatusPillView(text: "\(rtt) ms", color: DroidLinkTheme.emerald, icon: "waveform.path.ecg")
                    }
                }
            }
        }
    }

    private var connectionStatusPill: some View {
        switch manager.connectionState {
        case .connected:
            return StatusPillView(text: "mTLS Connected", color: DroidLinkTheme.emerald)
        case .connecting:
            return StatusPillView(text: "Connecting", color: DroidLinkTheme.amber)
        case .failed:
            return StatusPillView(text: "Offline", color: DroidLinkTheme.crimson)
        case .disconnected:
            return StatusPillView(text: "Disconnected", color: .secondary)
        }
    }

    private func chipkaoHandoffCard(_ handoff: PendingProximityHandoff) -> some View {
        DroidLinkCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "wave.3.right.circle.fill")
                        .font(.title2)
                        .foregroundStyle(DroidLinkTheme.emerald)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Chipkao-Transfer Ready")
                            .font(.headline)
                        Text("\(handoff.summaryTitle) • \(handoff.rssiDbm) dBm")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                HStack(spacing: 12) {
                    Button("Send Now") {
                        manager.bleProximity.confirmPendingHandoff()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DroidLinkTheme.emerald)

                    Button("Dismiss") {
                        manager.bleProximity.dismissPendingHandoff()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private var bleProximityCard: some View {
        DroidLinkCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("BLE Proximity (Chipkao)", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.headline)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { manager.bleProximity.isEnabled },
                        set: { enabled in
                            if enabled { manager.bleProximity.start() } else { manager.bleProximity.stop() }
                        }
                    ))
                    .labelsHidden()
                }

                HStack {
                    StatusPillView(
                        text: manager.bleProximity.rangeBand.rawValue,
                        color: manager.bleProximity.isProximityTriggered ? DroidLinkTheme.emerald : DroidLinkTheme.cobalt,
                        icon: "dot.radiowaves.left.and.right"
                    )
                    if let rssi = manager.bleProximity.smoothedRssiDbm {
                        Text("\(Int(rssi.rounded())) dBm")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(manager.bleProximity.bluetoothStateText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if manager.isConnected {
                    Button {
                        manager.bleProximity.triggerChipkaoHandoff(
                            payloadKind: "clipboard",
                            summaryTitle: "Current Clipboard"
                        )
                    } label: {
                        Label("Trigger Proximity Handoff", systemImage: "paperplane.fill")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private var findMyMacCard: some View {
        DroidLinkCard {
            HStack(spacing: 14) {
                Image(systemName: manager.telemetry.isMacRinging ? "bell.and.waves.left.and.right.fill" : "laptopcomputer.and.iphone")
                    .font(.title2)
                    .foregroundStyle(manager.telemetry.isMacRinging ? DroidLinkTheme.crimson : DroidLinkTheme.cobalt)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Find My Mac")
                        .font(.headline)
                    Text(manager.telemetry.lastMacAckMessage ?? "Ring your Mac at full volume even when muted.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(manager.telemetry.isMacRinging ? "Stop" : "Ring") {
                    if manager.telemetry.isMacRinging {
                        manager.telemetry.stopRingingMyMac()
                    } else {
                        manager.telemetry.ringMyMac()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(manager.telemetry.isMacRinging ? DroidLinkTheme.crimson : DroidLinkTheme.cobalt)
                .disabled(!manager.isConnected)
            }
        }
    }

    private var batteryAndStorageCard: some View {
        DroidLinkCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Battery & Storage Reporting", systemImage: "battery.100.bolt")
                        .font(.headline)
                    Spacer()
                    Button("Sync") {
                        manager.telemetry.pushCurrentStatus(toDeviceId: manager.activeProfile?.deviceId)
                    }
                    .font(.caption.weight(.semibold))
                    .disabled(!manager.isConnected)
                }

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(manager.telemetry.batteryLevelPercent)%")
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(manager.telemetry.batteryLevelPercent <= 15 ? DroidLinkTheme.crimson : DroidLinkTheme.emerald)
                        Text(manager.telemetry.isCharging ? "Charging" : (manager.telemetry.isLowPowerMode ? "Low Power" : "On Battery"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Divider().frame(height: 36)

                    VStack(alignment: .leading, spacing: 4) {
                        let used = ByteFormatting.format(manager.telemetry.storageUsedBytes)
                        let total = ByteFormatting.format(manager.telemetry.storageTotalBytes)
                        Text("\(used) / \(total)")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                        ProgressView(
                            value: manager.telemetry.storageTotalBytes > 0
                                ? Double(manager.telemetry.storageUsedBytes) / Double(manager.telemetry.storageTotalBytes)
                                : 0
                        )
                        .tint(DroidLinkTheme.cobalt)
                        Text("Free: \(ByteFormatting.format(manager.telemetry.storageFreeBytes))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var platformCapabilitiesCard: some View {
        DroidLinkCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("iOS Platform Capabilities", systemImage: "checkmark.shield.fill")
                        .font(.headline)
                        .foregroundStyle(DroidLinkTheme.cobalt)
                    Spacer()
                    StatusPillView(text: "Protocol v\(DroidLinkPorts.protocolVersion)", color: DroidLinkTheme.cobalt)
                }
                Text("Android-only OS features are automatically omitted from iOS capability negotiation rather than shown as broken controls:")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(manager.platformProfile.unsupportedFeatures) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.caption.weight(.semibold))
                            Text(item.reason)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}
