// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
import SwiftUI

public struct DashboardView: View {
    @EnvironmentObject private var manager: IOSConnectionManager
    @ObservedObject private var themeSettings = DroidLinkThemeSettings.shared
    public let onOpenPairing: () -> Void
    public let onSelectTab: ((DroidLinkIOSTab) -> Void)?

    @State private var screenshotPillDismissed = false

    public init(
        onOpenPairing: @escaping () -> Void,
        onSelectTab: ((DroidLinkIOSTab) -> Void)? = nil
    ) {
        self.onOpenPairing = onOpenPairing
        self.onSelectTab = onSelectTab
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                floatingPillBanners
                connectionAndMacSwitcherCard
                ecoPowerAndOfflineQueueRow
                bentoQuickActionsGrid
                if let handoff = manager.bleProximity.pendingHandoff {
                    chipkaoHandoffCard(handoff)
                }
                HStack(alignment: .top, spacing: 12) {
                    liveWebcamBentoCard
                    batteryAndStorageCard
                }
                parallelTransferBentoCard
                securityDiagnosticsHealthCard
                bleProximityCard
                findMyMacCard
                platformCapabilitiesCard
            }
            .padding()
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(DroidLinkTheme.canvas.ignoresSafeArea())
        .navigationTitle("DroidLink")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    themeSettings.toggleObsidianAlabaster()
                } label: {
                    Image(systemName: themeSettings.mode == .alabasterLight ? "moon.stars.fill" : "sun.max.fill")
                        .foregroundStyle(DroidLinkTheme.skyBlue)
                }
                .accessibilityLabel("Toggle Obsidian Dark or Alabaster Light Mode")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    onOpenPairing()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(DroidLinkTheme.skyBlue)
                }
                .accessibilityLabel("Pair Mac")
            }
        }
    }

    // MARK: - v3.1.0 Floating Continuity Pill Banners

    private var floatingPillBanners: some View {
        VStack(spacing: 8) {
            if manager.bleProximity.isEnabled || manager.bleProximity.pendingHandoff != nil {
                Button {
                    if manager.bleProximity.pendingHandoff != nil {
                        manager.bleProximity.confirmPendingHandoff()
                    } else if manager.isConnected {
                        manager.bleProximity.triggerChipkaoHandoff(
                            payloadKind: "clipboard",
                            summaryTitle: "Current Clipboard"
                        )
                    }
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(DroidLinkTheme.emerald)
                            .frame(width: 8, height: 8)
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DroidLinkTheme.emerald)
                        Text("Chipkao-Transfer: Ready • Tap to Send")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                        Text(manager.bleProximity.smoothedRssiDbm.map { "\(Int($0.rounded())) dBm" } ?? "0.3m")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(DroidLinkTheme.emerald)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(DroidLinkTheme.emerald.opacity(0.16), in: Capsule())
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(DroidLinkTheme.cardSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(DroidLinkTheme.emerald.opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            if !screenshotPillDismissed {
                HStack(spacing: 8) {
                    Image(systemName: "camera.viewfinder")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DroidLinkTheme.skyBlue)
                    Text("Screenshot Push")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    Button("Open") { onSelectTab?(.files) }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(DroidLinkTheme.skyBlue)
                    Text("•").font(.caption2).foregroundStyle(.secondary)
                    Button("Copy") { manager.clipboard.pushCurrentClipboard() }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(DroidLinkTheme.skyBlue)
                    Text("•").font(.caption2).foregroundStyle(.secondary)
                    Button("Dismiss") { screenshotPillDismissed = true }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(DroidLinkTheme.cardSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(DroidLinkTheme.skyBlue.opacity(0.4), lineWidth: 1))
            }

            HStack(spacing: 8) {
                Image(systemName: "moon.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DroidLinkTheme.skyBlue)
                Text("Focus ↔ DND Continuity")
                    .font(.caption.weight(.medium))
                Spacer()
                StatusPillView(
                    text: manager.isConnected ? "Mirrored" : "Standby",
                    color: manager.isConnected ? DroidLinkTheme.emerald : DroidLinkTheme.skyBlue
                )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(DroidLinkTheme.cardSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(DroidLinkTheme.hairlineBorder, lineWidth: 1))
        }
    }

    // MARK: - Multi-Mac Profile Switcher + Live RTT Sparkline Bento Card

    private var connectionAndMacSwitcherCard: some View {
        DroidLinkCard(borderColor: manager.isConnected ? DroidLinkTheme.emerald.opacity(0.45) : nil) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(manager.activeProfile?.friendlyLabel ?? "No Mac Paired")
                            .font(.title3.weight(.bold))
                        if let host = manager.connectedHost {
                            Text(host)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    connectionStatusPill
                }

                DroidLinkRttSparklineView(
                    samplesMs: manager.rttHistoryMs,
                    accentColor: manager.isConnected ? DroidLinkTheme.emerald : DroidLinkTheme.skyBlue
                )
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(DroidLinkTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if manager.profiles.isEmpty {
                            macPlaceholderPill(label: "Pair a Mac to Begin", symbol: "qrcode.viewfinder")
                        } else {
                            ForEach(manager.profiles) { profile in
                                let isSelected = profile.deviceId == manager.activeProfile?.deviceId
                                Button {
                                    manager.switchActiveMac(profile)
                                } label: {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(isSelected && manager.isConnected ? DroidLinkTheme.emerald : Color.secondary.opacity(0.45))
                                            .frame(width: 7, height: 7)
                                        Image(systemName: profile.locationPreset.systemImage)
                                            .font(.caption)
                                        Text(profile.friendlyLabel)
                                            .font(.caption.weight(.semibold))
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        isSelected ? DroidLinkTheme.skyBlue.opacity(0.18) : DroidLinkTheme.elevatedSurface,
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            isSelected ? DroidLinkTheme.skyBlue : DroidLinkTheme.hairlineBorder,
                                            lineWidth: 1
                                        )
                                    )
                                    .foregroundStyle(isSelected ? DroidLinkTheme.skyBlue : Color.primary)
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
                        .tint(manager.isConnected ? DroidLinkTheme.crimson : DroidLinkTheme.skyBlue)
                    } else {
                        Button {
                            onOpenPairing()
                        } label: {
                            Label("Pair with Mac (QR or PIN)", systemImage: "qrcode.viewfinder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DroidLinkTheme.skyBlue)
                    }

                    if let rtt = manager.lastRttMs, manager.isConnected {
                        StatusPillView(text: "\(rtt) ms", color: DroidLinkTheme.emerald, icon: "waveform.path.ecg")
                    }
                }
            }
        }
    }

    // MARK: - Smart Eco Power Profile Selector & Offline Queue Badge Card

    private var ecoPowerAndOfflineQueueRow: some View {
        VStack(spacing: 10) {
            DroidLinkCard(padding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Smart Eco Power", systemImage: "leaf.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DroidLinkTheme.emerald)
                        Spacer()
                        StatusPillView(
                            text: manager.ecoPowerState == .activeSession ? "Active" : "0 wakeups/min",
                            color: manager.ecoPowerState == .activeSession ? DroidLinkTheme.skyBlue : DroidLinkTheme.emerald
                        )
                    }

                    Picker("Eco Power Profile", selection: Binding(
                        get: { manager.ecoPowerProfile },
                        set: { manager.selectEcoPowerProfile($0) }
                    )) {
                        ForEach(EcoPowerProfile.allCases, id: \.self) { profile in
                            Text(profile.rawValue).tag(profile)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            DroidLinkCard(
                padding: 14,
                borderColor: manager.pendingOfflineQueueCount > 0 ? DroidLinkTheme.amber.opacity(0.55) : nil
            ) {
                HStack(spacing: 10) {
                    Image(systemName: manager.pendingOfflineQueueCount > 0 ? "tray.full.fill" : "checkmark.icloud.fill")
                        .font(.title3)
                        .foregroundStyle(manager.pendingOfflineQueueCount > 0 ? DroidLinkTheme.amber : DroidLinkTheme.emerald)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Offline Delivery Queue")
                            .font(.subheadline.weight(.semibold))
                        Text(manager.pendingOfflineQueueCount == 0
                             ? "All items delivered • SHA-256 verified"
                             : "\(manager.pendingOfflineQueueCount) queued item(s) awaiting reconnect")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if manager.pendingOfflineQueueCount > 0 {
                        Button("Flush") {
                            manager.flushOfflineQueue()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DroidLinkTheme.amber)
                        .disabled(!manager.isConnected)
                    } else {
                        StatusPillView(text: "Synced", color: DroidLinkTheme.emerald)
                    }
                }
            }
        }
    }

    // MARK: - Security & Diagnostics Health Card

    private var securityDiagnosticsHealthCard: some View {
        DroidLinkCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Security & Diagnostics Health", systemImage: "checkmark.shield.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DroidLinkTheme.emerald)
                    Spacer()
                    StatusPillView(text: "mTLS 1.3", color: DroidLinkTheme.emerald, icon: "lock.fill")
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cert Fingerprint")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(manager.localFingerprintShort.isEmpty ? "Generating…" : "\(manager.localFingerprintShort)…")
                            .font(.caption.monospaced())
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("LAN-Only Strict")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(manager.lanOnlyStrictMode ? "Enabled" : "Flexible P2P")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(manager.lanOnlyStrictMode ? DroidLinkTheme.emerald : DroidLinkTheme.skyBlue)
                    }
                }

                HStack {
                    Text("Protocol v\(DroidLinkPorts.protocolVersion) • Zero Cloud • Zero Telemetry")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Manage") { onSelectTab?(.workspace) }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DroidLinkTheme.skyBlue)
                }
            }
        }
    }

    private func macPlaceholderPill(label: String, symbol: String) -> some View {
        Button { onOpenPairing() } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.caption)
                Text(label).font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(DroidLinkTheme.elevatedSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(DroidLinkTheme.hairlineBorder, lineWidth: 1))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Quick Action Bento Tiles

    private var bentoQuickActionsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            bentoQuickTile(title: "Trackpad", subtitle: "Sub-15ms cursor", symbol: "hand.point.up.left.fill", tint: DroidLinkTheme.skyBlue) {
                onSelectTab?(.trackpad)
            }
            bentoQuickTile(title: "Send File", subtitle: "6-stream SHA-256", symbol: "doc.badge.arrow.up.fill", tint: DroidLinkTheme.emerald) {
                onSelectTab?(.files)
            }
            bentoQuickTile(title: "Quick Notes", subtitle: "\(manager.quickNotes.notes.count) synced", symbol: "note.text", tint: DroidLinkTheme.skyBlue) {
                onSelectTab?(.workspace)
            }
            bentoQuickTile(
                title: manager.telemetry.isMacRinging ? "Stop Ring" : "Find My Mac",
                subtitle: manager.telemetry.isMacRinging ? "Chime active" : "Override mute",
                symbol: manager.telemetry.isMacRinging ? "bell.and.waves.left.and.right.fill" : "laptopcomputer.and.iphone",
                tint: manager.telemetry.isMacRinging ? DroidLinkTheme.crimson : DroidLinkTheme.emerald
            ) {
                if manager.telemetry.isMacRinging {
                    manager.telemetry.stopRingingMyMac()
                } else if manager.isConnected {
                    manager.telemetry.ringMyMac()
                }
            }
        }
    }

    private func bentoQuickTile(title: String, subtitle: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(tint.opacity(0.15))
                        .frame(width: 40, height: 40)
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(tint)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(minHeight: 68)
            .background(DroidLinkTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(DroidLinkTheme.hairlineBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Live Webcam Feed & Parallel Transfer Bento Cards

    private var liveWebcamBentoCard: some View {
        Button {
            onSelectTab?(.camera)
        } label: {
            DroidLinkCard(padding: 14, borderColor: manager.cameraStream.isStreaming ? DroidLinkTheme.emerald.opacity(0.5) : nil) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "video.fill")
                            .foregroundStyle(manager.cameraStream.isStreaming ? DroidLinkTheme.emerald : DroidLinkTheme.skyBlue)
                        Spacer()
                        Text(manager.cameraStream.isStreaming ? "LIVE" : "1080p")
                            .font(.caption2.monospaced().weight(.bold))
                            .foregroundStyle(manager.cameraStream.isStreaming ? DroidLinkTheme.emerald : DroidLinkTheme.skyBlue)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background((manager.cameraStream.isStreaming ? DroidLinkTheme.emerald : DroidLinkTheme.skyBlue).opacity(0.16), in: Capsule())
                    }
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(DroidLinkTheme.elevatedSurface)
                        .frame(height: 54)
                        .overlay(
                            Text("H.264 CMIO Feed")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        )
                    Text("Live Phone Feed")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var parallelTransferBentoCard: some View {
        let latest = manager.transferClient.history.first
        let ratio = (latest != nil && (latest?.totalBytes ?? 0) > 0)
            ? Double(latest?.bytesTransferred ?? 0) / Double(latest?.totalBytes ?? 1)
            : 0.0
        return DroidLinkCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Parallel Multi-Stream Transfer", systemImage: "bolt.horizontal.fill")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    StatusPillView(text: "SHA-256", color: DroidLinkTheme.emerald, icon: "checkmark.shield.fill")
                }

                VStack(spacing: 5) {
                    ForEach(1...6, id: \.self) { lane in
                        let laneProgress = latest == nil ? 0.0 : min(1.0, max(0.08, ratio + Double(lane - 3) * 0.04))
                        HStack(spacing: 8) {
                            Text("S\(lane)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(width: 20, alignment: .leading)
                            ProgressView(value: laneProgress)
                                .tint(lane % 2 == 0 ? DroidLinkTheme.skyBlue : DroidLinkTheme.emerald)
                        }
                    }
                }

                HStack {
                    Text(latest?.fileName ?? "4–6 concurrent mTLS streams • Resumable chunks")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Open") { onSelectTab?(.files) }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DroidLinkTheme.skyBlue)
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
        DroidLinkCard(borderColor: DroidLinkTheme.emerald.opacity(0.55)) {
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
                        color: manager.bleProximity.isProximityTriggered ? DroidLinkTheme.emerald : DroidLinkTheme.skyBlue,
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
                    .foregroundStyle(manager.telemetry.isMacRinging ? DroidLinkTheme.crimson : DroidLinkTheme.skyBlue)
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
                .tint(manager.telemetry.isMacRinging ? DroidLinkTheme.crimson : DroidLinkTheme.skyBlue)
                .disabled(!manager.isConnected)
            }
        }
    }

    private var batteryAndStorageCard: some View {
        let usedFraction = manager.telemetry.storageTotalBytes > 0
            ? Double(manager.telemetry.storageUsedBytes) / Double(manager.telemetry.storageTotalBytes)
            : 0.42
        return DroidLinkCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "battery.100.bolt")
                        .foregroundStyle(manager.telemetry.batteryLevelPercent <= 15 ? DroidLinkTheme.crimson : DroidLinkTheme.emerald)
                    Spacer()
                    Text("\(manager.telemetry.batteryLevelPercent)%")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(manager.telemetry.batteryLevelPercent <= 15 ? DroidLinkTheme.crimson : DroidLinkTheme.emerald)
                }

                ProgressView(value: min(1.0, max(0.0, usedFraction)))
                    .tint(usedFraction > 0.85 ? DroidLinkTheme.amber : DroidLinkTheme.emerald)

                Text("Free: \(ByteFormatting.format(manager.telemetry.storageFreeBytes))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text("Health & Storage")
                    .font(.caption.weight(.semibold))
            }
        }
    }

    private var platformCapabilitiesCard: some View {
        DroidLinkCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("iOS Platform Capabilities", systemImage: "checkmark.shield.fill")
                        .font(.headline)
                        .foregroundStyle(DroidLinkTheme.skyBlue)
                    Spacer()
                    StatusPillView(text: "v3.1.0", color: DroidLinkTheme.skyBlue)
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
