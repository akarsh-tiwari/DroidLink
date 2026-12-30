import AppKit
import DroidLinkCore
import SwiftUI
import UniformTypeIdentifiers

enum LegacyDashboardSection: String, CaseIterable, Identifiable {
    case overview = "Continuity"
    case transfers = "AirDrop"
    case webcam = "Virtual Webcam"
    case notifications = "Notifications"
    case devices = "Devices & QR"
    case settings = "Settings"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview:      return "laptopcomputer.and.iphone"
        case .transfers:     return "wifi.circle"
        case .webcam:        return "video.fill"
        case .notifications: return "bell.badge"
        case .devices:       return "qrcode.viewfinder"
        case .settings:      return "slider.horizontal.3"
        }
    }
}

@MainActor
final class DashboardWindowController: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = DashboardWindowController()
    private var window: NSWindow?
    @Published var selectedSection: LegacyDashboardSection = .overview
    @Published var dropTargeted = false
    @Published var nodeDropTargetId: String?
    @Published var sharedTextDraft = ""
    @Published var replyDrafts: [String: String] = [:]
    @Published var smsReplyDrafts: [String: String] = [:]
    @Published var confirmResetAlert = false
    @Published var showWhatsNewSheet = false
    @Published var showSmsSheet = false
    @Published var showDialerSheet = false
    @Published var showQuickNotesSheet = false
    @Published var showWebCompanionSheet = false
    @Published var showFindMyPhoneSheet = false
    @Published var showMediaControlSheet = false
    @Published var showClipboardHistorySheet = false
    @Published var showMacroDeckSheet = false
    @Published var showDiagnosticsSheet = false

    func openSmsSheet() {
        show(selecting: .overview)
        showSmsSheet = true
    }

    func openDialerSheet() {
        show(selecting: .overview)
        showDialerSheet = true
    }

    func openQuickNotesSheet() {
        show(selecting: .overview)
        showQuickNotesSheet = true
    }

    func openWebCompanionSheet() {
        show(selecting: .overview)
        showWebCompanionSheet = true
    }

    func openFindMyPhoneSheet() {
        show(selecting: .overview)
        showFindMyPhoneSheet = true
    }

    func openMediaControlSheet() {
        show(selecting: .overview)
        showMediaControlSheet = true
    }

    func openClipboardHistorySheet() {
        show(selecting: .overview)
        showClipboardHistorySheet = true
    }

    func openMacroDeckSheet() {
        show(selecting: .overview)
        showMacroDeckSheet = true
    }

    func openDiagnosticsSheet() {
        show(selecting: .overview)
        showDiagnosticsSheet = true
    }

    func show(selecting section: LegacyDashboardSection? = nil) {
        if let section { selectedSection = section }
        if window == nil {
            let window = FilesWindow(
                contentRect: NSRect(x: 0, y: 0, width: 960, height: 650),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "DroidLink v\(AppState.appVersion) — Continuity"
            window.minSize = NSSize(width: 860, height: 560)
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: DashboardView(controller: self).environmentObject(AppState.shared)
            )
            window.setContentSize(NSSize(width: 960, height: 650))
            window.center()
            window.delegate = self
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    nonisolated static func loadDroppedURLs(_ providers: [NSItemProvider], onMain: @escaping @MainActor ([URL]) -> Void) -> Bool {
        let valid = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !valid.isEmpty else { return false }
        let group = DispatchGroup()
        let box = SendableURLList()
        for p in valid {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { box.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated {
                onMain(box.items)
            }
        }
        return true
    }
}

// MARK: - Classic Apple Continuity Dashboard View

struct DashboardView: View {
    @ObservedObject var controller: DashboardWindowController
    @EnvironmentObject private var state: AppState

    private let cobaltAccent = ContinuityTheme.skyBlue
    private let emeraldAccent = ContinuityTheme.emerald

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                List(LegacyDashboardSection.allCases, selection: $controller.selectedSection) { section in
                    Label(section.rawValue, systemImage: section.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .tag(section)
                }
                .listStyle(.sidebar)

                Divider().opacity(0.5)

                sidebarFooter
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 218, max: 245)
        } detail: {
            Group {
                switch controller.selectedSection {
                case .overview:      overviewPane
                case .transfers:     transfersPane
                case .webcam:        webcamPane
                case .notifications: notificationsPane
                case .devices:       devicesPane
                case .settings:      settingsPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(ContinuityVibrancyBackground(material: .underWindowBackground, blendingMode: .behindWindow))
        }
        .frame(minWidth: 860, minHeight: 560)
        .sheet(item: $state.pendingPairingPrompt) { prompt in
            pairingApprovalSheet(prompt)
        }
        .sheet(isPresented: $controller.showWhatsNewSheet) {
            WhatsNewModalView {
                WhatsNewVersionStore.markSeen()
                controller.showWhatsNewSheet = false
            }
        }
        .sheet(isPresented: $controller.showSmsSheet) {
            dashboardModalContainer(title: "SMS Inbox & Messages") {
                SmsAndCallView(
                    module: state.smsAndCallV2,
                    deviceId: state.activeContinuityDevice?.deviceId ?? state.trustedDevices.first?.deviceId ?? ""
                )
            }
        }
        .sheet(isPresented: $controller.showDialerSheet) {
            dashboardModalContainer(title: "Mac Dialer & Call History") {
                MacDialerAndCallHistoryView(
                    module: state.smsAndCallV2,
                    deviceId: state.activeContinuityDevice?.deviceId ?? state.trustedDevices.first?.deviceId ?? ""
                )
            }
        }
        .sheet(isPresented: $controller.showQuickNotesSheet) {
            dashboardModalContainer(title: "Shared Quick Notes") {
                SharedQuickNotesView(
                    module: state.quickNotes,
                    deviceId: state.activeContinuityDevice?.deviceId ?? state.trustedDevices.first?.deviceId ?? ""
                )
            }
        }
        .sheet(isPresented: $controller.showWebCompanionSheet) {
            dashboardModalContainer(title: "Web Companion & 10-Min Guest Drop") {
                WebCompanionShareView(server: state.webCompanion)
            }
        }
        .sheet(isPresented: $controller.showFindMyPhoneSheet) {
            dashboardModalContainer(title: "Find My Phone") {
                ScrollView {
                    FindMyPhoneControlView(
                        module: state.findMyPhone,
                        deviceId: state.activeContinuityDevice?.deviceId ?? state.trustedDevices.first?.deviceId ?? ""
                    )
                    .padding(20)
                }
            }
        }
        .sheet(isPresented: $controller.showMediaControlSheet) {
            dashboardModalContainer(title: "Android Media Control & Remote") {
                ScrollView {
                    MediaControlCardView(
                        module: state.mediaAndRemote,
                        deviceId: state.activeContinuityDevice?.deviceId ?? state.trustedDevices.first?.deviceId ?? ""
                    )
                    .padding(20)
                }
            }
        }
        .sheet(isPresented: $controller.showClipboardHistorySheet) {
            dashboardModalContainer(title: "Clipboard History & Pinned Snippets") {
                ClipboardHistoryAndSnippetsSheetView(module: state.clipboardV2)
            }
        }
        .sheet(isPresented: $controller.showMacroDeckSheet) {
            dashboardModalContainer(title: "Touch Macro Deck & Shortcuts Allowlist") {
                MacroDeckAllowlistSheetView(
                    executor: state.macroDeck,
                    deviceId: state.activeContinuityDevice?.deviceId ?? state.trustedDevices.first?.deviceId
                )
            }
        }
        .sheet(isPresented: $controller.showDiagnosticsSheet) {
            dashboardModalContainer(title: "Diagnostics, Permission Health & Offline Queue") {
                DiagnosticsAndOfflineQueueSheetView(
                    diagnostics: state.diagnosticsHealth,
                    offlineQueue: state.offlineQueue,
                    deviceId: state.activeContinuityDevice?.deviceId
                )
            }
        }
        .onAppear {
            state.githubUpdater.onAppForegrounded()
            if WhatsNewVersionStore.shouldShowOnLaunch() {
                controller.showWhatsNewSheet = true
            }
        }
        .alert("Reset All Trusted Devices?", isPresented: $controller.confirmResetAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Reset & Re-Pair", role: .destructive) {
                state.resetAndRePairAll()
            }
        } message: {
            Text("This removes all saved Android certificates, closes active sessions, and rotates your Mac’s QR & 6-digit pairing tokens cleanly.")
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle()
                    .fill(state.continuityConnected ? emeraldAccent : (state.continuityPhase == .disconnected ? Color.secondary.opacity(0.5) : cobaltAccent))
                    .frame(width: 7, height: 7)
                Text(state.continuityConnected ? (state.activeContinuityPeerName ?? "Connected") : state.continuityPhase.rawValue)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text("v\(AppState.appVersion)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if state.continuityConnected {
                Text("\(state.transportBadgeText)\(state.continuityLatencyMs.map { " · \($0) ms RTT" } ?? "")")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: 1. Continuity Overview Pane

    private var overviewPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("DroidLink Continuity")
                                .font(.system(size: 22, weight: .semibold))
                            Text("v\(AppState.appVersion)")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                        Text("Encrypted local Continuity across Wi-Fi, Hotspot, and USB.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        state.discovery.broadcastPresenceNow()
                        Task { await state.refresh() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                }

                MacUpdateAvailableBanner(updater: state.githubUpdater)

                heroDeviceCard

                if let call = state.activeCall {
                    activeCallBanner(call)
                }

                if state.findMyMac.isRinging {
                    findMyMacRingingBanner
                }

                // Incoming AirDrop Banner if any transfer awaits approval
                ForEach(state.transferJobs.filter(\.isAwaitingUserAcceptance)) { pendingJob in
                    incomingAirDropApprovalCard(pendingJob)
                }

                // Nearby Device Radar & Quick-Drop Targets
                airDropRadarSection

                // 4 Classic Continuity Action Cards + Instant Handoff
                let mirrorLive = state.isMirroring || state.zeroAdbMirror.isStreaming
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    continuityActionCard(
                        title: mirrorLive ? "Stop Screen Mirroring" : "Mirror Screen",
                        subtitle: state.zeroAdbMirror.isStreaming
                            ? "Zero-ADB mTLS live · \(Int(state.zeroAdbMirror.fps)) fps"
                            : (state.mirroringLine ?? "Zero-ADB hardware H.264 Android display with touch & keyboard"),
                        symbol: mirrorLive ? "stop.circle.fill" : "rectangle.on.rectangle",
                        accent: mirrorLive ? ContinuityTheme.crimson : cobaltAccent
                    ) {
                        if state.zeroAdbMirror.isStreaming {
                            state.zeroAdbMirror.stopMirrorSession()
                        } else if state.isMirroring {
                            state.stopMirroring()
                        } else {
                            state.mirror()
                        }
                    }

                    continuityActionCard(
                        title: "Send Files or Folder",
                        subtitle: "Stream photos, videos, or entire folders over TLS 1.3",
                        symbol: "arrow.up.doc",
                        accent: cobaltAccent
                    ) {
                        state.chooseAndSendFilesOrFolders()
                    }

                    continuityActionCard(
                        title: "Send Clipboard Now",
                        subtitle: state.clipboardSyncEnabled ? "Universal Clipboard active · click to push immediately" : "One-tap encrypted clipboard handoff",
                        symbol: "doc.on.clipboard",
                        accent: emeraldAccent
                    ) {
                        state.sendClipboardOneTap()
                    }

                    continuityActionCard(
                        title: "Send Latest Screenshot",
                        subtitle: "Instantly drops your most recent Mac screenshot to Android",
                        symbol: "photo.on.rectangle.angled",
                        accent: cobaltAccent
                    ) {
                        state.sendLatestScreenshotOneTap()
                    }
                }

                // Continuity Productivity, Communication & Web Companion Strip
                VStack(alignment: .leading, spacing: 10) {
                    Text("Continuity Tools & Web Companion")
                        .font(.system(size: 14, weight: .semibold))
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 155), spacing: 10)],
                        spacing: 10
                    ) {
                        Button {
                            controller.showSmsSheet = true
                        } label: {
                            Label("SMS Inbox", systemImage: "message.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Open SMS Inbox")

                        Button {
                            controller.showDialerSheet = true
                        } label: {
                            Label("Mac Dialer", systemImage: "phone.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Open Mac Dialer and Call History")

                        Button {
                            controller.showQuickNotesSheet = true
                        } label: {
                            Label("Quick Notes", systemImage: "note.text")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Open Shared Quick Notes")

                        Button {
                            controller.showWebCompanionSheet = true
                        } label: {
                            Label("Web & Guest Drop", systemImage: "globe")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Open Web Companion and 10-Minute Guest Drop")

                        Button {
                            state.showFiles()
                        } label: {
                            Label("Browse Phone Files (/sdcard)", systemImage: "folder.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(emeraldAccent)
                        .accessibilityLabel("Browse Android Phone Files")

                        Button {
                            controller.showFindMyPhoneSheet = true
                        } label: {
                            Label("Find My Phone", systemImage: "bell.and.waves.left.and.right.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Open Find My Phone")

                        Button {
                            controller.showMediaControlSheet = true
                        } label: {
                            Label("Media Control", systemImage: "play.circle.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Open Android Media Control")

                        Button {
                            controller.showClipboardHistorySheet = true
                        } label: {
                            Label("Clipboard & Snippets", systemImage: "doc.on.clipboard")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Open Clipboard History and Pinned Snippets")

                        Button {
                            controller.showMacroDeckSheet = true
                        } label: {
                            Label("Macro Deck", systemImage: "square.grid.3x3.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Open Touch Macro Deck Shortcuts Allowlist")

                        Button {
                            controller.showDiagnosticsSheet = true
                        } label: {
                            Label(
                                state.offlineQueue.pendingCount > 0
                                    ? "Diagnostics (\(state.offlineQueue.pendingCount) queued)"
                                    : "Diagnostics & Queue",
                                systemImage: "stethoscope"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Open Diagnostics, Health, and Offline Queue")

                        Button {
                            _ = state.continuityScanner.triggerDocumentScan(deviceId: state.activeContinuityDevice?.deviceId)
                            state.flashHandoffFeedback("Requested document scan on paired phone")
                        } label: {
                            Label("Scan Document", systemImage: "doc.viewfinder.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(cobaltAccent)
                        .accessibilityLabel("Scan Document on Phone")
                    }
                }
                .padding(14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )

                if !state.transferJobs.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Recent Transfer Activity")
                                .font(.system(size: 14, weight: .semibold))
                            Spacer()
                            Button("View All") { controller.selectedSection = .transfers }
                                .buttonStyle(.plain)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(cobaltAccent)
                        }
                        ForEach(state.transferJobs.prefix(3)) { job in
                            transferActivityCard(job)
                        }
                    }
                }
            }
            .padding(24)
        }
    }

    private var heroDeviceCard: some View {
        HStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .frame(width: 60, height: 60)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(state.continuityConnected ? emeraldAccent.opacity(0.45) : Color.primary.opacity(0.10), lineWidth: 0.75)
                    )
                Image(systemName: "smartphone")
                    .font(.system(size: 27, weight: .regular))
                    .foregroundStyle(state.continuityConnected ? emeraldAccent : .secondary)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(state.activeContinuityDevice?.name ?? state.currentPhone?.displayName ?? state.trustedDevices.first?.name ?? "No Android Connected")
                        .font(.system(size: 17, weight: .semibold))
                    statusCapsule
                }
                Text(state.statusText)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                if let latency = state.continuityLatencyMs, state.continuityConnected {
                    Text("Pinned ECDSA P-256 TLS · \(latency) ms RTT")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if let quality = state.quality {
                    Text(quality.summaryLine)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if let battery = state.battery {
                HStack(spacing: 12) {
                    LiveBatteryRingView(percent: battery.percent, isCharging: battery.charging)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(battery.percent)%")
                            .font(.system(size: 16, weight: .semibold).monospacedDigit())
                        Text(battery.charging ? "Charging" : (battery.full ? "Charged" : "Battery"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if state.continuityConnected {
                Button("Disconnect") { state.disconnectContinuity() }
                    .controlSize(.regular)
            } else {
                HStack(spacing: 8) {
                    if !state.trustedDevices.isEmpty {
                        Button("Reconnect") { state.connectOrTogglePrimaryDevice() }
                            .controlSize(.regular)
                    }
                    Button("Pair Device…") { state.showPairing() }
                        .buttonStyle(.borderedProminent)
                        .tint(cobaltAccent)
                }
            }
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
    }

    private var statusCapsule: some View {
        let connected = state.continuityConnected || state.currentPhone != nil
        return HStack(spacing: 5) {
            Circle()
                .fill(connected ? emeraldAccent : Color.secondary)
                .frame(width: 6, height: 6)
            Text(state.transportBadgeText)
                .font(.system(size: 11, weight: .semibold))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background((connected ? emeraldAccent : Color.secondary).opacity(0.12), in: Capsule())
        .foregroundStyle(connected ? emeraldAccent : .secondary)
    }

    // MARK: AirDrop Nearby Device Radar & Circular Quick-Drop Nodes

    private struct RadarNodeItem: Identifiable {
        let id: String
        let name: String
        let subtitle: String
        let transportRing: String
        let isConnected: Bool
        let isTrusted: Bool
        let discoveredPeer: DiscoveredDroidLinkPeer?
        let trustedDevice: TrustedAndroidDevice?
    }

    private var radarNodes: [RadarNodeItem] {
        var nodes: [RadarNodeItem] = []
        var seenIds = Set<String>()

        if state.continuityConnected, let active = state.activeContinuityDevice {
            seenIds.insert(active.deviceId)
            nodes.append(RadarNodeItem(
                id: active.deviceId,
                name: active.name,
                subtitle: active.model,
                transportRing: state.transportBadgeText,
                isConnected: true,
                isTrusted: true,
                discoveredPeer: nil,
                trustedDevice: active
            ))
        }

        for peer in state.discoveredPeers where !seenIds.contains(peer.deviceId) {
            seenIds.insert(peer.deviceId)
            let trusted = state.trustedDevices.first { $0.deviceId == peer.deviceId }
            nodes.append(RadarNodeItem(
                id: peer.deviceId,
                name: peer.name,
                subtitle: trusted != nil ? "Paired · Tap to Connect" : "Nearby · 1-Tap Pair",
                transportRing: peer.transportHint,
                isConnected: false,
                isTrusted: trusted != nil,
                discoveredPeer: peer,
                trustedDevice: trusted
            ))
        }

        for trusted in state.trustedDevices where !seenIds.contains(trusted.deviceId) {
            seenIds.insert(trusted.deviceId)
            nodes.append(RadarNodeItem(
                id: trusted.deviceId,
                name: trusted.name,
                subtitle: trusted.lastKnownIP.map { "Paired (\($0))" } ?? "Paired Device",
                transportRing: "Standby",
                isConnected: false,
                isTrusted: true,
                discoveredPeer: nil,
                trustedDevice: trusted
            ))
        }
        return nodes
    }

    private var airDropRadarSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("AirDrop Nearby Radar", systemImage: "dot.radiowaves.left.and.right")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("Click a device to send · Drag files or folders onto a node")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            ZStack {
                // Subtle classic Apple concentric radar hairlines
                ForEach([90.0, 165.0, 240.0], id: \.self) { diameter in
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                        .frame(width: diameter, height: diameter)
                }

                if radarNodes.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "wifi.circle")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("Searching nearby on Bonjour & UDP subnet…")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Button("Pair via QR Code…") { state.showPairing() }
                            .controlSize(.small)
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 26) {
                            ForEach(radarNodes) { node in
                                radarDeviceNodeView(node)
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 158)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        controller.dropTargeted ? cobaltAccent : Color.primary.opacity(0.10),
                        lineWidth: controller.dropTargeted ? 1.5 : 0.5
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $controller.dropTargeted) { providers in
                DashboardWindowController.loadDroppedURLs(providers) { urls in
                    AppState.shared.sendFilesViaContinuity(urls)
                }
            }
        }
    }

    private func radarDeviceNodeView(_ node: RadarNodeItem) -> some View {
        let isTargeted = controller.nodeDropTargetId == node.id
        let ringColor: Color = node.isConnected ? emeraldAccent : (node.isTrusted ? cobaltAccent : Color.secondary)

        return VStack(spacing: 7) {
            Menu {
                if node.isConnected {
                    Button("Send Files or Folder…") { state.chooseAndSendFilesOrFolders() }
                    Button("Send Latest Screenshot") { state.sendLatestScreenshotOneTap() }
                    Button("Send Mac Clipboard") { state.sendClipboardOneTap() }
                    Divider()
                    Button("Browse /sdcard…") { state.showFiles() }
                } else if let peer = node.discoveredPeer {
                    Button(node.isTrusted ? "Connect Now" : "1-Tap Pair with \(peer.name)") {
                        state.pairWithDiscoveredPeer(peer)
                    }
                } else if let trusted = node.trustedDevice, let ip = trusted.lastKnownIP {
                    Button("Probe & Reconnect (\(ip))") {
                        state.sessionManager.connectToPeer(host: ip, port: trusted.controlPort, initiatePairing: false, userInitiated: true)
                    }
                }
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(ringColor.opacity(isTargeted ? 0.95 : 0.45), lineWidth: isTargeted ? 2.5 : 1.5)
                        .frame(width: 68, height: 68)
                    Circle()
                        .fill(ringColor.opacity(isTargeted ? 0.22 : 0.10))
                        .frame(width: 58, height: 58)
                    Image(systemName: "smartphone")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(node.isConnected ? emeraldAccent : cobaltAccent)
                }
            }
            .menuStyle(.borderlessButton)
            .frame(width: 72, height: 70)

            Text(node.name)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: 120)

            Text(node.transportRing)
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(ringColor.opacity(0.13), in: Capsule())
                .foregroundStyle(ringColor)
        }
        .onDrop(of: [.fileURL], isTargeted: Binding(
            get: { controller.nodeDropTargetId == node.id },
            set: { controller.nodeDropTargetId = $0 ? node.id : nil }
        )) { providers in
            if !node.isConnected, let peer = node.discoveredPeer {
                state.pairWithDiscoveredPeer(peer)
            }
            return DashboardWindowController.loadDroppedURLs(providers) { urls in
                AppState.shared.sendFilesViaContinuity(urls)
            }
        }
    }

    // MARK: 2. AirDrop & Transfers Pane

    private var transfersPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("AirDrop Sharing").font(.system(size: 22, weight: .semibold))
                        Text("Stream multiple photos, videos, entire folders, links, and text snippets with SHA-256 verification.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Browse /sdcard…") { state.showFiles() }
                    Button("Send Files or Folder…") { state.chooseAndSendFilesOrFolders() }
                        .buttonStyle(.borderedProminent)
                        .tint(cobaltAccent)
                }

                ForEach(state.transferJobs.filter(\.isAwaitingUserAcceptance)) { pendingJob in
                    incomingAirDropApprovalCard(pendingJob)
                }

                airDropRadarSection

                // Instant Text / URL / Clipboard / Screenshot Strip
                HStack(spacing: 10) {
                    TextField("Paste a web URL or text note to hand off instantly to Android…", text: $controller.sharedTextDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { submitTextOrURLDraft() }

                    Button("Send") { submitTextOrURLDraft() }
                        .disabled(controller.sharedTextDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !state.continuityConnected)

                    Divider().frame(height: 18)

                    Button("Send Clipboard") { state.sendClipboardOneTap() }
                    Button("Latest Screenshot") { state.sendLatestScreenshotOneTap() }
                }
                .padding(12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )

                HStack {
                    Text("Transfer Activity")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Toggle("Auto-Accept from Trusted Devices", isOn: $state.autoAcceptTrustedTransfers)
                        .font(.system(size: 12))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                if state.transferJobs.isEmpty {
                    ContentUnavailableView(
                        "No Active Transfers",
                        systemImage: "wifi.circle",
                        description: Text("Drop files or folders onto your phone node above, or share from Finder.")
                    )
                    .frame(height: 150)
                } else {
                    VStack(spacing: 10) {
                        ForEach(state.transferJobs) { job in
                            transferActivityCard(job)
                        }
                    }
                }

                Divider().opacity(0.5)

                ParallelTransferHistoryView(
                    engine: state.parallelChunkedTransfer,
                    peerHost: state.continuityTransport == .usb ? "127.0.0.1" : state.continuityPeerHost
                )
            }
            .padding(24)
        }
    }

    // MARK: 2b. Virtual Webcam & BLE Chipkao-Transfer Pane

    private var webcamPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Webcam, Audio, Trackpad & Proximity")
                        .font(.system(size: 22, weight: .semibold))
                    Text("Native CoreMediaIO Webcam · CoreAudio Virtual Mic (no BlackHole) · ScreenCaptureKit Reverse Audio · Wireless Trackpad · BLE Auto-Lock.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }

                WirelessTrackpadStatusView(receiver: state.trackpadReceiver)

                ReverseAudioControlView(
                    streamer: state.reverseAudioStreamer,
                    targetPhoneIp: state.continuityPeerHost.isEmpty ? nil : state.continuityPeerHost,
                    peerDeviceId: state.activeContinuityDevice?.deviceId
                )

                VirtualAvBridgeView(
                    bridge: state.virtualAvBridge,
                    deviceId: state.activeContinuityDevice?.deviceId ?? ""
                )

                SidecarDisplayControlCard(
                    manager: state.sidecarDisplay,
                    deviceId: state.activeContinuityDevice?.deviceId
                )

                UniversalControlCard(manager: state.universalControl)

                ProximityAutoLockSettingsView(manager: state.proximityAutoLockManager)

                HStack(spacing: 12) {
                    Image(systemName: "wave.3.right.circle.fill")
                        .font(.title2)
                        .foregroundStyle(state.bleProximityEngine.isBleRunning ? emeraldAccent : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BLE Proximity “Chipkao-Transfer”")
                            .font(.headline)
                        Text(
                            state.bleProximityEngine.isBleRunning
                                ? "Scanning & advertising rotating encrypted BLE beacons · Trigger > -52 dBm for 1.5s"
                                : "Paused — enable Bluetooth proximity tap-to-send"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("Active", isOn: Binding(
                        get: { state.bleProximityEnabled },
                        set: { enabled in
                            state.bleProximityEnabled = enabled
                            if enabled { state.bleProximityEngine.start() } else { state.bleProximityEngine.stop() }
                        }
                    ))
                    .toggleStyle(.switch)
                }
                .padding(14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
            }
            .padding(24)
        }
    }

    private func submitTextOrURLDraft() {
        let trimmed = controller.sharedTextDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if Validation.safeWebURL(trimmed) != nil {
            state.sendURLToAndroid(trimmed)
            state.flashHandoffFeedback("Web link opened on Android")
        } else {
            state.sendTextToAndroid(trimmed)
            state.flashHandoffFeedback("Text copied to Android clipboard")
        }
        controller.sharedTextDraft = ""
    }

    private func incomingAirDropApprovalCard(_ job: ContinuityTransferJob) -> some View {
        HStack(spacing: 14) {
            AirDropThumbnailBadge(job: job, size: 48)

            VStack(alignment: .leading, spacing: 3) {
                Text("“\(job.peerName)” would like to share \(job.summaryTitle)")
                    .font(.system(size: 14, weight: .semibold))
                Text("\(job.fileNames.count) \(job.fileNames.count == 1 ? "item" : "items") · \(ByteCountFormatter.string(fromByteCount: job.totalBytes, countStyle: .file))")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Toggle("Auto-Accept from Trusted Devices", isOn: $state.autoAcceptTrustedTransfers)
                    .font(.system(size: 11.5))
                    .toggleStyle(.checkbox)
            }

            Spacer()

            Button("Decline") { state.declineInboundTransfer(job) }
            Button("Accept") { state.acceptInboundTransfer(job) }
                .buttonStyle(.borderedProminent)
                .tint(cobaltAccent)
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(cobaltAccent.opacity(0.40), lineWidth: 1)
        )
    }

    private func transferActivityCard(_ job: ContinuityTransferJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                AirDropThumbnailBadge(job: job, size: 38)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: job.direction == .outbound ? "arrow.up.right" : "arrow.down.left")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(cobaltAccent)
                        Text("\(job.direction.rawValue) · \(job.peerName)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Text(job.fileNames.joined(separator: ", "))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                if job.status == .transferring {
                    ZStack {
                        Circle().stroke(Color.primary.opacity(0.10), lineWidth: 2.5).frame(width: 26, height: 26)
                        Circle()
                            .trim(from: 0, to: job.fraction)
                            .stroke(cobaltAccent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 26, height: 26)
                    }
                }

                Text(ByteCountFormatter.string(fromByteCount: job.totalBytes, countStyle: .file))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            switch job.status {
            case .waitingApproval:
                HStack {
                    ProgressView().controlSize(.small)
                    Text(job.direction == .inbound ? "Awaiting your approval…" : "Connecting encrypted TLS stream…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if job.direction == .inbound {
                        Button("Decline") { state.declineInboundTransfer(job) }.controlSize(.small)
                        Button("Accept") { state.acceptInboundTransfer(job) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    } else {
                        Button("Cancel") { state.cancelTransferJob(job) }.controlSize(.small)
                    }
                }

            case .transferring:
                ProgressView(value: job.fraction)
                    .progressViewStyle(.linear)
                HStack {
                    Text("\(ByteCountFormatter.string(fromByteCount: job.transferredBytes, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: job.totalBytes, countStyle: .file))")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                    if !job.formattedSpeedAndETA.isEmpty {
                        Text("· \(job.formattedSpeedAndETA)")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(cobaltAccent)
                    }
                    Spacer()
                    Button("Cancel") { state.cancelTransferJob(job) }.controlSize(.small)
                }

            case .completed(let urls):
                HStack {
                    Label("SHA-256 Verified", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(emeraldAccent)
                    Spacer()
                    if !urls.isEmpty {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting(urls)
                        }
                        .controlSize(.small)
                    }
                }

            case .cancelled:
                HStack {
                    Text("Cancelled").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    if job.canRetry {
                        Button("Retry") { state.retryTransferJob(job) }.controlSize(.small)
                    }
                }

            case .failed(let reason):
                HStack {
                    Label(reason, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                    Spacer()
                    if job.canRetry {
                        Button("Retry") { state.retryTransferJob(job) }.controlSize(.small)
                    }
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
    }

    // MARK: 3. Notifications, Calls & SMS Feed

    private var notificationsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Notifications, Calls & Messages").font(.system(size: 22, weight: .semibold))
                        Text("Real-time Android alerts and inline replies over pinned TLS.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !state.mirroredNotifications.isEmpty {
                        Button("Clear Notifications") {
                            for n in state.mirroredNotifications {
                                state.dismissNotification(notifKey: n.notifKey)
                            }
                        }
                        .controlSize(.small)
                    }
                }

                if let call = state.activeCall {
                    activeCallBanner(call)
                }

                if !state.recentCalls.isEmpty {
                    Text("Call Activity").font(.system(size: 14, weight: .semibold))
                    ForEach(state.recentCalls.prefix(6)) { call in
                        HStack(spacing: 12) {
                            Image(systemName: call.state == .missed ? "phone.arrow.down.left" : "phone.fill")
                                .foregroundStyle(call.state == .missed ? .orange : emeraldAccent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(call.callerName?.isEmpty == false ? call.callerName! : call.phoneNumber)
                                    .font(.system(size: 13, weight: .semibold))
                                Text("\(call.state.rawValue.capitalized) · \(call.phoneNumber)")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                        )
                    }
                }

                if !state.recentSms.isEmpty {
                    Text("SMS Messages").font(.system(size: 14, weight: .semibold))
                    ForEach(state.recentSms) { sms in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(sms.senderName ?? sms.senderNumber, systemImage: "message.fill")
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text(sms.senderNumber).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                            }
                            Text(sms.body).font(.system(size: 13))
                            HStack {
                                TextField("Reply via SMS…", text: Binding(
                                    get: { controller.smsReplyDrafts[sms.id] ?? "" },
                                    set: { controller.smsReplyDrafts[sms.id] = $0 }
                                ))
                                .textFieldStyle(.roundedBorder)
                                Button("Send") {
                                    let text = controller.smsReplyDrafts[sms.id] ?? ""
                                    state.sendSmsReply(SmsReplyPayload(
                                        messageId: sms.messageId,
                                        recipientNumber: sms.senderNumber,
                                        body: text,
                                        notifKey: sms.notifKey
                                    ))
                                    controller.smsReplyDrafts[sms.id] = ""
                                }
                                .disabled((controller.smsReplyDrafts[sms.id] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }
                        .padding(14)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                        )
                    }
                }

                Text("Mirrored App Notifications").font(.system(size: 14, weight: .semibold))
                if state.mirroredNotifications.isEmpty {
                    ContentUnavailableView(
                        "No Active Notifications",
                        systemImage: "bell.slash",
                        description: Text("Incoming Android messages and alerts appear here in real time.")
                    )
                    .frame(height: 170)
                } else {
                    ForEach(state.mirroredNotifications) { item in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text(item.appName.uppercased())
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(cobaltAccent)
                                Spacer()
                                Button {
                                    state.dismissNotification(notifKey: item.notifKey)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            if !item.title.isEmpty {
                                Text(item.title).font(.system(size: 13.5, weight: .semibold))
                            }
                            Text(item.body).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.9))
                            if item.canReply {
                                HStack {
                                    TextField("Reply…", text: Binding(
                                        get: { controller.replyDrafts[item.notifKey] ?? "" },
                                        set: { controller.replyDrafts[item.notifKey] = $0 }
                                    ))
                                    .textFieldStyle(.roundedBorder)
                                    Button("Reply") {
                                        let text = controller.replyDrafts[item.notifKey] ?? ""
                                        state.replyToNotification(notifKey: item.notifKey, text: text)
                                        controller.replyDrafts[item.notifKey] = ""
                                    }
                                    .disabled((controller.replyDrafts[item.notifKey] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                                }
                            }
                        }
                        .padding(14)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                        )
                    }
                }
            }
            .padding(24)
        }
    }

    // MARK: 4. Devices, Zero-QR Nearby & Instant 280x280 QR Pane

    private var devicesPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Devices & Instant Pairing").font(.system(size: 22, weight: .semibold))
                        Text("1-tap Zero-QR nearby pairing or instant low-density QR lock with pinned X.509 certificates.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Wireless ADB Mirroring QR…") { state.showPairing() }
                }

                if let err = state.continuityStatusError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(err).font(.callout)
                        Spacer()
                        Button("Dismiss") { state.continuityStatusError = nil }.controlSize(.small)
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.orange.opacity(0.30), lineWidth: 0.5)
                    )
                }

                // Pure white 280x280 QR Card with 24pt quiet zone + 6-Digit Quick-Pair Info
                HStack(alignment: .center, spacing: 24) {
                    ZStack {
                        if let qrURI = state.droidLinkPairingURI,
                           let img = PairingQRCode.generateQRImage(from: qrURI, size: 280, correctionLevel: "L") {
                            Image(nsImage: img)
                                .interpolation(.none)
                                .antialiased(false)
                                .resizable()
                                .frame(width: 280, height: 280)
                        } else {
                            ProgressView().frame(width: 280, height: 280)
                        }
                    }
                    .padding(24)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
                    )
                    .shadow(color: Color.black.opacity(0.10), radius: 12, x: 0, y: 4)
                    .environment(\.colorScheme, .light)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Instant Camera QR or 6-Digit Code")
                            .font(.system(size: 16, weight: .semibold))
                        Text("Point DroidLink’s scanner at this card, or tap your Mac automatically in DroidLink on Android when on the same Wi-Fi or Hotspot.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 20) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Mac Address").font(.caption).foregroundStyle(.secondary)
                                Text("\(state.localMacLANIP.isEmpty ? "Detecting…" : state.localMacLANIP):\(String(state.continuityPort))")
                                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                                    .textSelection(.enabled)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("6-Digit Code").font(.caption).foregroundStyle(.secondary)
                                Text(state.droidLinkPairingPIN.isEmpty ? "------" : state.droidLinkPairingPIN)
                                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                                    .foregroundStyle(cobaltAccent)
                                    .textSelection(.enabled)
                            }
                        }

                        HStack(spacing: 10) {
                            Button("Rotate QR & Code") { state.refreshPairingQR() }
                                .controlSize(.small)
                            Button("Broadcast Nearby Beacon") { state.discovery.broadcastPresenceNow() }
                                .controlSize(.small)
                        }
                    }
                }
                .padding(18)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )

                // Zero-QR Nearby Discovered Devices
                Text("Nearby Android Devices (Bonjour & UDP Subnet)").font(.system(size: 14, weight: .semibold))
                if state.discoveredPeers.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Listening on _droidlink._tcp & UDP port 47923…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(state.discoveredPeers) { peer in
                        let isAlreadyTrusted = state.trustedDevices.contains { $0.deviceId == peer.deviceId }
                        HStack(spacing: 12) {
                            Image(systemName: "smartphone")
                                .font(.title2)
                                .foregroundStyle(cobaltAccent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(peer.name).font(.system(size: 13.5, weight: .semibold))
                                Text("\(peer.model) · \(peer.transportHint)\(peer.hostIP.map { " · \($0):\(peer.controlPort)" } ?? "")")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(isAlreadyTrusted ? "Connect" : "1-Tap Pair") {
                                state.pairWithDiscoveredPeer(peer)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(cobaltAccent)
                        }
                        .padding(13)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                        )
                    }
                }

                // Trusted Devices Store
                HStack {
                    Text("Trusted Paired Devices").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if !state.trustedDevices.isEmpty {
                        Button("Reset & Re-Pair All…", role: .destructive) {
                            controller.confirmResetAlert = true
                        }
                        .controlSize(.small)
                    }
                }

                if state.trustedDevices.isEmpty {
                    Text("No paired Android devices saved yet.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.trustedDevices) { dev in
                        let isOnline = state.activeContinuityDevice?.deviceId == dev.deviceId
                        HStack(spacing: 14) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.title2)
                                .foregroundStyle(isOnline ? emeraldAccent : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(dev.name) (\(dev.model))").font(.system(size: 13.5, weight: .semibold))
                                Text("Pinned SHA-256: \(dev.certFingerprint.prefix(24))…\(dev.lastKnownIP.map { " · \($0)" } ?? "")")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if isOnline {
                                Button("Disconnect") { state.disconnectContinuity() }
                            } else if let ip = dev.lastKnownIP {
                                Button("Reconnect") {
                                    state.sessionManager.connectToPeer(host: ip, port: dev.controlPort, initiatePairing: false, userInitiated: true)
                                }
                            }
                            Button("Forget", role: .destructive) {
                                state.revokeTrustedDevice(dev)
                            }
                        }
                        .padding(14)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                        )
                    }
                }
            }
            .padding(24)
        }
    }

    // MARK: 5. Settings Pane

    private var settingsPane: some View {
        Form {
            Section("AirDrop & Continuity") {
                Toggle("Automatically reconnect to trusted devices (mDNS + Cached IP + USB)", isOn: $state.autoReconnectEnabled)
                Toggle("Auto-Accept incoming files from trusted devices", isOn: $state.autoAcceptTrustedTransfers)
                Toggle("Auto-open shared web links in default browser", isOn: $state.autoOpenReceivedLinks)
                Toggle("Universal Clipboard (bidirectional text sync)", isOn: $state.clipboardSyncEnabled)
                Toggle("Include PNG screenshots & images in Universal Clipboard", isOn: $state.clipboardImageSyncEnabled)
                    .disabled(!state.clipboardSyncEnabled)
                Toggle("Mirror Android notifications on macOS", isOn: $state.notificationSyncEnabled)
                Toggle("Incoming Call & SMS banners on macOS", isOn: $state.callAndSmsAlertsEnabled)
                Toggle("Low battery warnings (≤ 15%)", isOn: $state.lowBatteryAlertsEnabled)
                Toggle("Receive nearby Android Quick Share transfers", isOn: $state.quickShareOn)
            }

            Section("Screen Mirroring (Zero-ADB Default · scrcpy Power-User)") {
                Picker("Quality Preset", selection: $state.preset) {
                    ForEach(QualityPreset.allCases) { p in
                        Text(p.title).tag(p)
                    }
                }
                Toggle("Pocket Mode (turn off phone screen while mirroring)", isOn: $state.pocketMode)
                Toggle("Forward Android audio to Mac", isOn: $state.audio)
                Toggle("Hardware HID keyboard mode", isOn: $state.realKeyboard)
                Toggle("Keep phone awake while charging", isOn: $state.stayAwake)
                Toggle("Mirror window always on top", isOn: $state.alwaysOnTop)
                Toggle("Show live FPS counter in menu bar", isOn: $state.showFPS)
            }

            Section("Native Virtual Microphone Driver (No BlackHole)") {
                VirtualMicDriverCardView(
                    manager: state.virtualMicDriverManager,
                    isStreamingAudio: state.virtualAvBridge.isAudioStreaming
                )
            }

            Section("BLE Proximity Auto-Lock & Auto-Unlock") {
                ProximityAutoLockSettingsView(manager: state.proximityAutoLockManager)
            }

            Section("Mac Remote Desktop & Headless Mac mini") {
                MacRemoteDesktopControlCard(
                    manager: state.macRemoteDesktop,
                    deviceId: state.activeContinuityDevice?.deviceId
                )
            }

            Section("Privacy Shield & Security") {
                PrivacyShieldSettingsSection(
                    shield: state.privacyShield,
                    sudoUnlockEnabled: $state.sudoUnlockEnabled,
                    activeDeviceId: state.activeContinuityDevice?.deviceId
                )
            }

            Section("Smart Eco Power") {
                EcoPowerSettingsSection(
                    ecoPower: state.ecoPower,
                    activeDeviceId: state.activeContinuityDevice?.deviceId
                )
            }

            Section("Pairing & Trust Reset") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset & Re-Pair")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Wipes saved device trust records, force-closes stale sockets, and rotates pairing tokens.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reset & Re-Pair…", role: .destructive) {
                        controller.confirmResetAlert = true
                    }
                }
            }

            Section("GitHub Updates") {
                MacGitHubUpdaterCard(updater: state.githubUpdater)
            }

            Section("System · DroidLink v\(AppState.appVersion)") {
                Toggle("Launch DroidLink at macOS Login", isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { state.setLaunchAtLogin($0) }
                ))
                Toggle("Switch off Wireless ADB when quitting DroidLink", isOn: $state.autoDisableWirelessOnQuit)
                Button("What's New in v\(AppState.appVersion)") {
                    controller.showWhatsNewSheet = true
                }
            }

            Section("License & Credits") {
                LicenseAndCreditsView()
            }
        }
        .formStyle(.grouped)
        .padding(12)
    }

    // MARK: Shared Components

    private var findMyMacRingingBanner: some View {
        HStack(spacing: 14) {
            Image(systemName: "bell.and.waves.left.and.right.fill")
                .font(.title2)
                .foregroundStyle(ContinuityTheme.crimson)
            VStack(alignment: .leading, spacing: 2) {
                Text("Find My Mac Alarm Active")
                    .font(.system(size: 14, weight: .semibold))
                Text(state.findMyMac.ringMessage)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Stop Alarm") {
                state.findMyMac.stopRinging(reason: "found_on_mac")
            }
            .buttonStyle(.borderedProminent)
            .tint(ContinuityTheme.crimson)
        }
        .padding(16)
        .background(ContinuityTheme.crimson.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ContinuityTheme.crimson.opacity(0.35), lineWidth: 0.75)
        )
    }

    private func activeCallBanner(_ call: CallEventPayload) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "phone.fill")
                .font(.title2)
                .foregroundStyle(emeraldAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text(call.state == .ringing ? "Incoming Call on Android" : "Active Call on Android")
                    .font(.system(size: 14, weight: .semibold))
                Text(call.callerName?.isEmpty == false ? "\(call.callerName!) · \(call.phoneNumber)" : call.phoneNumber)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if call.state == .ringing {
                if call.canReject {
                    Button("Decline") { state.performCallAction(callId: call.callId, action: .reject) }
                }
                if call.canAnswer {
                    Button("Answer on Phone") { state.performCallAction(callId: call.callId, action: .answer) }
                        .buttonStyle(.borderedProminent)
                        .tint(emeraldAccent)
                }
            }
        }
        .padding(16)
        .background(emeraldAccent.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(emeraldAccent.opacity(0.30), lineWidth: 0.5)
        )
    }

    private func continuityActionCard(title: String, subtitle: String, symbol: String, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(accent.opacity(0.11))
                        .frame(width: 38, height: 38)
                    Image(systemName: symbol)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(accent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.primary)
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
            }
            .padding(14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    private func pairingApprovalSheet(_ prompt: PendingPairingRequest) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.laptopcomputer")
                .font(.system(size: 38, weight: .regular))
                .foregroundStyle(cobaltAccent)
            Text("Pair with “\(prompt.deviceName)”?").font(.title2.weight(.semibold))
            Text("Confirm that your Android phone (\(prompt.model)) displays this 6-digit confirmation code:")
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Text(prompt.sasCode)
                .font(.system(size: 32, weight: .bold, design: .monospaced))
                .padding(.horizontal, 22)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
            HStack(spacing: 14) {
                Button("Decline", role: .cancel) {
                    state.respondToPairingPrompt(prompt, accept: false)
                }
                Button("Trust & Pair") {
                    state.respondToPairingPrompt(prompt, accept: true)
                }
                .buttonStyle(.borderedProminent)
                .tint(cobaltAccent)
            }
        }
        .padding(28)
        .frame(width: 420)
    }

    private func dashboardModalContainer<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("Done") {
                    controller.showSmsSheet = false
                    controller.showDialerSheet = false
                    controller.showQuickNotesSheet = false
                    controller.showWebCompanionSheet = false
                    controller.showFindMyPhoneSheet = false
                    controller.showMediaControlSheet = false
                    controller.showClipboardHistorySheet = false
                    controller.showMacroDeckSheet = false
                    controller.showDiagnosticsSheet = false
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 540)
    }
}

private struct ClipboardHistoryAndSnippetsSheetView: View {
    @ObservedObject var module: ClipboardHistoryModule
    @State private var newSnippetTitle: String = ""
    @State private var newSnippetText: String = ""

    var body: some View {
        HSplitView {
            ClipboardHistoryView(module: module)
                .frame(minWidth: 360)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Pinned Snippets", systemImage: "pin.fill")
                        .font(.headline)
                    Spacer()
                    Text("\(module.filteredPinnedSnippets.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    TextField("Title (optional)", text: $newSnippetTitle)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 140)
                    TextField("Snippet text to sync…", text: $newSnippetText)
                        .textFieldStyle(.roundedBorder)
                    Button("Pin") {
                        let trimmed = newSnippetText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        _ = module.pinSnippet(title: newSnippetTitle, text: trimmed)
                        newSnippetTitle = ""
                        newSnippetText = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.skyBlue)
                    .controlSize(.small)
                    .disabled(newSnippetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if module.filteredPinnedSnippets.isEmpty {
                    Text("Pin frequently used snippets (addresses, commands, responses) to sync them bidirectionally over mTLS.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                    Spacer()
                } else {
                    List(module.filteredPinnedSnippets, id: \.snippetId) { snippet in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(snippet.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(snippet.text)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Button("Copy") {
                                module.copyPinnedSnippet(snippet, alsoPushToPhone: true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button(role: .destructive) {
                                module.unpinSnippet(snippetId: snippet.snippetId)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("Delete snippet \(snippet.title)")
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .padding(14)
            .frame(minWidth: 340)
        }
    }
}

private struct MacroDeckAllowlistSheetView: View {
    @ObservedObject var executor: MacroDeckActionExecutor
    let deviceId: String?
    @State private var shortcutDraft: String = ""
    @State private var validationMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Allowlisted macOS Shortcuts")
                        .font(.headline)
                    Text("Only explicitly allowlisted Apple Shortcuts can be triggered remotely from Android Touch Macro Deck.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Sync Deck to Phone") {
                    Task { await executor.broadcastDeckState(toDeviceId: deviceId) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                TextField("Exact Apple Shortcut name (letters, digits, spaces, _ - .)", text: $shortcutDraft)
                    .textFieldStyle(.roundedBorder)
                Button("Allow Shortcut") {
                    let trimmed = shortcutDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if executor.allowShortcut(named: trimmed) {
                        shortcutDraft = ""
                        validationMessage = nil
                        Task { await executor.broadcastDeckState(toDeviceId: deviceId) }
                    } else {
                        validationMessage = "Invalid Shortcut name. Use 1–64 safe characters (no leading '-' or '..')."
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(ContinuityTheme.skyBlue)
                .disabled(shortcutDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let validationMessage {
                Text(validationMessage)
                    .font(.caption)
                    .foregroundStyle(ContinuityTheme.amber)
            }

            if let feedback = executor.lastFeedbackMessage {
                Text("Last Execution: \(feedback)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            List(executor.allowedShortcuts.sorted(), id: \.self) { name in
                HStack {
                    Label(name, systemImage: "command.square.fill")
                        .font(.subheadline)
                    Spacer()
                    Button("Remove", role: .destructive) {
                        executor.removeAllowedShortcut(named: name)
                        Task { await executor.broadcastDeckState(toDeviceId: deviceId) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(18)
    }
}

private struct DiagnosticsAndOfflineQueueSheetView: View {
    @ObservedObject var diagnostics: DiagnosticsAndHealthManager
    @ObservedObject var offlineQueue: OfflineQueueCoordinator
    let deviceId: String?
    @State private var exportStatus: String?
    @State private var flushStatus: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Live Telemetry Summary
                HStack(spacing: 12) {
                    ContinuityStatusPill(
                        title: "Transport: \(diagnostics.liveTransportMode)",
                        symbol: "network",
                        tint: ContinuityTheme.skyBlue
                    )
                    if let rtt = diagnostics.liveRttMs {
                        ContinuityStatusPill(
                            title: String(format: "%.0f ms RTT", rtt),
                            symbol: "gauge.with.dots.needle.33percent",
                            tint: ContinuityTheme.emerald
                        )
                    }
                    ContinuityStatusPill(
                        title: diagnostics.mtlsStatusLabel,
                        symbol: "lock.shield.fill",
                        tint: ContinuityTheme.emerald
                    )
                    Spacer()
                    Button("Refresh Health") {
                        _ = diagnostics.refreshPermissionHealth()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                // Permission Health Matrix
                VStack(alignment: .leading, spacing: 8) {
                    Text("macOS Permission & Extension Health")
                        .font(.headline)
                    ForEach(diagnostics.permissionItems) { item in
                        HStack(spacing: 10) {
                            Image(systemName: item.status == .granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(item.status == .granted ? ContinuityTheme.emerald : ContinuityTheme.amber)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if item.settingsDeepLink != nil && item.status != .granted {
                                Button("Open Settings") {
                                    diagnostics.openSystemSettings(for: item)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            } else {
                                Text(item.status.rawValue)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(item.status == .granted ? ContinuityTheme.emerald : ContinuityTheme.amber)
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ContinuityTheme.elevatedSurface))
                    }
                }

                // Offline Queue & Manual Flush
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Offline Sync Queue")
                                .font(.headline)
                            Text("\(offlineQueue.pendingCount) pending item(s) awaiting delivery · \(offlineQueue.lastStatusMessage)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(offlineQueue.isFlushing ? "Flushing…" : "Flush Queue") {
                            Task {
                                let delivered = await offlineQueue.flushQueue(forPeer: deviceId)
                                flushStatus = "Flushed \(delivered) queued item(s)."
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ContinuityTheme.skyBlue)
                        .controlSize(.small)
                        .disabled(offlineQueue.isFlushing || offlineQueue.pendingCount == 0)
                    }
                    if let flushStatus {
                        Text(flushStatus)
                            .font(.caption)
                            .foregroundStyle(ContinuityTheme.emerald)
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ContinuityTheme.elevatedSurface))

                // Privacy-Safe Redacted Diagnostic Bundle Export
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("1-Click Redacted Diagnostic Bundle")
                                .font(.headline)
                            Text("Exports local JSON with all IPs, tokens, and clipboards stripped. Zero cloud upload.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Export Local Bundle") {
                            do {
                                let url = try diagnostics.exportLocalDiagnosticBundle()
                                exportStatus = "Saved to \(url.path)"
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            } catch {
                                exportStatus = "Export failed: \(error.localizedDescription)"
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ContinuityTheme.emerald)
                        .controlSize(.small)
                    }
                    if let exportStatus {
                        Text(exportStatus)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ContinuityTheme.elevatedSurface))
            }
            .padding(20)
        }
        .onAppear {
            _ = diagnostics.refreshPermissionHealth()
        }
    }
}

private struct SidecarDisplayControlCard: View {
    @ObservedObject var manager: SidecarVirtualDisplayManager
    let deviceId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "ipad.landscape")
                    .font(.title2)
                    .foregroundStyle(manager.isActive ? ContinuityTheme.emerald : ContinuityTheme.skyBlue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sidecar Extended Second Display")
                        .font(.headline)
                    Text(manager.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(manager.isActive ? "Stop Display" : "Start Sidecar") {
                    if manager.isActive {
                        manager.stopSession(notifyPeer: true)
                    } else {
                        Task { _ = await manager.startSession(deviceId: deviceId) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(manager.isActive ? .red : ContinuityTheme.skyBlue)
            }
            HStack(spacing: 14) {
                Picker("Edge", selection: $manager.arrangementEdge) {
                    ForEach(DisplayArrangementEdge.allCases, id: \.self) { edge in
                        Text(edge.rawValue.capitalized).tag(edge)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 150)

                Picker("Refresh", selection: $manager.selectedFps) {
                    Text("60 Hz").tag(60)
                    Text("120 Hz").tag(120)
                }
                .pickerStyle(.segmented)
                .frame(width: 140)

                Spacer()
                Text(manager.screenRecordingGranted ? "Screen Recording Ready" : "Screen Recording Needed")
                    .font(.caption2)
                    .foregroundStyle(manager.screenRecordingGranted ? ContinuityTheme.emerald : ContinuityTheme.amber)
            }
            if let err = manager.statusError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
    }
}

private struct UniversalControlCard: View {
    @ObservedObject var manager: UniversalControlManager

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "cursorarrow.motionlines")
                    .font(.title2)
                    .foregroundStyle(manager.isEventTapActive ? ContinuityTheme.emerald : ContinuityTheme.skyBlue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Universal Control Edge Flow")
                        .font(.headline)
                    Text(manager.lastEventSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Enable", isOn: Binding(
                    get: { manager.isEnabled },
                    set: { manager.setEnabled($0, promptForPermission: $0) }
                ))
                .toggleStyle(.switch)
            }
            HStack(spacing: 14) {
                Picker("Screen Edge", selection: $manager.arrangedEdge) {
                    ForEach(DisplayArrangementEdge.allCases, id: \.self) { edge in
                        Text(edge.rawValue.capitalized).tag(edge)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)

                Spacer()
                Text(manager.accessibilityGranted ? "Accessibility Ready" : "Grant Accessibility")
                    .font(.caption2)
                    .foregroundStyle(manager.accessibilityGranted ? ContinuityTheme.emerald : ContinuityTheme.amber)
            }
            if let err = manager.statusError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
    }
}

private struct PrivacyShieldSettingsSection: View {
    @ObservedObject var shield: PrivacyShieldManager
    @Binding var sudoUnlockEnabled: Bool
    let activeDeviceId: String?

    var body: some View {
        Toggle("LAN-Only Strict Mode (block VPN, STUN/P2P & GitHub updater)", isOn: $shield.lanOnlyStrictMode)
        Toggle("Mirror Privacy Blackout (dim phone & blur Mac mirror)", isOn: Binding(
            get: { shield.mirrorPrivacyBlackoutActive },
            set: { shield.setMirrorPrivacyBlackout(enabled: $0, deviceId: activeDeviceId) }
        ))
        Toggle("Biometric sudo / SSH Phone Unlock (local Unix socket)", isOn: $sudoUnlockEnabled)
        HStack {
            Label(
                shield.auditChainValid ? "Audit Log Hash Chain Verified" : "Audit Log Chain Tamper Detected",
                systemImage: shield.auditChainValid ? "checkmark.shield.fill" : "exclamationmark.shield.fill"
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(shield.auditChainValid ? ContinuityTheme.emerald : .red)
            Spacer()
            Text("\(shield.auditEntries.count) events")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

private struct EcoPowerSettingsSection: View {
    @ObservedObject var ecoPower: EcoPowerCoordinator
    let activeDeviceId: String?

    var body: some View {
        Picker("Power Profile", selection: Binding(
            get: { ecoPower.selectedProfile },
            set: { ecoPower.selectProfile($0, syncToDeviceId: activeDeviceId) }
        )) {
            ForEach(EcoPowerProfile.allCases, id: \.self) { profile in
                Text(profile.rawValue).tag(profile)
            }
        }
        HStack {
            Text("State: \(ecoPower.currentState.rawValue)")
                .font(.caption.weight(.medium))
            Spacer()
            Text("Heartbeat \(ecoPower.currentPolicy.heartbeatIntervalMs) ms")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

private final class SendableURLList: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [URL] = []
    func append(_ u: URL) { lock.lock(); list.append(u); lock.unlock() }
    var items: [URL] { lock.lock(); defer { lock.unlock() }; return list }
}
