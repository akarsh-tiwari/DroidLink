import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum DashboardSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case transfers = "AirDrop & Files"
    case notifications = "Notifications & Calls"
    case devices = "Devices & Pairing"
    case settings = "Settings"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview:      return "sparkles.rectangle.stack"
        case .transfers:     return "arrow.up.arrow.down.circle"
        case .notifications: return "bell.badge"
        case .devices:       return "iphone.gen3.radiowaves.left.and.right"
        case .settings:      return "slider.horizontal.3"
        }
    }
}

@MainActor
final class DashboardWindowController: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = DashboardWindowController()
    private var window: NSWindow?
    @Published var selectedSection: DashboardSection = .overview
    @Published var dropTargeted = false
    @Published var replyDrafts: [String: String] = [:]
    @Published var smsReplyDrafts: [String: String] = [:]

    func show(selecting section: DashboardSection? = nil) {
        if let section { selectedSection = section }
        if window == nil {
            let window = FilesWindow(
                contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "DroidLink — Continuity Ecosystem"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: DashboardView(controller: self).environmentObject(AppState.shared)
            )
            window.setContentSize(NSSize(width: 920, height: 620))
            window.center()
            window.delegate = self
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct DashboardView: View {
    @ObservedObject var controller: DashboardWindowController
    @EnvironmentObject private var state: AppState

    var body: some View {
        NavigationSplitView {
            List(DashboardSection.allCases, selection: $controller.selectedSection) { section in
                Label(section.rawValue, systemImage: section.symbol)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 250)
        } detail: {
            Group {
                switch controller.selectedSection {
                case .overview:      overviewPane
                case .transfers:     transfersPane
                case .notifications: notificationsPane
                case .devices:       devicesPane
                case .settings:      settingsPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 840, minHeight: 540)
        .sheet(item: $state.pendingPairingPrompt) { prompt in
            pairingApprovalSheet(prompt)
        }
    }

    // MARK: 1. Overview Pane

    private var overviewPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerBanner
                connectedPhoneCard

                if let call = state.activeCall {
                    activeCallBanner(call)
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                    quickActionTile(
                        title: state.isMirroring ? "Stop Mirroring" : "Screen Mirroring",
                        subtitle: state.mirroringLine ?? "Control Android with Mac keyboard & mouse",
                        symbol: "rectangle.inset.filled.and.person.filled",
                        tint: .blue
                    ) {
                        state.isMirroring ? state.stopMirroring() : state.mirror()
                    }

                    quickActionTile(
                        title: "Send Files to Android",
                        subtitle: "Encrypted TLS stream or drag & drop anywhere",
                        symbol: "paperplane.fill",
                        tint: .teal
                    ) {
                        chooseFilesForAirDrop()
                    }

                    quickActionTile(
                        title: "Browse Android Storage",
                        subtitle: "Drag & drop folders in /sdcard & Downloads",
                        symbol: "folder.fill",
                        tint: .indigo
                    ) {
                        state.showFiles()
                    }

                    quickActionTile(
                        title: "Push Mac Clipboard",
                        subtitle: state.clipboardSyncEnabled ? "Universal Clipboard is active" : "Send current clipboard once",
                        symbol: "doc.on.clipboard.fill",
                        tint: .purple
                    ) {
                        state.clipboardManager.pushCurrentClipboardNow()
                    }
                }
            }
            .padding(24)
        }
    }

    private var headerBanner: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("DROIDLINK")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tint)
                Text("Your Android. Your Mac. One Ecosystem.")
                    .font(.title2.bold())
            }
            Spacer()
            Button {
                Task { await state.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
        }
    }

    private var connectedPhoneCard: some View {
        HStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 16)
                    .fill(LinearGradient(colors: [.teal, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 68, height: 68)
                Image(systemName: "smartphone")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(state.activeContinuityDevice?.name ?? state.currentPhone?.displayName ?? "No Android Connected")
                        .font(.title3.bold())
                    statusBadge
                }
                Text(state.statusText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let latency = state.continuityLatencyMs {
                    Text("Encrypted TLS 1.3 · \(latency) ms RTT")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let quality = state.quality {
                    Text(quality.summaryLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if let battery = state.battery {
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: battery.symbolName)
                            .foregroundStyle(battery.isLow ? .red : (battery.charging ? .green : .primary))
                        Text("\(battery.percent)%")
                            .font(.title3.monospacedDigit().bold())
                    }
                    Text(battery.charging ? "Charging" : (battery.full ? "Full" : "On Battery"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let temp = battery.temperature {
                        Text(String(format: "%.1f °C", temp))
                            .font(.caption2)
                            .foregroundStyle(battery.isWarm ? .orange : .secondary)
                    }
                }
            } else if !state.continuityConnected {
                Button("Pair Android…") { state.showPairing() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var statusBadge: some View {
        if let transport = state.continuityTransport {
            Text(transport.rawValue)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.green.opacity(0.18), in: Capsule())
                .foregroundStyle(.green)
        } else if let adbDev = state.currentPhone {
            Text("\(adbDev.connection.rawValue) ADB")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.blue.opacity(0.18), in: Capsule())
                .foregroundStyle(.blue)
        }
    }

    private func activeCallBanner(_ call: CallEventPayload) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "phone.down.waves.left.and.right")
                .font(.title)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(call.state == .ringing ? "Incoming Call on Android" : "Active Call on Android")
                    .font(.headline)
                Text(call.callerName?.isEmpty == false ? "\(call.callerName!) · \(call.phoneNumber)" : call.phoneNumber)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if call.state == .ringing {
                if call.canAnswer {
                    Button("Answer on Phone") { state.performCallAction(callId: call.callId, action: .answer) }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                }
                if call.canReject {
                    Button("Decline") { state.performCallAction(callId: call.callId, action: .reject) }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                }
            }
        }
        .padding(16)
        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }

    private func quickActionTile(title: String, subtitle: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(tint)
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    // MARK: 2. AirDrop & Transfers Pane

    private var transfersPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("AirDrop-Style File Sharing").font(.title2.bold())
                    Text("End-to-end TLS encrypted with SHA-256 integrity verification. Received files save to Downloads without overwriting.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open /sdcard Browser…") { state.showFiles() }
                Button("Choose Files…") { chooseFilesForAirDrop() }
                    .buttonStyle(.borderedProminent)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8]))
                    .foregroundStyle(controller.dropTargeted ? Color.accentColor : Color.secondary.opacity(0.4))
                    .background(controller.dropTargeted ? Color.accentColor.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 16))
                VStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.up.on.square")
                        .font(.system(size: 32))
                        .foregroundStyle(.tint)
                    Text("Drop files here from Finder to send instantly to Android")
                        .font(.headline)
                    Text("Tip: You can also right-click any file in Finder → Share → DroidLink.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(22)
            }
            .frame(height: 135)
            .onDrop(of: [.fileURL], isTargeted: $controller.dropTargeted) { providers in
                handleFileDrop(providers)
            }

            Text("Transfer Queue & History").font(.headline)

            if state.transferJobs.isEmpty {
                ContentUnavailableView("No Transfers Yet", systemImage: "arrow.left.arrow.right.circle",
                                       description: Text("Files sent from Mac or Android will appear here with live SHA-256 verification."))
            } else {
                List(state.transferJobs) { job in
                    transferRow(job)
                }
                .listStyle(.inset)
            }
        }
        .padding(24)
    }

    private func transferRow(_ job: ContinuityTransferJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(job.direction.rawValue, systemImage: job.direction == .outbound ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .font(.subheadline.bold())
                Text("· \(job.fileNames.joined(separator: ", "))")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: job.totalBytes, countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            switch job.status {
            case .waitingApproval:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Connecting TLS transfer stream…").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { state.cancelTransferJob(job) }.controlSize(.small)
                }
            case .transferring:
                ProgressView(value: job.fraction)
                HStack {
                    Text("\(ByteCountFormatter.string(fromByteCount: job.transferredBytes, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: job.totalBytes, countStyle: .file))")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { state.cancelTransferJob(job) }.controlSize(.small)
                }
            case .completed(let urls):
                HStack {
                    Label("Verified (SHA-256 OK)", systemImage: "checkmark.seal.fill")
                        .font(.caption).foregroundStyle(.green)
                    Spacer()
                    if job.direction == .inbound, !urls.isEmpty {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting(urls)
                        }
                        .controlSize(.small)
                    }
                }
            case .cancelled:
                HStack {
                    Text("Cancelled").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if job.canRetry {
                        Button("Retry") { state.retryTransferJob(job) }.controlSize(.small)
                    }
                }
            case .failed(let reason):
                HStack {
                    Label(reason, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                    Spacer()
                    if job.canRetry {
                        Button("Retry") { state.retryTransferJob(job) }.controlSize(.small)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: 3. Notifications, Calls & SMS Pane

    private var notificationsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("Android Notifications, Calls & SMS").font(.title2.bold())
                    Spacer()
                    if !state.mirroredNotifications.isEmpty {
                        Button("Clear All") {
                            for n in state.mirroredNotifications {
                                state.dismissNotification(notifKey: n.notifKey)
                            }
                        }
                    }
                }

                if !state.recentSms.isEmpty {
                    Text("Recent SMS Messages").font(.headline)
                    ForEach(state.recentSms) { sms in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(sms.senderName ?? sms.senderNumber, systemImage: "message.fill")
                                    .font(.headline)
                                Text(sms.senderNumber).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                            }
                            Text(sms.body)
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
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }

                Text("App Notifications").font(.headline)
                if state.mirroredNotifications.isEmpty {
                    Text("No active Android notifications.")
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                } else {
                    ForEach(state.mirroredNotifications) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(item.appName).font(.caption.weight(.bold)).foregroundStyle(.tint)
                                Spacer()
                                Button {
                                    state.dismissNotification(notifKey: item.notifKey)
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            if !item.title.isEmpty {
                                Text(item.title).font(.headline)
                            }
                            Text(item.body).font(.body)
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
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .padding(24)
        }
    }

    // MARK: 4. Devices & Pairing Pane

    private var devicesPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Devices & Trusted Pairing").font(.title2.bold())
                        Text("Devices are authenticated with pinned ECDSA P-256 X.509 certificates.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Pair New Device (QR / Code)…") { state.showPairing() }
                        .buttonStyle(.borderedProminent)
                }

                if let err = state.continuityStatusError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(err).font(.callout)
                        Spacer()
                        Button("Dismiss") { state.continuityStatusError = nil }.controlSize(.small)
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                HStack(spacing: 20) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("This Mac’s Address").font(.caption).foregroundStyle(.secondary)
                        Text("\(state.localMacLANIP.isEmpty ? "Detecting Wi-Fi IP…" : state.localMacLANIP):\(String(state.continuityPort))")
                            .font(.system(.callout, design: .monospaced).weight(.semibold))
                            .textSelection(.enabled)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("6-Digit Quick-Pair Code").font(.caption).foregroundStyle(.secondary)
                        Text(state.droidLinkPairingPIN.isEmpty ? "------" : state.droidLinkPairingPIN)
                            .font(.system(.title3, design: .monospaced).weight(.bold))
                            .foregroundStyle(.tint)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button("Refresh Code") { state.refreshPairingQR() }.controlSize(.small)
                }
                .padding(14)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))

                Text("Trusted Android Devices").font(.headline)
                if state.trustedDevices.isEmpty {
                    Text("No paired Android devices yet. Click “Pair New Device (QR)…” or select a discovered phone below.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.trustedDevices) { dev in
                        HStack(spacing: 14) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.title2)
                                .foregroundStyle(state.activeContinuityDevice?.deviceId == dev.deviceId ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(dev.name) (\(dev.model))").font(.headline)
                                Text("SHA-256: \(dev.certFingerprint.prefix(24))…")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if state.activeContinuityDevice?.deviceId == dev.deviceId {
                                Button("Disconnect") { state.disconnectContinuity() }
                            } else if let ip = dev.lastKnownIP {
                                Button("Reconnect") {
                                    state.sessionManager.connectToPeer(host: ip, port: dev.controlPort)
                                }
                            }
                            Button("Revoke Trust", role: .destructive) {
                                state.revokeTrustedDevice(dev)
                            }
                        }
                        .padding(14)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }

                Divider()

                Text("Discovered Nearby on Bonjour (_droidlink._tcp)").font(.headline)
                if state.discoveredPeers.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Scanning local network via Bonjour…")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(state.discoveredPeers) { peer in
                        HStack {
                            Image(systemName: "wave.3.right.circle.fill")
                                .font(.title2).foregroundStyle(.blue)
                            VStack(alignment: .leading) {
                                Text(peer.name).font(.headline)
                                Text("\(peer.model) · \(peer.hostIP.map { "\($0):\(peer.controlPort)" } ?? "Port \(peer.controlPort)")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Pair / Connect") {
                                state.pairWithDiscoveredPeer(peer)
                            }
                        }
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .padding(24)
        }
    }

    // MARK: 5. Settings Pane

    private var settingsPane: some View {
        Form {
            Section("Continuity Ecosystem") {
                Toggle("Automatically reconnect to trusted Android devices (USB preferred)", isOn: $state.autoReconnectEnabled)
                Toggle("Universal Clipboard (Text bidirectional sync)", isOn: $state.clipboardSyncEnabled)
                Toggle("Include PNG images in Universal Clipboard", isOn: $state.clipboardImageSyncEnabled)
                    .disabled(!state.clipboardSyncEnabled)
                Toggle("Mirror Android notifications on macOS", isOn: $state.notificationSyncEnabled)
                Toggle("Incoming Call & SMS banners on macOS", isOn: $state.callAndSmsAlertsEnabled)
                Toggle("Low battery warnings (≤ 15%)", isOn: $state.lowBatteryAlertsEnabled)
                Toggle("Receive nearby Android Quick Share transfers", isOn: $state.quickShareOn)
            }

            Section("Screen Mirroring (scrcpy)") {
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

            Section("System") {
                Toggle("Launch DroidLink at macOS Login", isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { state.setLaunchAtLogin($0) }
                ))
                Toggle("Switch off Wireless ADB when quitting DroidLink", isOn: $state.autoDisableWirelessOnQuit)
            }
        }
        .formStyle(.grouped)
        .padding(12)
    }

    // MARK: Pairing Approval Sheet & Drop Helpers

    private func pairingApprovalSheet(_ prompt: PendingPairingRequest) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.laptopcomputer")
                .font(.system(size: 40))
                .foregroundStyle(.tint)
            Text("Pair with “\(prompt.deviceName)”?").font(.title2.bold())
            Text("Confirm that your Android phone (\(prompt.model)) displays the same 6-digit security code:")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Text(prompt.sasCode)
                .font(.system(size: 32, weight: .bold, design: .monospaced))
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 16) {
                Button("Decline", role: .cancel) {
                    state.respondToPairingPrompt(prompt, accept: false)
                }
                Button("Trust & Pair") {
                    state.respondToPairingPrompt(prompt, accept: true)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(28)
        .frame(width: 420)
    }

    private func chooseFilesForAirDrop() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Send to Android"
        if panel.runModal() == .OK {
            state.sendFilesViaContinuity(panel.urls)
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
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
                AppState.shared.sendFilesViaContinuity(box.items)
            }
        }
        return true
    }
}

private final class SendableURLList: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [URL] = []
    func append(_ u: URL) { lock.lock(); list.append(u); lock.unlock() }
    var items: [URL] { lock.lock(); defer { lock.unlock() }; return list }
}
