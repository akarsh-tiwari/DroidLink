// Built with DroidLink by Vaibhav Tripathi.

import AppKit
import Combine
import DroidLinkCore
import SwiftUI
import UniformTypeIdentifiers

/// Native macOS `NSVisualEffectView` wrapper for authentic Apple Continuity vibrancy.
struct ContinuityVibrancyBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

@MainActor
final class MenuPopoverController: ObservableObject {
    static let shared = MenuPopoverController()
    @Published var dropTargeted = false
}

// MARK: - Floating Smart OTP Auto-Fill Banner (Non-Activating NSPanel)

/// Non-activating floating `NSPanel` shown automatically on incoming SMS OTP codes with
/// 1-click Copy, 1-click Paste (`Cmd+V`), and live 60-second auto-expire countdown.
@MainActor
final class FloatingOtpBannerController: ObservableObject {
    static let shared = FloatingOtpBannerController()

    private var panel: NSPanel?
    private var cancellable: AnyCancellable?

    private init() {}

    func observe(continuity: ContinuityV3Manager) {
        cancellable?.cancel()
        cancellable = continuity.$activeOtp
            .receive(on: DispatchQueue.main)
            .sink { [weak self] otp in
                guard let self else { return }
                if otp != nil {
                    self.showPanel(continuity: continuity)
                } else {
                    self.hidePanel()
                }
            }
    }

    func showPanel(continuity: ContinuityV3Manager) {
        if panel == nil {
            let newPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 372, height: 96),
                styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            newPanel.isFloatingPanel = true
            newPanel.level = .floating
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            newPanel.isOpaque = false
            newPanel.backgroundColor = .clear
            newPanel.hasShadow = true
            newPanel.hidesOnDeactivate = false
            newPanel.isMovableByWindowBackground = true
            newPanel.contentViewController = NSHostingController(
                rootView: FloatingOtpBannerView(continuity: continuity) { [weak self] in
                    self?.hidePanel()
                }
            )
            panel = newPanel
        }

        if let screen = NSScreen.main ?? NSScreen.screens.first, let panel {
            let visible = screen.visibleFrame
            let origin = NSPoint(
                x: visible.maxX - panel.frame.width - 18,
                y: visible.maxY - panel.frame.height - 18
            )
            panel.setFrameOrigin(origin)
            panel.orderFrontRegardless()
        }
    }

    func hidePanel() {
        panel?.orderOut(nil)
    }
}

private struct FloatingOtpBannerView: View {
    @ObservedObject var continuity: ContinuityV3Manager
    @ObservedObject private var themeSettings = ContinuityThemeSettings.shared
    let onDismiss: () -> Void

    var body: some View {
        if let otp = continuity.activeOtp {
            let total = max(1, ContinuityV3Manager.defaultOtpExpirySeconds)
            let progress = max(0.0, min(1.0, Double(continuity.otpSecondsRemaining) / Double(total)))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(ContinuityTheme.emerald.opacity(0.18))
                            .frame(width: 34, height: 34)
                        Image(systemName: "key.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(ContinuityTheme.emerald)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Smart OTP · \(otp.sender)")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Text("\(continuity.otpSecondsRemaining)s")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(ContinuityTheme.emerald)
                        }
                        Text(otp.code)
                            .font(.system(size: 20, weight: .bold, design: .monospaced))
                            .foregroundStyle(.primary)
                    }

                    Spacer()

                    Button("Copy") {
                        continuity.copyActiveOtpToPasteboard()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Paste") {
                        _ = continuity.pasteActiveOtp()
                        onDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.emerald)
                    .controlSize(.small)

                    Button {
                        continuity.clearActiveOtp()
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss OTP banner")
                }

                ProgressView(value: progress)
                    .tint(ContinuityTheme.emerald)
            }
            .padding(12)
            .frame(width: 372)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 15, style: .continuous).fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 15, style: .continuous).fill(ContinuityTheme.cardSurface.opacity(0.92))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(ContinuityTheme.emerald.opacity(0.5), lineWidth: 1)
            )
            .preferredColorScheme(themeSettings.appearanceMode.preferredColorScheme)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Smart OTP from \(otp.sender): \(otp.code), expires in \(continuity.otpSecondsRemaining) seconds")
        }
    }
}

// MARK: - Floating Command Palette Window Controller (Cmd+K)

@MainActor
final class AppCommandPaletteController: ObservableObject {
    static let shared = AppCommandPaletteController()

    private var panel: NSPanel?

    private init() {}

    func toggle() {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
            return
        }
        show()
    }

    func show() {
        if panel == nil {
            let newPanel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 580, height: 420),
                styleMask: [.titled, .fullSizeContentView, .closable],
                backing: .buffered,
                defer: false
            )
            newPanel.titleVisibility = .hidden
            newPanel.titlebarAppearsTransparent = true
            newPanel.isFloatingPanel = true
            newPanel.level = .floating
            newPanel.backgroundColor = .clear
            newPanel.isOpaque = false
            newPanel.center()
            newPanel.contentViewController = NSHostingController(
                rootView: AppStateCommandPaletteView(
                    state: AppState.shared,
                    onDismiss: { [weak self] in
                        self?.panel?.orderOut(nil)
                    }
                )
            )
            panel = newPanel
        }
        panel?.center()
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }
}

private struct AppStateCommandPaletteAction: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let category: String
    let run: @MainActor () -> Void
}

private enum ReverseAudioHostResolution {
    case ready(String)
    case disconnected
    case loopbackOnly
}

@MainActor
private func resolveReverseAudioHost(for state: AppState) -> ReverseAudioHostResolution {
    func nonLoopback(_ candidate: String?) -> String? {
        guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower == "127.0.0.1" || lower == "::1" || lower == "localhost" {
            return nil
        }
        return trimmed
    }

    let activeHost = state.continuityPeerHost.trimmingCharacters(in: .whitespacesAndNewlines)
    if let direct = nonLoopback(activeHost) {
        return .ready(direct)
    }
    if let cached = nonLoopback(state.activeContinuityDevice?.lastKnownIP) {
        return .ready(cached)
    }
    if let devId = state.activeContinuityDevice?.deviceId,
       let discovered = nonLoopback(state.discoveredPeers.first(where: { $0.deviceId == devId })?.hostIP) {
        return .ready(discovered)
    }
    if !state.continuityConnected && activeHost.isEmpty {
        return .disconnected
    }
    return activeHost.isEmpty ? .disconnected : .loopbackOnly
}

@MainActor
private func toggleReverseAudio(for state: AppState) {
    if state.reverseAudioStreamer.isStreaming {
        state.reverseAudioStreamer.stopStreaming()
        return
    }
    switch resolveReverseAudioHost(for: state) {
    case .ready(let host):
        let peerId = state.activeContinuityDevice?.deviceId
        Task {
            await state.reverseAudioStreamer.startStreaming(
                targetHost: host,
                peerDeviceId: peerId
            )
        }
    case .disconnected:
        state.flashHandoffFeedback("Connect to Android first")
    case .loopbackOnly:
        state.flashHandoffFeedback("Reverse Audio requires Wi-Fi or Hotspot IP (not USB loopback)")
    }
}

private struct AppStateCommandPaletteView: View {
    @ObservedObject var state: AppState
    let onDismiss: () -> Void

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var searchFocused: Bool

    private var allActions: [AppStateCommandPaletteAction] {
        let isMirrorActive = state.isMirroring || state.zeroAdbMirror.isStreaming
        let activeDeviceId = state.activeContinuityDevice?.deviceId ?? state.trustedDevices.first?.deviceId
        let isPhoneRinging = activeDeviceId.flatMap { state.findMyPhone.statusByDevice[$0]?.ringing } == true
        let isWebcamLive = state.virtualAvBridge.isStreaming || state.virtualAvBridge.isConnecting
        let isHotspotActive: Bool = {
            switch state.instantHotspot.connectionState {
            case .requestingPhone, .joiningWifi, .connected: return true
            case .idle, .failed: return false
            }
        }()

        return [
            AppStateCommandPaletteAction(
                id: "send_clipboard",
                title: "Send Clipboard to Android",
                subtitle: "Push current Mac clipboard over encrypted mTLS",
                symbol: "doc.on.clipboard",
                category: "Continuity"
            ) {
                state.sendClipboardOneTap()
            },
            AppStateCommandPaletteAction(
                id: "mirror_screen",
                title: isMirrorActive ? "Stop Screen Mirroring" : "Mirror Android Screen",
                subtitle: isMirrorActive ? "Stop active Android screen mirror session" : "Launch low-latency screen mirroring",
                symbol: isMirrorActive ? "stop.circle.fill" : "rectangle.on.rectangle",
                category: "Continuity"
            ) {
                if state.zeroAdbMirror.isStreaming {
                    state.zeroAdbMirror.stopMirrorSession()
                } else if state.isMirroring {
                    state.stopMirroring()
                } else {
                    state.mirror()
                }
            },
            AppStateCommandPaletteAction(
                id: "send_files",
                title: "Send Files or Folder…",
                subtitle: "Pick files or folders to stream via AirDrop / Parallel mTLS",
                symbol: "arrow.up.doc.fill",
                category: "AirDrop"
            ) {
                state.chooseAndSendFilesOrFolders()
            },
            AppStateCommandPaletteAction(
                id: "scan_document",
                title: "Scan Document on Phone",
                subtitle: "Trigger Android camera scanner and deliver PDF to Mac",
                symbol: "doc.viewfinder.fill",
                category: "Productivity"
            ) {
                _ = state.continuityScanner.triggerDocumentScan(deviceId: state.activeContinuityDevice?.deviceId)
                state.flashHandoffFeedback("Requested document scan on paired phone")
            },
            AppStateCommandPaletteAction(
                id: "instant_hotspot",
                title: isHotspotActive ? "Disconnect Instant Hotspot" : "Connect Instant Hotspot",
                subtitle: isHotspotActive ? "Disable phone hotspot bridge" : "Request 5GHz encrypted hotspot from paired Android",
                symbol: "personalhotspot",
                category: "Connectivity"
            ) {
                if isHotspotActive {
                    state.instantHotspot.disconnectHotspot(deviceId: state.activeContinuityDevice?.deviceId)
                } else {
                    state.instantHotspot.requestConnectToHotspot(
                        deviceId: state.activeContinuityDevice?.deviceId,
                        peerName: state.activeContinuityPeerName,
                        prefer5Ghz: true
                    )
                }
            },
            AppStateCommandPaletteAction(
                id: "mac_remote_desktop",
                title: "Mac Remote Desktop & Headless Settings",
                subtitle: "Configure virtual display, curtain mode, and remote desktop access",
                symbol: "desktopcomputer",
                category: "Remote"
            ) {
                DashboardWindowController.shared.show(selecting: .settings)
            },
            AppStateCommandPaletteAction(
                id: "sms_inbox",
                title: "Open SMS Inbox",
                subtitle: "Read threads, view MMS attachments, and reply via Android",
                symbol: "message.fill",
                category: "Communication"
            ) {
                DashboardWindowController.shared.openSmsSheet()
            },
            AppStateCommandPaletteAction(
                id: "mac_dialer",
                title: "Open Mac Dialer & Call History",
                subtitle: "Dial phone numbers and inspect synced call history",
                symbol: "phone.fill",
                category: "Communication"
            ) {
                DashboardWindowController.shared.openDialerSheet()
            },
            AppStateCommandPaletteAction(
                id: "quick_notes",
                title: "Open Shared Quick Notes",
                subtitle: "Instant Markdown notes synced locally over mTLS",
                symbol: "note.text",
                category: "Productivity"
            ) {
                DashboardWindowController.shared.openQuickNotesSheet()
            },
            AppStateCommandPaletteAction(
                id: "web_companion",
                title: "Open Web Companion & Guest Drop",
                subtitle: "Share QR, 6-digit Host PIN, or 10-minute 4-digit Guest Drop PIN",
                symbol: "globe",
                category: "Web"
            ) {
                DashboardWindowController.shared.openWebCompanionSheet()
            },
            AppStateCommandPaletteAction(
                id: "ring_my_phone",
                title: isPhoneRinging ? "Stop Ringing Phone" : "Ring My Phone",
                subtitle: isPhoneRinging ? "Silence Find My Phone alarm on Android" : "Trigger max-volume alarm + flashlight strobe on Android",
                symbol: "bell.and.waves.left.and.right.fill",
                category: "Control"
            ) {
                if isPhoneRinging {
                    state.findMyPhone.stopRinging(deviceId: activeDeviceId)
                } else {
                    state.findMyPhone.ringPhone(deviceId: activeDeviceId)
                    state.flashHandoffFeedback("Ringing paired Android phone")
                }
            },
            AppStateCommandPaletteAction(
                id: "browse_android_files",
                title: "Browse Android Files (/sdcard)",
                subtitle: "Open wireless storage browser for paired Android device",
                symbol: "folder.fill",
                category: "Files"
            ) {
                state.showFiles()
            },
            AppStateCommandPaletteAction(
                id: "lock_mac",
                title: "Lock Mac",
                subtitle: "Immediately lock this Mac screen",
                symbol: "lock.fill",
                category: "Security"
            ) {
                MacScreenLockExecutor.lockScreenNow()
            },
            AppStateCommandPaletteAction(
                id: "toggle_mirror_privacy_blackout",
                title: state.privacyShield.mirrorPrivacyBlackoutActive ? "Disable Mirror Privacy Blackout" : "Enable Mirror Privacy Blackout",
                subtitle: "Blur local mirror view and dim Android display for banking/passwords",
                symbol: "eye.slash.fill",
                category: "Security"
            ) {
                let next = !state.privacyShield.mirrorPrivacyBlackoutActive
                state.privacyShield.setMirrorPrivacyBlackout(
                    enabled: next,
                    blurLocally: true,
                    deviceId: activeDeviceId
                )
            },
            AppStateCommandPaletteAction(
                id: "toggle_virtual_webcam",
                title: isWebcamLive ? "Stop Virtual Webcam" : "Start Virtual Webcam",
                subtitle: isWebcamLive ? "Stop phone camera & microphone stream" : "Stream paired Android camera & mic to macOS",
                symbol: "video.fill",
                category: "AV"
            ) {
                if isWebcamLive {
                    state.virtualAvBridge.stopStream(deviceId: activeDeviceId)
                } else if let devId = activeDeviceId, !devId.isEmpty {
                    state.virtualAvBridge.startStream(deviceId: devId)
                } else {
                    state.flashHandoffFeedback("Connect to Android first")
                }
            },
            AppStateCommandPaletteAction(
                id: "toggle_reverse_audio",
                title: state.reverseAudioStreamer.isStreaming ? "Stop Reverse Audio" : "Start Reverse Audio",
                subtitle: state.reverseAudioStreamer.isStreaming ? "Stop Mac → Android Opus audio stream" : "Stream Mac system audio to Android over Wi-Fi/Hotspot",
                symbol: "headphones",
                category: "AV"
            ) {
                toggleReverseAudio(for: state)
            },
            AppStateCommandPaletteAction(
                id: "toggle_sidecar_display",
                title: state.sidecarDisplay.isActive ? "Stop Sidecar Display" : "Start Sidecar Display",
                subtitle: state.sidecarDisplay.isActive ? "Disconnect extended virtual Mac display" : "Extend Mac desktop onto paired Android screen",
                symbol: "ipad.landscape",
                category: "Display"
            ) {
                if state.sidecarDisplay.isActive {
                    state.sidecarDisplay.stopSession(notifyPeer: true)
                } else {
                    Task { _ = await state.sidecarDisplay.startSession(deviceId: activeDeviceId) }
                }
            },
            AppStateCommandPaletteAction(
                id: "toggle_universal_control",
                title: state.universalControl.isEnabled ? "Disable Universal Control" : "Enable Universal Control",
                subtitle: "Cross-edge Mac cursor & keyboard handoff to Android",
                symbol: "cursorarrow.motionlines",
                category: "Input"
            ) {
                let next = !state.universalControl.isEnabled
                state.universalControl.setEnabled(next, promptForPermission: next)
            },
            AppStateCommandPaletteAction(
                id: "open_diagnostics_security",
                title: "Open Diagnostics & Security",
                subtitle: "Inspect permission health, mTLS telemetry, offline queue, and export bundle",
                symbol: "stethoscope",
                category: "Diagnostics"
            ) {
                DashboardWindowController.shared.openDiagnosticsSheet()
            },
            AppStateCommandPaletteAction(
                id: "nav_overview",
                title: "Go to Continuity Overview",
                subtitle: "Dashboard overview, nearby radar, and quick actions",
                symbol: LegacyDashboardSection.overview.symbol,
                category: "Navigation"
            ) {
                DashboardWindowController.shared.show(selecting: .overview)
            },
            AppStateCommandPaletteAction(
                id: "nav_transfers",
                title: "Go to AirDrop & Transfers",
                subtitle: "File queue, drag-and-drop radar, and parallel chunked transfers",
                symbol: LegacyDashboardSection.transfers.symbol,
                category: "Navigation"
            ) {
                DashboardWindowController.shared.show(selecting: .transfers)
            },
            AppStateCommandPaletteAction(
                id: "nav_webcam",
                title: "Go to Virtual Webcam, Sidecar & Universal Control",
                subtitle: "CoreMediaIO camera, Reverse Audio, Sidecar display, edge cursor",
                symbol: LegacyDashboardSection.webcam.symbol,
                category: "Navigation"
            ) {
                DashboardWindowController.shared.show(selecting: .webcam)
            },
            AppStateCommandPaletteAction(
                id: "nav_notifications",
                title: "Go to Notifications & Calls",
                subtitle: "Mirrored notifications, calls, and inline replies",
                symbol: LegacyDashboardSection.notifications.symbol,
                category: "Navigation"
            ) {
                DashboardWindowController.shared.show(selecting: .notifications)
            },
            AppStateCommandPaletteAction(
                id: "nav_devices",
                title: "Go to Devices & QR Pairing",
                subtitle: "Instant QR code, 6-digit code, and trusted device pins",
                symbol: LegacyDashboardSection.devices.symbol,
                category: "Navigation"
            ) {
                DashboardWindowController.shared.show(selecting: .devices)
            },
            AppStateCommandPaletteAction(
                id: "nav_settings",
                title: "Go to Settings, Privacy Shield & Eco Power",
                subtitle: "LAN-Only Strict Mode, biometric sudo, Eco Power, GitHub Updates",
                symbol: LegacyDashboardSection.settings.symbol,
                category: "Navigation"
            ) {
                DashboardWindowController.shared.show(selecting: .settings)
            }
        ]
    }

    private var filteredActions: [AppStateCommandPaletteAction] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return allActions }
        return allActions.filter { action in
            action.title.lowercased().contains(trimmed)
                || action.subtitle.lowercased().contains(trimmed)
                || action.category.lowercased().contains(trimmed)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(ContinuityTheme.skyBlue)
                TextField("Search DroidLink actions & views…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($searchFocused)
                    .onSubmit { executeSelected() }
                Text("ESC")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(ContinuityTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 5))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)

            Divider().overlay(ContinuityTheme.hairlineBorder)

            ScrollView {
                LazyVStack(spacing: 4) {
                    if filteredActions.isEmpty {
                        Text("No matching DroidLink commands")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 28)
                    } else {
                        ForEach(Array(filteredActions.enumerated()), id: \.element.id) { index, action in
                            let isSelected = index == min(selectedIndex, max(0, filteredActions.count - 1))
                            Button {
                                action.run()
                                onDismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: action.symbol)
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(isSelected ? ContinuityTheme.emerald : ContinuityTheme.skyBlue)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(action.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Text(action.subtitle)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(action.category)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(ContinuityTheme.elevatedSurface, in: Capsule())
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(isSelected ? ContinuityTheme.skyBlue.opacity(0.14) : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(action.title), \(action.subtitle)")
                        }
                    }
                }
                .padding(8)
            }
        }
        .frame(width: 580, height: 420)
        .background(ContinuityTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1)
        )
        .onAppear {
            selectedIndex = 0
            searchFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onExitCommand {
            onDismiss()
        }
    }

    private func executeSelected() {
        let items = filteredActions
        guard !items.isEmpty else { return }
        let idx = min(max(0, selectedIndex), items.count - 1)
        items[idx].run()
        onDismiss()
    }
}

/// Native macOS Menu Bar + Continuity Ecosystem Application (`DroidLink` v3.1.0).
@main
struct DroidLinkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var state = AppState.shared
    @ObservedObject private var popover = MenuPopoverController.shared

    var body: some Scene {
        MenuBarExtra {
            MenuPopoverView(popover: popover)
                .environmentObject(state)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: state.menuBarSymbol)
                if let bat = state.battery, state.continuityConnected {
                    Text("\(bat.percent)%")
                        .monospacedDigit()
                } else if state.showFPS, state.isMirroring, let fps = state.fps {
                    Text("\(fps.fps)")
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        Task { @MainActor in
            AppState.shared.start()
            FloatingOtpBannerController.shared.observe(continuity: AppState.shared.continuityV3)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        Task { @MainActor in
            AppState.shared.cleanupForQuit()
        }
    }

    /// Supports dragging files or folders from Finder directly onto `DroidLink.app`!
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty {
            Task { @MainActor in
                AppState.shared.sendFilesViaContinuity(files)
                DashboardWindowController.shared.show(selecting: .transfers)
            }
        }
    }

    /// Native macOS Finder Services handler (`Finder → Right Click → Quick Actions / Services → Send to Android with DroidLink`).
    @objc func sendToAndroidService(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            Task { @MainActor in
                AppState.shared.sendFilesViaContinuity(urls)
            }
        } else if let str = pboard.string(forType: .string), !str.isEmpty {
            Task { @MainActor in
                if Validation.safeWebURL(str) != nil {
                    AppState.shared.sendURLToAndroid(str)
                } else {
                    AppState.shared.sendTextToAndroid(str)
                }
            }
        }
    }
}

// MARK: - Compact Apple Continuity Menu Bar Popover (v3.1.0 Obsidian-Slate / Alabaster)

struct MenuPopoverView: View {
    @ObservedObject var popover: MenuPopoverController
    @ObservedObject private var themeSettings = ContinuityThemeSettings.shared
    @ObservedObject private var instantHotspot = AppState.shared.instantHotspot
    @EnvironmentObject private var state: AppState
    @State private var showWhatsNewSheet = false
    @State private var showCreditsSheet = false

    private var isInstantHotspotActive: Bool {
        switch instantHotspot.connectionState {
        case .requestingPhone, .joiningWifi, .connected:
            return true
        case .idle, .failed:
            return false
        }
    }

    private var instantHotspotLabel: String {
        switch instantHotspot.connectionState {
        case .idle:
            return "Instant Hotspot"
        case .requestingPhone:
            return "Requesting…"
        case .joiningWifi:
            return "Joining Wi-Fi…"
        case .connected:
            return "Hotspot Active"
        case .failed:
            return "Retry Hotspot"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            deviceStatusPill

            MacUpdateAvailableBanner(updater: state.githubUpdater, compact: true)

            if let call = state.activeCall, call.state == .ringing {
                incomingCallCompactBanner(call)
            }

            if let otp = state.continuityV3.activeOtp {
                HStack(spacing: 8) {
                    Image(systemName: "key.fill")
                        .foregroundStyle(ContinuityTheme.emerald)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("2FA from \(otp.sender)")
                            .font(.caption.weight(.semibold))
                        Text("\(otp.code) · expires in \(state.continuityV3.otpSecondsRemaining)s")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Copy") {
                        state.continuityV3.copyActiveOtpToPasteboard()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Button("Paste") {
                        _ = state.continuityV3.pasteActiveOtp()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.emerald)
                    .controlSize(.mini)
                }
                .padding(9)
                .background(ContinuityTheme.emerald.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(ContinuityTheme.emerald.opacity(0.35), lineWidth: 1))
            }

            if let handoff = state.continuityV3.incomingHandoff {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.forward.app.fill")
                        .foregroundStyle(ContinuityTheme.skyBlue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Continue from \(handoff.sourceDeviceName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(handoff.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("Open") {
                        state.continuityV3.resumeIncomingHandoff()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.skyBlue)
                    .controlSize(.small)
                }
                .padding(8)
                .background(ContinuityTheme.skyBlue.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            if let activeJob = state.transferJobs.first(where: {
                $0.status == .waitingApproval || $0.status == .transferring
            }) {
                inlineTransferBanner(activeJob)
            }

            airDropQuickTarget

            // Instant Hotspot + Command Palette + Eco Power Strip
            HStack(spacing: 8) {
                Button {
                    if isInstantHotspotActive {
                        state.instantHotspot.disconnectHotspot(deviceId: state.activeContinuityDevice?.deviceId)
                    } else {
                        state.instantHotspot.requestConnectToHotspot(
                            deviceId: state.activeContinuityDevice?.deviceId,
                            peerName: state.activeContinuityPeerName,
                            prefer5Ghz: true
                        )
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "personalhotspot")
                            .foregroundStyle(isInstantHotspotActive ? ContinuityTheme.emerald : ContinuityTheme.skyBlue)
                        Text(instantHotspotLabel)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isInstantHotspotActive ? ContinuityTheme.emerald.opacity(0.14) : ContinuityTheme.elevatedSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(isInstantHotspotActive ? ContinuityTheme.emerald.opacity(0.5) : ContinuityTheme.hairlineBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(instantHotspotLabel)

                Button {
                    AppCommandPaletteController.shared.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                        Text("⌘K")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ContinuityTheme.elevatedSurface))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Open Command Palette (⌘K)")
            }

            // 4 AV & Continuity Quick Action Tiles
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                popoverActionTile(
                    title: (state.isMirroring || state.zeroAdbMirror.isStreaming) ? "Stop Mirror" : "Mirror Screen",
                    subtitle: state.privacyShield.mirrorPrivacyBlackoutActive
                        ? "Privacy Shield On"
                        : (state.zeroAdbMirror.isStreaming ? "\(Int(state.zeroAdbMirror.fps)) fps · mTLS" : "Zero-ADB mTLS"),
                    symbol: (state.isMirroring || state.zeroAdbMirror.isStreaming) ? "stop.circle.fill" : "rectangle.on.rectangle",
                    active: state.isMirroring || state.zeroAdbMirror.isStreaming
                ) {
                    if state.zeroAdbMirror.isStreaming {
                        state.zeroAdbMirror.stopMirrorSession()
                    } else if state.isMirroring {
                        state.stopMirroring()
                    } else {
                        state.mirror()
                    }
                }

                popoverActionTile(
                    title: state.reverseAudioStreamer.isStreaming ? "Stop Audio" : "Reverse Audio",
                    subtitle: state.reverseAudioStreamer.isStreaming ? "Opus Live" : "Mac → Phone",
                    symbol: "headphones",
                    active: state.reverseAudioStreamer.isStreaming
                ) {
                    toggleReverseAudio(for: state)
                }

                popoverActionTile(
                    title: "Sync Clipboard",
                    subtitle: state.privacyShield.clipboardExpireCountdownSeconds > 0
                        ? "Expires \(state.privacyShield.clipboardExpireCountdownSeconds)s"
                        : (state.clipboardSyncEnabled ? "60s Shield On" : "Push Once"),
                    symbol: "doc.on.clipboard",
                    active: state.clipboardSyncEnabled && state.continuityConnected
                ) {
                    state.sendClipboardOneTap()
                }

                popoverActionTile(
                    title: "Auto-Lock",
                    subtitle: state.proximityAutoLockManager.policy.autoLockEnabled ? "BLE Armed" : "Eco: \(state.ecoPower.selectedProfile.rawValue)",
                    symbol: "lock.shield.fill",
                    active: state.proximityAutoLockManager.policy.autoLockEnabled
                ) {
                    var policy = state.proximityAutoLockManager.policy
                    policy.autoLockEnabled.toggle()
                    state.proximityAutoLockManager.policy = policy
                }
            }

            // Offline Queue & Multi-Network Strip
            HStack(spacing: 6) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 11))
                    .foregroundStyle(ContinuityTheme.skyBlue)
                Text(state.multiNetwork.statusDetail)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if state.offlineQueue.pendingCount > 0 {
                    ContinuityStatusPill(
                        title: "\(state.offlineQueue.pendingCount) queued",
                        symbol: "tray.full.fill",
                        tint: ContinuityTheme.amber
                    )
                } else {
                    Text(state.ecoPower.selectedProfile.rawValue)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ContinuityTheme.emerald)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(ContinuityTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))

            if let feedback = state.handoffFeedbackMessage ?? state.busyMessage {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(ContinuityTheme.emerald)
                    Text(feedback)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 4)
            }

            Divider().overlay(ContinuityTheme.hairlineBorder)

            footerUtilityRow
        }
        .padding(14)
        .frame(width: 356)
        .background(
            ZStack {
                ContinuityVibrancyBackground(material: .popover, blendingMode: .behindWindow)
                ContinuityTheme.canvas.opacity(0.86)
            }
        )
        .preferredColorScheme(themeSettings.appearanceMode.preferredColorScheme)
        .onAppear {
            if WhatsNewVersionStore.shouldShowOnLaunch() {
                showWhatsNewSheet = true
            }
        }
        .sheet(isPresented: $showWhatsNewSheet) {
            WhatsNewModalView {
                WhatsNewVersionStore.markSeen()
                showWhatsNewSheet = false
            }
            .preferredColorScheme(themeSettings.appearanceMode.preferredColorScheme)
        }
        .sheet(isPresented: $showCreditsSheet) {
            VStack(spacing: 14) {
                LicenseAndCreditsView()
                HStack {
                    Spacer()
                    Button("Done") { showCreditsSheet = false }
                        .buttonStyle(.borderedProminent)
                        .tint(ContinuityTheme.skyBlue)
                }
            }
            .padding(20)
            .frame(width: 460)
            .preferredColorScheme(themeSettings.appearanceMode.preferredColorScheme)
        }
    }

    // MARK: Top Device Status Pill

    private var deviceStatusPill: some View {
        HStack(spacing: 11) {
            ZStack {
                Circle()
                    .fill(state.continuityConnected ? ContinuityTheme.emerald.opacity(0.16) : ContinuityTheme.elevatedSurface)
                    .frame(width: 38, height: 38)
                Circle()
                    .strokeBorder(state.continuityConnected ? ContinuityTheme.emerald.opacity(0.5) : ContinuityTheme.hairlineBorder, lineWidth: 1)
                    .frame(width: 38, height: 38)
                Image(systemName: "smartphone")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(state.continuityConnected ? ContinuityTheme.emerald : .secondary)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(state.activeContinuityDevice?.name ?? state.currentPhone?.displayName ?? state.trustedDevices.first?.name ?? "No Android Paired")
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    ContinuityStatusPill(
                        title: state.transportBadgeText,
                        tint: state.continuityConnected ? ContinuityTheme.emerald : ContinuityTheme.amber,
                        pulsed: state.continuityConnected
                    )

                    if let rtt = state.continuityLatencyMs, state.continuityConnected {
                        Text("\(rtt) ms")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 4)

            if let bat = state.battery {
                LiveBatteryRingView(percent: bat.percent, isCharging: bat.charging)
            }

            Toggle("", isOn: Binding(
                get: { state.continuityConnected },
                set: { wantConnected in
                    if wantConnected != state.continuityConnected {
                        state.connectOrTogglePrimaryDevice()
                    }
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .help(state.continuityConnected ? "Disconnect Continuity Session" : "Connect / Pair Android")
        }
        .padding(11)
        .background(ContinuityTheme.cardSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1)
        )
    }

    // MARK: AirDrop & .apk Quick-Drop Target

    private var airDropQuickTarget: some View {
        Button {
            if state.continuityConnected || state.currentPhone != nil {
                state.chooseAndSendFilesOrFolders()
            } else if let nearby = state.discoveredPeers.first {
                state.pairWithDiscoveredPeer(nearby)
            } else {
                state.showPairing()
            }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .strokeBorder(
                            popover.dropTargeted ? ContinuityTheme.skyBlue : (state.continuityConnected ? ContinuityTheme.skyBlue.opacity(0.45) : ContinuityTheme.hairlineBorder),
                            lineWidth: popover.dropTargeted ? 2 : 1
                        )
                        .frame(width: 42, height: 42)
                    Circle()
                        .fill(ContinuityTheme.skyBlue.opacity(popover.dropTargeted ? 0.22 : 0.10))
                        .frame(width: 34, height: 34)
                    Image(systemName: "arrow.up.doc.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ContinuityTheme.skyBlue)
                }

                VStack(alignment: .leading, spacing: 2) {
                    if let peer = state.activeContinuityDevice {
                        Text("Drop Files or .apk to \(peer.name)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("Click to browse or drop for 6-stream SHA-256")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    } else if let nearby = state.discoveredPeers.first {
                        Text("Nearby: \(nearby.name)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("Click for 1-Tap Zero-QR Pairing (\(nearby.transportHint))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(ContinuityTheme.skyBlue)
                    } else {
                        Text("AirDrop & .apk Quick-Drop")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(state.trustedDevices.isEmpty ? "Click to scan QR or pair nearby phone" : "Waiting for phone · Drop queues offline")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(10)
            .background(
                popover.dropTargeted ? ContinuityTheme.skyBlue.opacity(0.14) : ContinuityTheme.cardSurface,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        popover.dropTargeted ? ContinuityTheme.skyBlue : ContinuityTheme.hairlineBorder,
                        lineWidth: popover.dropTargeted ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .onDrop(of: [.fileURL], isTargeted: $popover.dropTargeted) { providers in
            DashboardWindowController.loadDroppedURLs(providers) { urls in
                AppState.shared.sendFilesViaContinuity(urls)
            }
        }
    }

    private func popoverActionTile(title: String, subtitle: String, symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                ZStack {
                    Circle()
                        .fill(active ? ContinuityTheme.emerald : ContinuityTheme.elevatedSurface)
                        .frame(width: 28, height: 28)
                    Image(systemName: symbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(active ? Color.black : ContinuityTheme.skyBlue)
                }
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
            .background(ContinuityTheme.cardSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(active ? ContinuityTheme.emerald.opacity(0.5) : ContinuityTheme.hairlineBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func incomingCallCompactBanner(_ call: CallEventPayload) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "phone.fill")
                .foregroundStyle(ContinuityTheme.emerald)
            VStack(alignment: .leading, spacing: 1) {
                Text(call.callerName ?? call.phoneNumber)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text("Incoming Call")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if call.canReject {
                Button("Decline") { state.performCallAction(callId: call.callId, action: .reject) }
                    .controlSize(.mini)
            }
            if call.canAnswer {
                Button("Answer") { state.performCallAction(callId: call.callId, action: .answer) }
                    .buttonStyle(.borderedProminent)
                    .tint(ContinuityTheme.emerald)
                    .controlSize(.mini)
            }
        }
        .padding(10)
        .background(ContinuityTheme.emerald.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(ContinuityTheme.emerald.opacity(0.35), lineWidth: 1)
        )
    }

    private func inlineTransferBanner(_ job: ContinuityTransferJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                AirDropThumbnailBadge(job: job, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(job.direction.rawValue): \(job.summaryTitle)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                    Text(job.formattedSpeedAndETA.isEmpty
                         ? ByteCountFormatter.string(fromByteCount: job.totalBytes, countStyle: .file)
                         : job.formattedSpeedAndETA)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if job.isAwaitingUserAcceptance {
                    Button("Decline") { state.declineInboundTransfer(job) }.controlSize(.mini)
                    Button("Accept") { state.acceptInboundTransfer(job) }
                        .buttonStyle(.borderedProminent)
                        .tint(ContinuityTheme.emerald)
                        .controlSize(.mini)
                } else {
                    Button("Cancel") { state.cancelTransferJob(job) }.controlSize(.mini)
                }
            }
            if job.status == .transferring {
                ProgressView(value: job.fraction)
                    .progressViewStyle(.linear)
                    .tint(ContinuityTheme.skyBlue)
            }
        }
        .padding(10)
        .background(ContinuityTheme.cardSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(ContinuityTheme.skyBlue.opacity(0.35), lineWidth: 1)
        )
    }

    private var footerUtilityRow: some View {
        HStack(spacing: 9) {
            Button("Dashboard") { state.showDashboard() }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(ContinuityTheme.skyBlue)

            Text("·").foregroundStyle(.quaternary)

            Button("Pair QR") { state.showPairing() }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            Text("·").foregroundStyle(.quaternary)

            Button("Credits") { showCreditsSheet = true }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            Spacer()

            Button {
                themeSettings.toggleObsidianAlabaster()
            } label: {
                Image(systemName: themeSettings.appearanceMode.sfSymbol)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Toggle Obsidian Dark / Alabaster Light")

            Text("v3.1.0")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(ContinuityTheme.elevatedSurface, in: Capsule())
                .foregroundStyle(.secondary)

            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }
}

/// Crisp circular Apple Continuity battery progress ring.
struct LiveBatteryRingView: View {
    let percent: Int
    let isCharging: Bool

    private var ringColor: Color {
        if percent <= 15 && !isCharging { return ContinuityTheme.crimson }
        if isCharging { return ContinuityTheme.emerald }
        return ContinuityTheme.skyBlue
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(ContinuityTheme.hairlineBorder, lineWidth: 2.5)
                .frame(width: 30, height: 30)
            Circle()
                .trim(from: 0, to: CGFloat(max(0, min(100, percent))) / 100.0)
                .stroke(ringColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 30, height: 30)
            HStack(spacing: 0.5) {
                Text("\(percent)")
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                if isCharging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 6.5))
                        .foregroundStyle(ringColor)
                }
            }
        }
        .help("Android Battery: \(percent)%\(isCharging ? " (Charging)" : "")")
    }
}
