import Foundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers

public enum DashboardSection: String, CaseIterable, Identifiable, Hashable {
    case overview = "Overview & Radar"
    case messages = "Messages (SMS)"
    case dialer = "Dialer & Call History"
    case notifications = "Notifications & Calls"
    case clipboard = "Clipboard & Snippets"
    case quickNotes = "Shared Quick Notes"
    case storage = "Storage & Battery"
    case files = "Files & Auto-Backup"
    case mediaAndRemote = "Media & Remote"
    case iphoneWebShare = "iPhone Web Share"
    case settings = "Settings"

    public var id: String { rawValue }

    public var sfSymbol: String {
        switch self {
        case .overview: return "dot.radiowaves.left.and.right"
        case .messages: return "message.fill"
        case .dialer: return "phone.fill"
        case .notifications: return "bell.badge.fill"
        case .clipboard: return "doc.on.clipboard.fill"
        case .quickNotes: return "note.text"
        case .storage: return "internaldrive.fill"
        case .files: return "folder.fill"
        case .mediaAndRemote: return "play.tv.fill"
        case .iphoneWebShare: return "qrcode"
        case .settings: return "gearshape.fill"
        }
    }
}

/// Classic Apple Continuity Main Dashboard Window for macOS 14+.
/// Uses native `.ultraThinMaterial`, subtle `0.5pt` hairline borders, refined SF Pro typography,
/// and neutral-slate + emerald/cobalt accents.
public struct DashboardWindowView: View {
    @ObservedObject private var appState: DroidLinkAppState
    @ObservedObject private var trustStore: DeviceTrustStore
    @ObservedObject private var reconnectEngine: AutoReconnectEngine
    @ObservedObject private var fileSync: FileAndFolderSyncModule
    @ObservedObject private var clipboard: ClipboardHistoryModule

    @State private var selectedSection: DashboardSection = .overview
    @State private var showPairingSheet: Bool = false
    @State private var showWhatsNewSheet: Bool = false
    @State private var isRadarDropTargeted: Bool = false

    private let emerald = ContinuityTheme.emerald
    private let cobalt = ContinuityTheme.skyBlue

    public init(appState: DroidLinkAppState, initialSection: DashboardSection = .overview) {
        self.appState = appState
        self.trustStore = appState.trustStore
        self.reconnectEngine = appState.reconnectEngine
        self.fileSync = appState.fileSync
        self.clipboard = appState.clipboard
        self._selectedSection = State(initialValue: initialSection)
    }

    public var body: some View {
        NavigationSplitView {
            List(DashboardSection.allCases, selection: $selectedSection) { section in
                Label(section.rawValue, systemImage: section.sfSymbol)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.vertical, 3)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 205, ideal: 220, max: 250)
            .safeAreaInset(edge: .bottom) {
                sidebarFooter
            }
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ContinuityTheme.canvas)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                if !trustStore.pairedDevices.isEmpty {
                    Picker("Active Phone", selection: Binding(
                        get: { appState.effectiveDeviceId ?? "" },
                        set: { appState.selectedDeviceId = $0 }
                    )) {
                        ForEach(trustStore.pairedDevices) { dev in
                            Text(dev.deviceName).tag(dev.deviceId)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: 200)
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                let pill = appState.transportPillText(for: appState.effectiveDeviceId)
                HStack(spacing: 5) {
                    Circle().fill(pill.isConnected ? emerald : Color.orange).frame(width: 7, height: 7)
                    Text(pill.label).font(.caption.weight(.medium))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill((pill.isConnected ? emerald : Color.orange).opacity(0.12)))

                Button {
                    showPairingSheet = true
                } label: {
                    Label("Pair Phone", systemImage: "qrcode.viewfinder")
                }
            }
        }
        .sheet(isPresented: $showPairingSheet) {
            VStack(spacing: 0) {
                QRPairingCardView(controller: appState.pairingController)
                Divider()
                HStack {
                    Spacer()
                    Button("Done") { showPairingSheet = false }
                        .keyboardShortcut(.cancelAction)
                        .padding(12)
                }
            }
            .frame(width: 420)
        }
        .sheet(isPresented: $showWhatsNewSheet) {
            WhatsNewModalView {
                WhatsNewVersionStore.markSeen()
                showWhatsNewSheet = false
            }
        }
        .onAppear {
            if WhatsNewVersionStore.shouldShowOnLaunch() {
                showWhatsNewSheet = true
            }
        }
        .frame(minWidth: 920, minHeight: 620)
    }

    // MARK: - Detail Router

    @ViewBuilder
    private var detailContent: some View {
        let deviceId = appState.effectiveDeviceId ?? ""

        switch selectedSection {
        case .overview:
            overviewAndRadarView(deviceId: deviceId)

        case .messages:
            if deviceId.isEmpty {
                emptyPairPrompt
            } else {
                SmsAndCallView(module: appState.smsAndCall, deviceId: deviceId)
            }

        case .dialer:
            if deviceId.isEmpty {
                emptyPairPrompt
            } else {
                MacDialerAndCallHistoryView(module: appState.smsAndCall, deviceId: deviceId)
            }

        case .notifications:
            VStack(spacing: 12) {
                if !deviceId.isEmpty {
                    IncomingCallBannerView(module: appState.smsAndCall, deviceId: deviceId)
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                }
                NotificationFeedView(module: appState.notifications)
            }

        case .clipboard:
            VStack(spacing: 0) {
                PinnedSnippetsAndFileClipboardView(module: appState.clipboard, deviceId: deviceId)
                ClipboardHistoryView(module: appState.clipboard)
            }

        case .quickNotes:
            SharedQuickNotesView(module: appState.quickNotes, deviceId: deviceId)

        case .storage:
            if deviceId.isEmpty {
                emptyPairPrompt
            } else {
                StorageAndBatteryDashboardView(module: appState.systemSync, deviceId: deviceId)
            }

        case .files:
            if deviceId.isEmpty {
                emptyPairPrompt
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        FileTransferAndBackupView(module: appState.fileSync, deviceId: deviceId)
                        ParallelTransferHistoryView(
                            engine: appState.parallelChunkedTransfer,
                            peerHost: appState.effectiveDevice?.lastKnownIp ?? ""
                        )
                    }
                    .padding(18)
                }
            }

        case .mediaAndRemote:
            ScrollView {
                VStack(spacing: 14) {
                    if !deviceId.isEmpty {
                        MediaControlCardView(module: appState.mediaAndRemote, deviceId: deviceId)
                        ScrcpyControlView(
                            controller: appState.scrcpy,
                            defaultWifiIp: appState.effectiveDevice?.lastKnownIp ?? ""
                        )
                        FindMyPhoneControlView(module: appState.findMyPhone, deviceId: deviceId)
                        VirtualAvBridgeView(bridge: appState.avBridge, deviceId: deviceId)
                    } else {
                        emptyPairPrompt
                    }
                }
                .padding(18)
            }

        case .iphoneWebShare:
            WebCompanionShareView(server: appState.webCompanion)

        case .settings:
            settingsView
        }
    }

    // MARK: - Overview & AirDrop Radar

    @ViewBuilder
    private func overviewAndRadarView(deviceId: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !deviceId.isEmpty {
                    IncomingCallBannerView(module: appState.smsAndCall, deviceId: deviceId)
                }

                // Phase 5: Floating Continuity Pill Banners (BLE Proximity, Screenshot Auto-Push, Focus/DND)
                ContinuityFloatingBannersBar(appState: appState, deviceId: deviceId)

                // Phase 5: Scannable Continuity Bento Overview Grid
                ContinuityBentoOverviewGrid(
                    appState: appState,
                    deviceId: deviceId,
                    onNavigate: { section in selectedSection = section },
                    onOpenPairing: { showPairingSheet = true }
                )

                airDropRadarCard(deviceId: deviceId)

                // Continuity Status Row (Battery + DND + Quick Actions)
                if !deviceId.isEmpty {
                    continuityQuickStatusRow(deviceId: deviceId)
                } else {
                    emptyPairPrompt
                }
            }
            .padding(20)
        }
    }

    @ViewBuilder
    private func airDropRadarCard(deviceId: String) -> some View {
        let radarBorderColor: Color = isRadarDropTargeted ? ContinuityTheme.skyBlue : ContinuityTheme.hairlineBorder
        let radarBorderWidth: CGFloat = isRadarDropTargeted ? 1.5 : 1.0
        let radarShape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        ZStack {
            radarShape
                .fill(.ultraThinMaterial)
                .background(
                    radarShape
                        .fill(ContinuityTheme.cardSurface.opacity(0.75))
                )
                .overlay(
                    radarShape
                        .stroke(radarBorderColor, lineWidth: radarBorderWidth)
                )

            VStack(spacing: 16) {
                radarCanvasView
                Text(isRadarDropTargeted
                     ? "Drop files here to send immediately via AirDrop"
                     : "Drag & drop files or folders anywhere onto the radar to transfer to your active Android phone.")
                    .font(.subheadline)
                    .foregroundStyle(isRadarDropTargeted ? cobalt : Color.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(20)
        }
        .onDrop(of: [.fileURL], isTargeted: $isRadarDropTargeted) { providers in
            guard !deviceId.isEmpty else { return false }
            for provider in providers where provider.canLoadObject(ofClass: URL.self) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        appState.fileSync.sendFiles([url], toDeviceId: deviceId)
                    }
                }
            }
            return true
        }
    }

    private var radarCanvasView: some View {
        let paired = trustStore.pairedDevices
        let diameters: [CGFloat] = [190.0, 130.0, 74.0]
        return ZStack {
            ForEach(diameters, id: \.self) { diameter in
                Circle()
                    .stroke(Color.primary.opacity(0.07), lineWidth: 0.75)
                    .frame(width: diameter, height: diameter)
            }

            // Center Mac Node
            VStack(spacing: 4) {
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(cobalt)
                Text(Host.current().localizedName ?? "This Mac")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            // Paired Android Device Nodes around radar
            ForEach(Array(paired.enumerated()), id: \.element.id) { idx, dev in
                radarDeviceNode(idx: idx, totalCount: paired.count, dev: dev)
            }
        }
        .frame(height: 220)
    }

    private func radarDeviceNode(idx: Int, totalCount: Int, dev: PairedDeviceRecord) -> some View {
        let angle: Double = Double(idx) * (2.0 * .pi / Double(max(1, totalCount))) - (.pi / 4.0)
        let radius: CGFloat = 86.0
        let xOffset: CGFloat = CGFloat(cos(angle)) * radius
        let yOffset: CGFloat = CGFloat(sin(angle)) * radius
        let pill = appState.transportPillText(for: dev.deviceId)
        let fillColor: Color = pill.isConnected ? emerald.opacity(0.16) : Color.secondary.opacity(0.12)
        let strokeColor: Color = pill.isConnected ? emerald : Color.secondary.opacity(0.3)

        return VStack(spacing: 4) {
            ZStack {
                Circle()
                    .fill(fillColor)
                    .frame(width: 44, height: 44)
                    .overlay(Circle().stroke(strokeColor, lineWidth: 1))
                Image(systemName: "iphone")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(pill.isConnected ? emerald : Color.secondary)
            }
            Text(dev.deviceName)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .offset(x: xOffset, y: yOffset)
        .onTapGesture {
            appState.selectedDeviceId = dev.deviceId
        }
    }

    private func continuityQuickStatusRow(deviceId: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            SystemStatusMenuView(module: appState.systemSync, deviceId: deviceId)
                .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 10) {
                Text("Quick Continuity")
                    .font(.headline)
                HStack(spacing: 8) {
                    Button("Sync Notifications") {
                        appState.notifications.requestSync(fromDeviceId: deviceId)
                    }
                    .buttonStyle(.bordered)
                    Button("Backup Photos") {
                        appState.fileSync.triggerPhotoBackupNow(deviceId: deviceId)
                    }
                    .buttonStyle(.bordered)
                    Button("iPhone Web QR") {
                        selectedSection = .iphoneWebShare
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(cobalt)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        }
    }

    // MARK: - Settings & "Reset & Re-Pair"

    private var settingsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Paired Devices & Trust Store")
                    .font(.title3.bold())

                if trustStore.pairedDevices.isEmpty {
                    Text("No Android devices paired yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(trustStore.pairedDevices) { dev in
                        HStack(spacing: 12) {
                            Image(systemName: "iphone")
                                .font(.title2)
                                .foregroundStyle(cobalt)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(dev.deviceName).font(.headline)
                                Text("\(dev.deviceModel) • IP: \(dev.lastKnownIp ?? "mDNS/USB") • Pin: \(dev.certFingerprint.prefix(12))…")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Reset & Re-Pair") {
                                trustStore.unpair(deviceId: dev.deviceId)
                                showPairingSheet = true
                            }
                            .buttonStyle(.bordered)

                            Button("Remove", role: .destructive) {
                                trustStore.unpair(deviceId: dev.deviceId)
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(12)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 14) {
                    Text("Transfer & Continuity Preferences")
                        .font(.headline)
                    Toggle("Auto-Accept Files from Trusted Paired Devices", isOn: $fileSync.autoAcceptTrustedDevices)
                    Toggle("Auto-Sync Clipboard Bidirectionally", isOn: $clipboard.autoSyncEnabled)
                    Text("Photo Backup Folder: ~/Pictures/DroidLink Backup")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    AppNotificationFilterSettingsView(
                        module: appState.notifications,
                        deviceId: appState.effectiveDeviceId ?? ""
                    )

                    Phase3AutomationSettingsView(
                        systemSync: appState.systemSync,
                        screenshots: appState.screenshotAutoPush,
                        scheduledBackup: appState.scheduledBackup,
                        deviceId: appState.effectiveDeviceId ?? ""
                    )

                    HStack {
                        Button("What's New in v3.0.0") {
                            showWhatsNewSheet = true
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                    }
                    .padding(.top, 4)

                    LicenseAndCreditsView()
                        .padding(.top, 6)

                    Text("DroidLink v3.0.0 • Protocol v\(DroidLinkPorts.protocolVersion) • Mutual TLS 1.3")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(22)
        }
    }

    private var emptyPairPrompt: some View {
        VStack(spacing: 12) {
            Image(systemName: "qrcode")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(cobalt)
            Text("Pair Your Android Phone")
                .font(.title3.weight(.semibold))
            Text("Scan the compact QR code from DroidLink on Android for sub-second mutual-TLS pairing.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            Button("Show Pairing QR") {
                showPairingSheet = true
            }
            .buttonStyle(.borderedProminent)
            .tint(cobalt)
        }
        .frame(maxWidth: .infinity)
        .padding(32)
    }

    private var sidebarFooter: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("DroidLink 3.0")
                    .font(.caption.weight(.semibold))
                Text("\(trustStore.pairedDevices.count) paired device(s)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                showPairingSheet = true
            } label: {
                Image(systemName: "plus.circle.fill")
                    .foregroundStyle(cobalt)
            }
            .buttonStyle(.plain)
            .help("Pair another Android device")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(Divider(), alignment: .top)
    }
}
