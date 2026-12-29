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
    private let bridgeState = DroidLinkAppState()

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
                rootView: CommandPaletteView(
                    appState: bridgeState,
                    onNavigate: { view in
                        switch view {
                        case .overview: DashboardWindowController.shared.show(selecting: .overview)
                        case .filesAndSync: DashboardWindowController.shared.show(selecting: .transfers)
                        case .mirrorAndAv: DashboardWindowController.shared.show(selecting: .webcam)
                        case .inputAndControl: DashboardWindowController.shared.show(selecting: .overview)
                        case .securityAndHealth: DashboardWindowController.shared.show(selecting: .settings)
                        }
                    },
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
    @EnvironmentObject private var state: AppState
    @State private var showWhatsNewSheet = false
    @State private var showCreditsSheet = false
    @State private var instantHotspotRequested = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            deviceStatusPill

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
                    instantHotspotRequested.toggle()
                    state.multiNetwork.refreshLocalInterfaces(publishToPeer: true)
                    state.handoffFeedbackMessage = instantHotspotRequested
                        ? "Instant Hotspot bridge requested on paired phone"
                        : "Instant Hotspot standby"
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "personalhotspot")
                            .foregroundStyle(instantHotspotRequested ? ContinuityTheme.emerald : ContinuityTheme.skyBlue)
                        Text(instantHotspotRequested ? "Hotspot Active" : "Instant Hotspot")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(instantHotspotRequested ? ContinuityTheme.emerald.opacity(0.14) : ContinuityTheme.elevatedSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(instantHotspotRequested ? ContinuityTheme.emerald.opacity(0.5) : ContinuityTheme.hairlineBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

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
                    if state.reverseAudioStreamer.isStreaming {
                        state.reverseAudioStreamer.stopStreaming()
                    } else {
                        let host = state.continuityPeerHost
                        let peerId = state.activeContinuityDevice?.id
                        Task {
                            await state.reverseAudioStreamer.startStreaming(
                                targetHost: host,
                                peerDeviceId: peerId
                            )
                        }
                    }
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
