import AppKit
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

/// Native macOS Menu Bar + Continuity Ecosystem Application (`DroidLink` v3.0.0).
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
        AppState.shared.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.cleanupForQuit()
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

// MARK: - Classic Apple Continuity Menu Bar Popover

struct MenuPopoverView: View {
    @ObservedObject var popover: MenuPopoverController
    @EnvironmentObject private var state: AppState
    @State private var showWhatsNewSheet = false
    @State private var showCreditsSheet = false

    private let cobaltAccent = Color(red: 0.15, green: 0.39, blue: 0.92)
    private let emeraldAccent = Color(red: 0.06, green: 0.72, blue: 0.50)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            deviceStatusPill

            if let call = state.activeCall, call.state == .ringing {
                incomingCallCompactBanner(call)
            }

            if let otp = state.continuityV3.activeOtp {
                HStack(spacing: 8) {
                    Image(systemName: "key.fill")
                        .foregroundStyle(emeraldAccent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("2FA from \(otp.sender)")
                            .font(.caption.weight(.semibold))
                        Text("\(otp.code) • expires in \(state.continuityV3.otpSecondsRemaining)s")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Copy") {
                        state.continuityV3.copyActiveOtpToPasteboard()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(8)
                .background(emeraldAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            if let handoff = state.continuityV3.incomingHandoff {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.forward.app.fill")
                        .foregroundStyle(cobaltAccent)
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
                    .controlSize(.small)
                }
                .padding(8)
                .background(cobaltAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            if state.continuityV3.focusTimer.phase != "idle" {
                let rem = state.continuityV3.focusTimer.remainingSeconds
                HStack(spacing: 8) {
                    Image(systemName: "timer")
                        .foregroundStyle(cobaltAccent)
                    Text("\(state.continuityV3.focusTimer.label) • \(String(format: "%02d:%02d", rem / 60, rem % 60))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                    Spacer()
                    Button(state.continuityV3.focusTimer.isRunning ? "Pause" : "Resume") {
                        state.continuityV3.toggleFocusPause()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Button("Reset") {
                        state.continuityV3.resetFocusTimer()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }

            if let activeJob = state.transferJobs.first(where: {
                $0.status == .waitingApproval || $0.status == .transferring
            }) {
                inlineTransferBanner(activeJob)
            }

            airDropQuickTarget

            // 4 Clean Continuity Action Tiles
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                popoverActionTile(
                    title: (state.isMirroring || state.zeroAdbMirror.isStreaming) ? "Stop Mirror" : "Mirror Screen",
                    subtitle: state.zeroAdbMirror.isStreaming
                        ? "\(Int(state.zeroAdbMirror.fps)) fps • mTLS"
                        : (state.isMirroring ? (state.fps.map { "\($0.fps) fps" } ?? "Active") : "Zero-ADB mTLS"),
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
                    title: "Send Files",
                    subtitle: "Files & Folders",
                    symbol: "arrow.up.doc",
                    active: false
                ) {
                    state.chooseAndSendFilesOrFolders()
                }

                popoverActionTile(
                    title: "Sync Clipboard",
                    subtitle: state.clipboardSyncEnabled ? "Auto-Sync On" : "Push Once",
                    symbol: "doc.on.clipboard",
                    active: state.clipboardSyncEnabled && state.continuityConnected
                ) {
                    state.sendClipboardOneTap()
                }

                popoverActionTile(
                    title: "Browse Phone",
                    subtitle: "/sdcard Storage",
                    symbol: "folder",
                    active: false
                ) {
                    state.showFiles()
                }
            }

            // 4-Mode Zero-Dev Multi-Network Status Strip
            HStack(spacing: 6) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 11))
                    .foregroundStyle(.blue)
                Text(state.multiNetwork.statusDetail)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("Probe STUN") {
                    state.multiNetwork.probeStunAndSignalP2p()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Discover NAT reflexive IP:port via RFC 5389 STUN for P2P ICE hole-punching")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

            // Instant 1-Tap Clipboard & Latest Screenshot Handoff
            HStack(spacing: 8) {
                Button {
                    state.sendClipboardOneTap()
                } label: {
                    Label("Send Clipboard", systemImage: "paperplane")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    state.sendLatestScreenshotOneTap()
                } label: {
                    Label("Latest Screenshot", systemImage: "photo.badge.arrow.down")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let feedback = state.handoffFeedbackMessage ?? state.busyMessage {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(cobaltAccent)
                    Text(feedback)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
            }

            Divider().opacity(0.5)

            footerUtilityRow
        }
        .padding(14)
        .frame(width: 344)
        .background(ContinuityVibrancyBackground(material: .popover, blendingMode: .behindWindow))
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
        }
        .sheet(isPresented: $showCreditsSheet) {
            VStack(spacing: 14) {
                LicenseAndCreditsView()
                HStack {
                    Spacer()
                    Button("Done") { showCreditsSheet = false }
                        .buttonStyle(.borderedProminent)
                        .tint(cobaltAccent)
                }
            }
            .padding(20)
            .frame(width: 460)
        }
    }

    // MARK: Top Device Status Pill (Phone Name, Live Battery Ring, Transport Badge, RTT, Connection Toggle)

    private var deviceStatusPill: some View {
        HStack(spacing: 11) {
            ZStack {
                Circle()
                    .fill(state.continuityConnected ? emeraldAccent.opacity(0.14) : Color.primary.opacity(0.06))
                    .frame(width: 38, height: 38)
                Circle()
                    .strokeBorder(state.continuityConnected ? emeraldAccent.opacity(0.45) : Color.primary.opacity(0.12), lineWidth: 1)
                    .frame(width: 38, height: 38)
                Image(systemName: "smartphone")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(state.continuityConnected ? emeraldAccent : .secondary)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(state.activeContinuityDevice?.name ?? state.currentPhone?.displayName ?? state.trustedDevices.first?.name ?? "No Android Paired")
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(state.transportBadgeText)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            (state.continuityConnected ? emeraldAccent : Color.secondary).opacity(0.14),
                            in: Capsule()
                        )
                        .foregroundStyle(state.continuityConnected ? emeraldAccent : .secondary)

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
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
    }

    // MARK: AirDrop Quick-Drop Target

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
                            popover.dropTargeted ? cobaltAccent : (state.continuityConnected ? cobaltAccent.opacity(0.45) : Color.primary.opacity(0.14)),
                            lineWidth: popover.dropTargeted ? 2 : 1
                        )
                        .frame(width: 44, height: 44)
                    Circle()
                        .fill(cobaltAccent.opacity(popover.dropTargeted ? 0.20 : 0.09))
                        .frame(width: 36, height: 36)
                    Image(systemName: "wifi.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(cobaltAccent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    if let peer = state.activeContinuityDevice {
                        Text("AirDrop to \(peer.name)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("Click to pick or drop files & folders here")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else if let nearby = state.discoveredPeers.first {
                        Text("Nearby: \(nearby.name)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("Click for 1-Tap Zero-QR Pairing (\(nearby.transportHint))")
                            .font(.system(size: 11))
                            .foregroundStyle(cobaltAccent)
                    } else {
                        Text("AirDrop Quick-Drop")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(state.trustedDevices.isEmpty ? "Click to scan QR or pair nearby phone" : "Waiting for phone on Wi-Fi or USB…")
                            .font(.system(size: 11))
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
                popover.dropTargeted ? cobaltAccent.opacity(0.10) : Color.primary.opacity(0.03),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        popover.dropTargeted ? cobaltAccent : Color.primary.opacity(0.10),
                        lineWidth: popover.dropTargeted ? 1.5 : 0.5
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
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(active ? cobaltAccent : Color.primary.opacity(0.07))
                        .frame(width: 28, height: 28)
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(active ? Color.white : .primary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(active ? cobaltAccent.opacity(0.45) : Color.primary.opacity(0.10), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    private func incomingCallCompactBanner(_ call: CallEventPayload) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "phone.fill")
                .foregroundStyle(emeraldAccent)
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
                    .tint(emeraldAccent)
                    .controlSize(.mini)
            }
        }
        .padding(10)
        .background(emeraldAccent.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(emeraldAccent.opacity(0.30), lineWidth: 0.5)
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
                        .controlSize(.mini)
                } else {
                    Button("Cancel") { state.cancelTransferJob(job) }.controlSize(.mini)
                }
            }
            if job.status == .transferring {
                ProgressView(value: job.fraction)
                    .progressViewStyle(.linear)
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(cobaltAccent.opacity(0.28), lineWidth: 0.5)
        )
    }

    private var footerUtilityRow: some View {
        HStack(spacing: 10) {
            Button("Dashboard") { state.showDashboard() }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(cobaltAccent)

            Text("·").foregroundStyle(.quaternary)

            Button("Pair QR") { state.showPairing() }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            Text("·").foregroundStyle(.quaternary)

            Button("What's New") { showWhatsNewSheet = true }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            Text("·").foregroundStyle(.quaternary)

            Button("Credits") { showCreditsSheet = true }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            Spacer()

            Text("v\(AppState.appVersion)")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Color.primary.opacity(0.06), in: Capsule())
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
        if percent <= 15 && !isCharging { return .red }
        if isCharging { return Color(red: 0.06, green: 0.72, blue: 0.50) }
        return Color(red: 0.15, green: 0.39, blue: 0.92)
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.10), lineWidth: 2.5)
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
