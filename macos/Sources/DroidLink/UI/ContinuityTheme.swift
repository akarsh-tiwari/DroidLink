// Built with DroidLink by Vaibhav Tripathi.

import AppKit
import DroidLinkCore
import SwiftUI

/// Unified DroidLink v2.5.0 Continuity Design System for macOS 14+.
/// Dark mode: #0B0F17 obsidian-slate canvas, #131A26 elevated cards, #1E293B 1px hairline borders,
/// #10B981 crisp emerald live connection indicators, and #38BDF8 subtle sky-blue active highlights.
/// Light mode: clean Alabaster #F8FAFC canvas with #FFFFFF cards and #E2E8F0 hairlines.
public enum ContinuityTheme {
    public static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    public static let canvas = adaptive(
        dark: NSColor(srgbRed: 0.043, green: 0.059, blue: 0.090, alpha: 1.0),   // #0B0F17
        light: NSColor(srgbRed: 0.973, green: 0.980, blue: 0.988, alpha: 1.0)  // #F8FAFC
    )

    public static let cardSurface = adaptive(
        dark: NSColor(srgbRed: 0.075, green: 0.102, blue: 0.149, alpha: 0.92), // #131A26
        light: NSColor(srgbRed: 1.000, green: 1.000, blue: 1.000, alpha: 0.94) // #FFFFFF
    )

    public static let elevatedSurface = adaptive(
        dark: NSColor(srgbRed: 0.094, green: 0.133, blue: 0.196, alpha: 0.95), // #182232
        light: NSColor(srgbRed: 0.945, green: 0.961, blue: 0.976, alpha: 1.0)  // #F1F5F9
    )

    public static let hairlineBorder = adaptive(
        dark: NSColor(srgbRed: 0.118, green: 0.161, blue: 0.231, alpha: 1.0),   // #1E293B
        light: NSColor(srgbRed: 0.886, green: 0.910, blue: 0.941, alpha: 1.0)  // #E2E8F0
    )

    public static let emerald = Color(red: 0.063, green: 0.725, blue: 0.506)   // #10B981
    public static let skyBlue = Color(red: 0.220, green: 0.741, blue: 0.973)   // #38BDF8
    public static let cobalt = Color(red: 0.145, green: 0.388, blue: 0.922)    // #2563EB
    public static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)     // #F59E0B
    public static let crimson = Color(red: 0.937, green: 0.267, blue: 0.267)   // #EF4444
}

public struct ContinuityBentoCard<Content: View>: View {
    private let highlightBorder: Color?
    private let padding: CGFloat
    private let content: Content

    public init(
        highlightBorder: Color? = nil,
        padding: CGFloat = 14,
        @ViewBuilder content: () -> Content
    ) {
        self.highlightBorder = highlightBorder
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(ContinuityTheme.cardSurface.opacity(0.78))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(highlightBorder ?? ContinuityTheme.hairlineBorder, lineWidth: 1)
            )
    }
}

/// Phase 5 macOS Floating Pill Banners (BLE Proximity, Screenshot Auto-Push, Focus/DND Sync).
public struct ContinuityFloatingBannersBar: View {
    @ObservedObject var appState: DroidLinkAppState
    let deviceId: String
    @State private var dismissedScreenshotId: String?

    public init(appState: DroidLinkAppState, deviceId: String) {
        self.appState = appState
        self.deviceId = deviceId
    }

    public var body: some View {
        VStack(spacing: 8) {
            // 1. BLE Proximity Floating Pill
            if appState.bleProximity.isBleRunning || appState.bleProximity.overlayState != .hidden {
                HStack(spacing: 10) {
                    Circle()
                        .fill(ContinuityTheme.emerald)
                        .frame(width: 8, height: 8)
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .foregroundStyle(ContinuityTheme.emerald)
                    Text("Chipkao-Transfer: Ready • Tap to Send")
                        .font(.caption.weight(.semibold))
                    if let rssi = appState.bleProximity.lastObservedRssiDbm {
                        Text("\(rssi) dBm")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(ContinuityTheme.emerald)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(ContinuityTheme.emerald.opacity(0.16)))
                    }
                    Spacer()
                    Button("Send File") {
                        appState.fileSync.sendFiles([], toDeviceId: deviceId)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(deviceId.isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(ContinuityTheme.cardSurface)
                        .overlay(Capsule().strokeBorder(ContinuityTheme.emerald.opacity(0.45), lineWidth: 1))
                )
            }

            // 2. Live Screenshot Auto-Push Pill ("Open • Copy • Dismiss")
            if let latest = appState.screenshotAutoPush.recentScreenshots.first,
               latest.id != dismissedScreenshotId {
                HStack(spacing: 10) {
                    Image(systemName: "camera.viewfinder")
                        .foregroundStyle(ContinuityTheme.skyBlue)
                    Text("Screenshot Auto-Push: \(latest.payload.fileName)")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    Button("Open") {
                        NSWorkspace.shared.open(latest.cachedFileURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Button("Copy") {
                        if let img = NSImage(contentsOf: latest.cachedFileURL) {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.writeObjects([img])
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Button("Dismiss") {
                        dismissedScreenshotId = latest.id
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(ContinuityTheme.cardSurface)
                        .overlay(Capsule().strokeBorder(ContinuityTheme.skyBlue.opacity(0.45), lineWidth: 1))
                )
            }

            // 3. Focus / DND Bidirectional Sync Pill
            HStack(spacing: 10) {
                Image(systemName: "moon.fill")
                    .foregroundStyle(appState.systemSync.dndSyncDirection == .off ? Color.secondary : ContinuityTheme.skyBlue)
                Text("Focus ↔ DND Sync")
                    .font(.caption.weight(.semibold))
                Text(appState.systemSync.dndSyncDirection.displayName)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(ContinuityTheme.skyBlue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(ContinuityTheme.skyBlue.opacity(0.14)))
                Spacer()
                let phoneDnd = appState.systemSync.phoneDndByDevice[deviceId]?.enabled == true
                Text(phoneDnd || appState.systemSync.macDndEnabled ? "Focus Active" : "Mirrored • Idle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(ContinuityTheme.cardSurface)
                    .overlay(Capsule().strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))
            )
        }
    }
}

/// Phase 5 macOS Scannable Bento Overview Grid.
public struct ContinuityBentoOverviewGrid: View {
    @ObservedObject var appState: DroidLinkAppState
    let deviceId: String
    let onNavigate: (DashboardSection) -> Void
    let onOpenPairing: () -> Void

    public init(
        appState: DroidLinkAppState,
        deviceId: String,
        onNavigate: @escaping (DashboardSection) -> Void,
        onOpenPairing: @escaping () -> Void
    ) {
        self.appState = appState
        self.deviceId = deviceId
        self.onNavigate = onNavigate
        self.onOpenPairing = onOpenPairing
    }

    public var body: some View {
        VStack(spacing: 14) {
            // Row 1: Live Phone Feed / Webcam + Parallel Multi-Stream Transfer
            HStack(alignment: .top, spacing: 14) {
                liveWebcamBentoCard
                parallelTransferBentoCard
            }

            // Row 2: Multi-Mac / Device Profile Switcher + Device Health & Storage Gauge
            HStack(alignment: .top, spacing: 14) {
                profileSwitcherBentoCard
                deviceHealthBentoCard
            }

            // Row 3: Quick Action Bento Tiles
            HStack(spacing: 10) {
                quickActionTile(title: "Trackpad", subtitle: "Wireless cursor", symbol: "hand.point.up.left.fill", tint: ContinuityTheme.skyBlue) {
                    onNavigate(.mediaAndRemote)
                }
                quickActionTile(title: "Send File", subtitle: "6-stream SHA-256", symbol: "arrow.up.doc.fill", tint: ContinuityTheme.emerald) {
                    onNavigate(.files)
                }
                quickActionTile(title: "Quick Notes", subtitle: "Live scratchpad", symbol: "note.text", tint: ContinuityTheme.skyBlue) {
                    onNavigate(.quickNotes)
                }
                quickActionTile(title: "Find My Phone", subtitle: "Override silent", symbol: "bell.and.waves.left.and.right.fill", tint: ContinuityTheme.emerald) {
                    onNavigate(.mediaAndRemote)
                }
            }
        }
    }

    private var liveWebcamBentoCard: some View {
        ContinuityBentoCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Live Phone Feed / Webcam", systemImage: "video.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ContinuityTheme.skyBlue)
                    Spacer()
                    Text("CMIO 1080p")
                        .font(.caption2.monospaced())
                        .foregroundStyle(ContinuityTheme.emerald)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(ContinuityTheme.emerald.opacity(0.15)))
                }
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [ContinuityTheme.elevatedSurface, ContinuityTheme.skyBlue.opacity(0.14)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(height: 76)
                    .overlay(
                        VStack(spacing: 4) {
                            Image(systemName: "camera.metering.center.weighted")
                                .font(.title3)
                                .foregroundStyle(ContinuityTheme.skyBlue)
                            Text("DroidLink Virtual Camera • Hardware H.264")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    )
                HStack {
                    Text("Zero external drivers • Native CoreAudio HAL Mic")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Studio") { onNavigate(.mediaAndRemote) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }
        }
    }

    private var parallelTransferBentoCard: some View {
        let latest = appState.parallelChunkedTransfer.history.first
        let ratio: Double = {
            guard let record = latest, record.totalBytes > 0 else { return 0.0 }
            return min(1.0, max(0.0, Double(record.bytesTransferred) / Double(record.totalBytes)))
        }()
        return ContinuityBentoCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Parallel Multi-Stream Transfer", systemImage: "bolt.horizontal.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ContinuityTheme.skyBlue)
                    Spacer()
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.shield.fill")
                        Text("SHA-256")
                    }
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(ContinuityTheme.emerald)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(ContinuityTheme.emerald.opacity(0.16)))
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
                                .tint(lane % 2 == 0 ? ContinuityTheme.skyBlue : ContinuityTheme.emerald)
                        }
                    }
                }

                HStack {
                    Text(latest?.fileName ?? "6-stream resumable mTLS TCP engine ready")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Transfers") { onNavigate(.files) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }
        }
    }

    private var profileSwitcherBentoCard: some View {
        ContinuityBentoCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Multi-Mac & Device Profiles", systemImage: "desktopcomputer")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Pair") { onOpenPairing() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }

                HStack(spacing: 8) {
                    profilePill(
                        name: Host.current().localizedName ?? "This Mac",
                        subtitle: "Local Host · v3.0.0",
                        active: true
                    )
                    if let peerName = appState.activeContinuityPeerName {
                        profilePill(
                            name: peerName,
                            subtitle: appState.continuityConnected ? "Connected Peer" : "Last Paired Peer",
                            active: appState.continuityConnected
                        )
                    } else {
                        profilePill(
                            name: "No Paired Device",
                            subtitle: "Click Pair to connect",
                            active: false
                        )
                    }
                }

                if !appState.trustStore.pairedDevices.isEmpty {
                    Text("\(appState.trustStore.pairedDevices.count) pinned peer(s) in Keychain • Protocol v\(DroidLinkPorts.protocolVersion)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func profilePill(name: String, subtitle: String, active: Bool) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(active ? ContinuityTheme.emerald : Color.secondary.opacity(0.4))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(active ? ContinuityTheme.skyBlue.opacity(0.12) : ContinuityTheme.elevatedSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(active ? ContinuityTheme.skyBlue.opacity(0.5) : ContinuityTheme.hairlineBorder, lineWidth: 1)
        )
    }

    private var deviceHealthBentoCard: some View {
        let battery = appState.systemSync.phoneBatteryByDevice[deviceId]
        let storage = appState.systemSync.storageStatusByDevice[deviceId]
        let usedFraction = (storage != nil && (storage?.internalTotalBytes ?? 0) > 0)
            ? Double(storage?.internalUsedBytes ?? 0) / Double(storage?.internalTotalBytes ?? 1)
            : 0.44
        return ContinuityBentoCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Device Health & Storage", systemImage: "internaldrive.fill")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(battery?.levelPercent ?? 86)%")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle((battery?.levelPercent ?? 86) <= 15 ? ContinuityTheme.crimson : ContinuityTheme.emerald)
                }

                ProgressView(value: min(1.0, max(0.0, usedFraction)))
                    .tint(usedFraction > 0.85 ? ContinuityTheme.amber : ContinuityTheme.emerald)

                HStack {
                    Text(storage != nil
                         ? "\(ByteCountFormatter.string(fromByteCount: storage!.internalFreeBytes, countStyle: .file)) free"
                         : "Low-battery threshold < \(appState.systemSync.lowBatteryThresholdPercent)%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Details") { onNavigate(.storage) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }
        }
    }

    private func quickActionTile(
        title: String,
        subtitle: String,
        symbol: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(ContinuityTheme.cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
